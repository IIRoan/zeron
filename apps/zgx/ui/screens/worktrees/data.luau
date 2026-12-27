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

-- Projects asked about again while their list was being read: what it was read
-- for may have happened after git looked, so it is read once more.
local again: { [string]: boolean } = {}
function M.refresh(id: string?)
	local p = if id then M.project(id) else nil
	if not p or not p.git then
		return
	end
	local was = lists:peek()[p.id]
	if was and was.loading then
		again[p.id] = true
		return
	end
	local function ended(list: List)
		lists:set_key(p.id, list)
		if again[p.id] then
			again[p.id] = nil
			M.refresh(p.id)
		end
	end
	lists:set_key(p.id, { rows = if was then was.rows else {}, loading = true, error = nil, at = if was then was.at else 0 })
	M.ask(p, "list", nil, function(rows: any)
		ended({ rows = rows or {}, loading = false, error = nil, at = os.time() })
	end, function(text: string)
		ended({ rows = if was then was.rows else {}, loading = false, error = text, at = if was then was.at else 0 })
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

function M.chat(id: string?): sessions.Chat?
	for _, archived in { false, true } do
		for _, c in if not id then {} elseif archived then sessions.archived:get() else sessions.now:get().chats do
			if c.id == id then
				return c
			end
		end
	end
	return nil
end

-- Why a chat has no folder to work in: its worktree couldn't be made (`why`;
-- empty while none was chosen), or is gone from the disk. Nil when it has one.
export type Homeless = { why: string?, gone: boolean, name: string?, path: string?, branch: string? }
function M.homeless(chat: any?): Homeless?
	if not chat then
		return nil
	elseif chat.unplaced ~= nil then
		return { why = chat.unplaced, gone = false }
	end
	return nil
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

-- A checkout by its name: the project's own folder, or a worktree's.
function M.checkout_name(chat: any?): string?
	local at = M.checkout_of(chat)
	return if not at then nil elseif at.main then ui.t("ds.where.main"):get() else at.name
end
-- "keen-falcon › zeron/rate-limit", where the project is said already.
function M.where_line(chat: any?): string?
	local name, branch = M.checkout_name(chat), chat and chat.branch
	if branch == "" then
		branch = nil
	end
	return if name and branch then `{name} › {branch}` else name or branch
end

-- Whether another agent is at work in the folder this one works in now. Side
-- chats count with the chat they're beside: they share its checkout.
function M.shared_work(chat: any?): string?
	if not chat or chat.status ~= "working" then
		return nil
	end
	-- (A side chat's row names its parent, not a folder.)
	local at: any = if chat.parent then M.chat(chat.parent) else chat
	if not at or not at.cwd then
		return nil
	end
	local n = 0
	for _, c in M.chats_in(at.device, at.cwd) do
		n += (if c.status == "working" then 1 else 0) + (c.working_side_chats or 0)
	end
	-- (One of them is this one.)
	if n < 2 then
		return nil
	end
	return ui.t("worktrees.shared_work", { name = M.folder(at.cwd) }):get()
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

-- How a checkout's own app services are, from the last read: "failed",
-- "running", or nil. Databases are the project's, not a checkout's.
-- ponytail: a call a checkout; one for them all needs the host to allow
-- `ListActiveProjectServices` here.
local services = ui.state("worktrees_services", {} :: { [string]: string })
function M.services(path: string): string?
	local kind = services:get()[path]
	return if kind == "" then nil else kind
end
function M.read_services(project: sessions.Project, path: string)
	M.call(project.device, "GetProjectTerminals", { spaceId = project.id, checkoutPath = path }, function(snapshot: any)
		local own: { [string]: boolean } = {}
		for _, service in if snapshot.config then snapshot.config.services or {} else {} do
			own[service.id] = service.setupPrerequisite == nil
		end
		local kind = ""
		for _, run in snapshot.runs or {} do
			if own[run.serviceId] then
				if run.status == "failed" then
					kind = "failed"
				elseif kind == "" and (run.status == "running" or run.status == "restarting") then
					kind = "running"
				end
			end
		end
		services:set_key(path, kind)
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
