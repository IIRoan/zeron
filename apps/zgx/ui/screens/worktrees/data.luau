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
	head: string?,
	repository: string?,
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
	kept: string?,
	error: string?,
	-- (Not in the engine's list: a chat still names it.)
	removed: boolean?,
}
export type List = { rows: { Row }, loading: boolean, error: string?, at: number, began: number? }

-- What a fixture answers in the host's place.
M.host = {
	call = function(name: string, arg: any): any
		return ui.call(name, arg)
	end,
}

-- Whether a device's engine has these: until it has said that it doesn't. An
-- older one refuses what it is asked, and from then on nothing of them shows.
local answered = ui.state("worktrees_answered", {} :: { [string]: boolean })
function M.supports(device: string?): boolean
	return device ~= nil and answered:get()[device] ~= false
end

local function why(err: any): string
	return if type(err) == "table" and err.message ~= nil then tostring(err.message) else tostring(err)
end

-- Workbench also publishes these for the Project Services removal dialog.
local editors = ui.shared("files.unsaved_editors", {} :: { any })

function M.call(device: string, method: string, params: { [string]: any }, done: ((answer: any) -> ())?, failed: ((why: string) -> ())?)
	-- Direct removal, bulk cleanup and automatic removal after archive or
	-- merge all pass here. A clean Git status cannot see an editor's changes.
	if method == "DeleteWorktree" then
		for _, file in editors:peek() do
			if file.device == device and file.root == params.worktreePath then
				if failed then
					local reason = ui.t("worktrees.editor_busy", { path = file.path }):get()
					ui.after(0, function() failed(reason) end)
				end
				return
			end
		end
	end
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

-- For what an older engine would do wrong rather than refuse: only once it has
-- answered, which the first to want to know asks for.
local asking: { [string]: boolean } = {}
function M.answers(device: string): boolean
	local known = answered:get()[device]
	if known == nil and not asking[device] then
		for _, p in sessions.projects:get() do
			if p.device == device and p.git then
				asking[device] = true
				ui.after(0, function()
					M.ask(p, "status", { path = p.path }, nil, function()
						asking[device] = nil
					end)
				end)
				break
			end
		end
	end
	return known == true
end

-- How setting up went, by folder: from a list, or read by itself while one
-- is on its way.
local states = ui.state("worktrees_states", {} :: { [string]: Setup })
local function keep_state(path: string, state: Setup?)
	local was = states:peek()[path]
	if state and (not was or was.phase ~= state.phase or was.step ~= state.step or was.error ~= state.error) then
		states:set_key(path, state)
	end
end
function M.state(path: string?): Setup?
	return if path then states:get()[path] else nil
end

