-- A project's checkouts as the engine that owns them sees them: the main
-- checkout (the project's own folder) and its worktrees. Read when a screen
-- asks, never by a timer: a list costs a few git calls a checkout.

local sessions = require("@account/sessions")

local M = {}

export type Setup = { phase: string, step: string?, error: string? }
export type Row = {
	path: string,
	name: string,
	branch: string,
	main: boolean,
	managed: boolean,
	missing: boolean,
	state: Setup,
	base: string,
	ahead: number,
	behind: number,
	upstream: string?,
	upstreamAhead: number,
	upstreamBehind: number,
	changes: number,
	conflicts: number,
	unpushed: number,
	merged: boolean,
	committedAt: number?,
	files: { string }?,
	error: string?,
}
export type List = { rows: { Row }, loading: boolean, error: string?, at: number }

-- What a fixture answers in the host's place.
M.host = {
	call = function(name: string, arg: any): any
		return ui.call(name, arg)
	end,
}

-- Whether a device's engine has these. Unknown until it has answered once;
-- until then, and when it doesn't, nothing that needs it shows.
local answered = ui.state("worktrees_answered", {} :: { [string]: boolean })
function M.supports(device: string?): boolean
	return device ~= nil and answered:get()[device] == true
end

local function why(err: any): string
	return if type(err) == "table" and err.message ~= nil then tostring(err.message) else tostring(err)
end

function M.call(device: string, method: string, params: { [string]: any }, done: ((answer: any) -> ())?, failed: ((why: string) -> ())?)
	local asked = table.clone(params)
	asked.targetDeviceId = device
	-- (A host without the action throws; one with an older engine says so.)
	local ok, promise = pcall(M.host.call, "worktrees.call", { method = method, params = asked })
	local function refused(err: any)
		local text = why(err)
		if method == "ProjectWorktrees" and (not ok or text == "outdated" or text == "refused") then
			answered:set_key(device, false)
		end
		if failed then
			failed(text)
		end
	end
	if not ok then
		refused(promise)
		return
	end
	promise:after(function(answer: any)
		if method == "ProjectWorktrees" and not answered:peek()[device] then
			answered:set_key(device, true)
		end
		if done then
			done(answer)
		end
	end, refused)
end

function M.project(id: string?): sessions.Project?
	for _, p in sessions.projects:get() do
		if p.id == id then
			return p
		end
	end
	return nil
end

function M.ask(project: sessions.Project, op: string, params: { [string]: any }?, done: ((answer: any) -> ())?, failed: ((why: string) -> ())?)
	local asked = table.clone(params or {})
	asked.op, asked.spaceId = op, project.id
	M.call(project.device, "ProjectWorktrees", asked, done, failed)
end

local lists = ui.state("worktrees_lists", {} :: { [string]: List })
function M.list(project: string?): List?
	return if project then lists:get()[project] else nil
end

function M.refresh(id: string?)
	local p = if id then M.project(id) else nil
	if not p or not p.git then
		return
	end
	local was = lists:peek()[p.id]
	if was and was.loading then
		return
	end
	lists:set_key(p.id, { rows = if was then was.rows else {}, loading = true, error = nil, at = if was then was.at else 0 })
	M.ask(p, "list", nil, function(rows: any)
		lists:set_key(p.id, { rows = rows or {}, loading = false, error = nil, at = os.time() })
	end, function(text: string)
		lists:set_key(p.id, { rows = if was then was.rows else {}, loading = false, error = text, at = if was then was.at else 0 })
	end)
end

function M.row(project: string?, path: string?): Row?
	local list = M.list(project)
	for _, row in if list then list.rows else {} do
		if row.path == path or (path ~= nil and string.sub(path, 1, #row.path + 1) == `{row.path}/`) then
			return row
		end
	end
	return nil
end

function M.folder(path: string?): string
	return string.match(path or "", "([^/\\]+)[/\\]*$") or ""
end

local function under(cwd: string?, path: string): boolean
	return cwd ~= nil and (cwd == path or string.sub(cwd, 1, #path + 1) == `{path}/`)
end

-- The chats working in a folder, open or archived. A chat in a folder below
-- it counts, as it does for the engine.
function M.chats_in(device: string, path: string, archived: boolean?): { sessions.Chat }
	local out = {}
	for _, c in if archived then sessions.archived:get() else sessions.now:get().chats do
		if c.device == device and under(c.cwd, path) then
			table.insert(out, c)
		end
	end
	table.sort(out, function(a: any, b: any): boolean
		return (a.updated or 0) > (b.updated or 0)
	end)
	return out
end

-- Where a chat works. Nil without a project's folder of its own (Cloud, none).
export type Checkout = { project: sessions.Project, path: string, name: string?, main: boolean }
function M.checkout_of(chat: any?): Checkout?
	local p = if chat then M.project(chat.project) else nil
	if not chat or not p or not chat.cwd or chat.device ~= p.device then
		return nil
	end
	local main = chat.cwd == p.path
	return { project = p, path = chat.cwd, name = if main then nil else M.folder(chat.cwd), main = main }
end

-- When a checkout was last used, in Unix seconds: its newest chat's last
-- turn, else its last commit.
function M.used(device: string, row: Row): number?
	local newest = 0
	for _, archived in { false, true } do
		local c = M.chats_in(device, row.path, archived)[1]
		newest = math.max(newest, if c then c.updated or 0 else 0)
	end
	return if newest > 0 then newest else row.committedAt
end

-- Folder sizes, counted by the engine only when a list asks.
local sizes = ui.state("worktrees_sizes", {} :: { [string]: number })
function M.size(path: string): number?
	return sizes:get()[path]
end
function M.measure(project: sessions.Project, path: string)
	M.ask(project, "size", { path = path }, function(bytes: any)
		if type(bytes) == "number" then
			sizes:set_key(path, bytes)
		end
	end)
end

-- The project's worktree settings, kept a minute.
local settings = ui.state("worktrees_settings", {} :: { [string]: any })
local read_at: { [string]: number } = {}
function M.settings(project: string?): any?
	return if project then settings:get()[project] else nil
end
function M.read_settings(p: sessions.Project, again: boolean?)
	if not again and read_at[p.id] and os.time() - read_at[p.id] < 60 then
		return
	end
	read_at[p.id] = os.time()
	M.call(p.device, "GetWorktreeSettings", { spaceId = p.id }, function(snapshot: any)
		settings:set_key(p.id, snapshot)
	end, function()
		read_at[p.id] = nil
	end)
end
function M.change_settings(p: sessions.Project, changes: { [string]: any }, failed: ((why: string) -> ())?)
	M.call(p.device, "SaveWorktreeSettings", { spaceId = p.id, changes = changes }, function()
		M.read_settings(p, true)
	end, failed)
end

return M