local lists = ui.state("worktrees_lists", {} :: { [string]: List })
-- When a chat's folder was first missed in its project's list.
local missed: { [string]: number } = {}
local function in_list(list: List?, path: string?): Row?
	for _, row in if list then list.rows else {} do
		if row.path == path or (path ~= nil and string.sub(path, 1, #row.path + 1) == `{row.path}/`) then
			return row
		end
	end
	return nil
end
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
		-- (What was asked for since may not be in the answer.)
		again[p.id] = true
		return
	end
	local began = os.clock()
	lists:set_key(p.id, { rows = if was then was.rows else {}, loading = true, error = nil, at = if was then was.at else 0, began = if was then was.began else nil })
	local function done(next: List)
		lists:set_key(p.id, next)
		if again[p.id] then
			again[p.id] = nil
			ui.after(0, function()
				M.refresh(p.id)
			end)
		end
	end
	M.ask(p, "list", nil, function(rows: any)
		ui.batch(function()
			for _, row in rows or {} do
				missed[row.path] = nil
				keep_state(row.path, row.state)
			end
			done({ rows = rows or {}, loading = false, error = nil, at = os.time(), began = began })
		end)
	end, function(text: string)
		done({ rows = if was then was.rows else {}, loading = false, error = text, at = if was then was.at else 0, began = if was then was.began else nil })
	end)
end

-- One checkout read again: after a turn there, or as its chat opens.
function M.look(p: sessions.Project, path: string)
	local list = lists:peek()[p.id]
	if not list or list.at == 0 or list.loading or not in_list(list, path) then
		M.refresh(p.id)
		return
	end
	M.ask(p, "status", { path = path }, function(row: any)
		local now = lists:peek()[p.id]
		if type(row) ~= "table" or not row.path then
			M.refresh(p.id)
			return
		elseif not now or now.loading then
			return
		end
		local next = table.clone(now)
		next.rows = table.clone(now.rows)
		for i, old in next.rows do
			if old.path == row.path then
				next.rows[i] = row
			end
		end
		keep_state(row.path, row.state)
		lists:set_key(p.id, next)
	end, function()
		M.refresh(p.id)
	end)
end

-- A checkout as it was last read. A worktree a chat names that is on the
-- list no more was removed; its branch is what the chat remembers.
function M.row(project: string?, path: string?): Row?
	local list = M.list(project)
	local found = in_list(list, path)
	if found or not list or not path or list.error or not missed[path] or (list.began or 0) <= missed[path] then
		return found
	end
	local branch = ""
	for _, chats in { sessions.now:get().chats, sessions.archived:get() } do
		for _, c in chats do
			if c.cwd == path and (c.branch or "") ~= "" then
				branch = c.branch :: string
			end
		end
	end
	return {
		path = path, name = M.folder(path), branch = branch, main = false, managed = true, missing = true, removed = true,
		state = { phase = "notPrepared" }, base = if list.rows[1] then list.rows[1].base else "", ahead = 0, behind = 0,
		upstreamAhead = 0, upstreamBehind = 0, changes = 0, conflicts = 0, unpushed = 0, merged = false,
	}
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
	local at = M.checkout_of(chat)
	local row = if at and not at.main then M.row(at.project.id, at.path) else nil
	if not row or not row.missing then
		return nil
	end
	return { gone = true, name = row.name, path = row.path, branch = if row.branch ~= "" then row.branch else chat.branch }
end

-- (`status`: the list's own language for it.)
M.STANDING = {
	setup = { status = "working", says = "worktrees.row_setup" },
	setup_failed = { status = "failed", says = "worktrees.row_failed" },
	setup_stopped = { status = "approval", says = "worktrees.row_stopped" },
	conflict = { status = "approval", says = "worktrees.row_conflict" },
	no_place = { status = "approval", says = "worktrees.row_no_place" },
} :: { [string]: { status: string, says: string } }
-- What its row in the chat list says of its checkout: "setup" while that is
-- prepared, "setup_failed", "setup_stopped", "conflict", "no_place". Nil: nothing to say.
function M.standing(chat: any): string?
	if chat.unplaced ~= nil then
		return if chat.unplaced ~= "" then "no_place" else nil
	end
	local at = M.checkout_of(chat)
	if not at or at.main then
		return nil
	end
	local row = M.row(at.project.id, at.path)
	if row and row.missing then
		return "no_place"
	elseif row and row.conflicts > 0 then
		return "conflict"
	end
	local state = M.state(at.path)
	local phase = if state then state.phase else ""
	return if phase == "preparing" then "setup" elseif phase == "failed" then "setup_failed" elseif phase == "interrupted" then "setup_stopped" else nil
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

-- The same in one name, for a list: the worktree's, or in the project's own
-- folder the branch it's on.
function M.place_name(chat: any?): string?
	local at, branch = M.checkout_of(chat), chat and chat.branch
	return (if at then at.name else nil) or (if branch ~= "" then branch else nil) or M.checkout_name(chat)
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
-- What installs a new worktree's packages, "" when nothing does: the engine
-- finds no command where there is no package.json, whatever is set.
function M.install_command(snapshot: any, set: any): string
	local found = snapshot.detectedInstallCommand
	return if found ~= "" and (set.installCommand or "") ~= "" then set.installCommand else found or ""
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

-- Setup states of a project's worktrees alone: no Git call a checkout.
local reading: { [string]: boolean } = {}
function M.read_states(p: sessions.Project)
	if reading[p.id] or answered:peek()[p.device] == false then
		return
	end
	reading[p.id] = true
	M.call(p.device, "GetWorktreeSettings", { spaceId = p.id }, function(snapshot: any)
		reading[p.id] = nil
		ui.batch(function()
			for _, w in if type(snapshot) == "table" then snapshot.worktrees or {} else {} do
				keep_state(w.path, w.state)
			end
			local list = lists:peek()[p.id]
			if not list or list.loading then
				return
			end
			-- (The list's own rows go with them.)
			local next, changed = table.clone(list), false
			next.rows = table.clone(list.rows)
			for i, row in next.rows do
				local now = states:peek()[row.path]
				if now and now.phase ~= row.state.phase then
					next.rows[i] = table.clone(row)
					next.rows[i].state, changed = now, true
				end
			end
			if changed then
				lists:set_key(p.id, next)
			end
		end)
	end, function()
		reading[p.id] = nil
	end)
end

-- Followed while a setup runs, by whoever started it; and read once for each
-- project with a chat in a worktree, for the chat list.
local STEP, FIRST = 2000, 1500
local known: { [string]: boolean } = {}
local tick = ui.state("worktrees_states_tick", 0)
ui.effect(function()
	tick:get()
	local all = states:get()
	local busy: { [string]: sessions.Project } = {}
	local first: sessions.Project? = nil
	local gone: { [string]: boolean } = {}
	local lists_now = lists:get()
	for _, chats in { sessions.now:get().chats, sessions.archived:get() } do
		for _, c in chats do
			local at = M.checkout_of(c)
			if not at or at.main then
				continue
			end
			local p = at.project
			local state = all[at.path]
			if state and state.phase == "preparing" then
				busy[p.id] = p
			elseif not known[p.id] and chats == sessions.now:peek().chats then
				first = first or p
			end
			local list = lists_now[p.id]
			if list and list.at > 0 and not list.loading and not list.error and not missed[at.path] and not in_list(list, at.path) then
				missed[at.path] = os.clock()
				gone[p.id] = true
			end
		end
	end
	for id in gone do
		ui.after(0, function()
			M.refresh(id)
		end)
	end
	if next(busy) ~= nil then
		ui.after(STEP, function()
			for _, p in busy do
				M.read_states(p)
			end
			tick:set(tick:peek() + 1)
		end)
	elseif first then
		local p = first
		ui.after(FIRST, function()
			known[p.id] = true
			M.read_states(p)
			tick:set(tick:peek() + 1)
		end)
	end
end)

return M
