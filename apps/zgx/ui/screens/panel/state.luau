-- The panel's tabs, per session, kept here (module states, made as the module loads) so they outlive the panel's views: switching sessions, a reload of the script

local store = require("@app/screens/panel/tab_store")
local model = require("@ds/tab_model")

local M = {}

export type Kind = "launcher" | "files" | "terminal" | "plugin" | "browser" | "side_chat" | "subagent"
export type Tab = {
	id: string,
	kind: Kind,
	path: string?,
	file: string?,
	url: string?,
	n: number?,
	terminal: string?,
	device: string?,
	command: string?,
	claim: string?,
	ended: boolean?,
	result: { output: string?, code: number?, cwd: string? }?,
	history: boolean?,
	run: { [string]: any }?,
	plugin: string?,
	plugin_kind: string?,
	title: string?,
	icon: string?,
	data: any?,
	chat: string?,
	-- (Linux fork) A browser tab an agent opened: its session, apart from the person's (screens/panel/browser_agents).
	profile: string?,
	-- Named by the person: `title` over what runs in it.
	named: boolean?,
	-- From before the app was opened: its terminal may be gone.
	restored: boolean?,
}
export type Badge = { count: number?, dot: string? }
export type Session = { tabs: { Tab }, active: string?, visited: { string }, at: number? }
export type Closed = { tab: Tab, at: number }

-- What a plugin last said on its tab (`badge`), by `<strip>\0<plugin>\0<kind>`.
M.badges = ui.state("panel_badges", {} :: { [string]: Badge })

-- Kept across launches; `sessions` is this run's (it outlives a reload of the interface, terminals attached).
local kept = ui.persist("panel_tabs", {} :: { [string]: any })
local before, first_id = store.restored(kept:peek())
M.sessions = ui.state("panel_sessions", before :: { [string]: Session })
local next_id = ui.state("panel_next_id", first_id)
-- Whether a tab has nothing to come back to (the panel says: a side chat not sent yet).
M.transient = nil :: ((tab: any) -> boolean)?
local settled = ui.debounced(M.sessions, 300)
ui.effect(function()
	local now = store.saved(settled:get(), M.transient)
	if ui.json.encode(now) ~= ui.json.encode(kept:peek()) then
		kept:set(now)
	end
end)

M.closed = ui.state("panel_closed", {} :: { [string]: { Closed } })

local EMPTY: Session = { tabs = {}, visited = {} }

M.NO_PROJECT = "no-project"

function M.key(session: any, project: any, page: any?): string?
	if type(page) == "table" and type(page.plugin) == "string" and type(page.id) == "string" then
		return `page:{page.plugin}/{page.id}`
	end
	if type(session) == "string" then
		return `chat:{session}`
	elseif type(session) == "table" and session.id then
		return `chat:{session.id}`
	elseif type(project) == "string" then
		return `project:{project}`
	elseif type(project) == "table" and project.id then
		return `project:{project.id}`
	end
	return nil
end

function M.of(key: string?): Session
	if not key then
		return EMPTY
	end
	return M.sessions:get()[key] or EMPTY
end

local function peek(key: string): Session
	return M.sessions:peek()[key] or EMPTY
end

local function write(key: string, s: Session)
	s.at = os.time()
	M.sessions:set_key(key, s)
end

local function copy(s: Session): Session
	return { tabs = table.clone(s.tabs), active = s.active, visited = table.clone(s.visited) }
end

local function visit(s: Session, id: string?)
	if not id then
		return
	end
	local i = table.find(s.visited, id)
	if i then
		table.remove(s.visited, i)
	end
	table.insert(s.visited, 1, id)
end

local focusers: { [string]: () -> () } = {}
local wanted: { [string]: number } = {}
local asks = 0
local WANT_MS = 10000

function M.want_keys(key: string, id: string?)
	if not id then
		return
	end
	local tab = M.find(key, id)
	if not tab or tab.kind ~= "terminal" then
		return
	end
	local k = `{key}\0{id}`
	asks += 1
	local mine = asks
	wanted[k] = mine
	ui.after(0, function()
		local focus = focusers[k]
		if focus and wanted[k] == mine then
			wanted[k] = nil
			focus()
		end
	end)
	ui.after(WANT_MS, function()
		if wanted[k] == mine then
			wanted[k] = nil
		end
	end)
end

function M.focuser(key: string, id: string, focus: () -> ()): () -> ()
	local k = `{key}\0{id}`
	focusers[k] = focus
	if wanted[k] then
		wanted[k] = nil
		ui.after(0, focus)
	end
	return function()
		if focusers[k] == focus then
			focusers[k] = nil
		end
	end
end

function M.new_id(): string
	local n = next_id:peek()
	next_id:set(n + 1)
	return `tab{n}`
end

-- Puts a tab in front, at the end; the launcher in front makes way for it, in its place.
-- A tool's tab: the file tree, a plugin's page. (Not a plugin's on one thing, a commit or a pull request.)
function M.tool(t: Tab): boolean
	return (t.kind == "files" and t.path == nil) or (t.kind == "plugin" and not (type(t.data) == "table" and t.data.key ~= nil))
end

local function add(s: Session, tab: Tab, at: number?)
	local place = at or #s.tabs + 1
	for i, t in s.tabs do
		if t.kind == "launcher" and t.id == s.active and tab.kind ~= "launcher" then
			table.remove(s.tabs, i)
			local v = table.find(s.visited, t.id)
			if v then
				table.remove(s.visited, v)
			end
			place = i
			break
		end
	end
	-- (A tool opens beside the tools the strip begins with.)
	if at == nil and M.tool(tab) then
		place = 1
		while s.tabs[place] and M.tool(s.tabs[place]) do
			place += 1
		end
	end
	table.insert(s.tabs, math.clamp(place, 1, #s.tabs + 1), tab)
	s.active = tab.id
	visit(s, tab.id)
end

-- A tab beside the others, not in front: an agent's.
function M.add_behind(key: string, tab: Tab)
	local s = copy(peek(key))
	table.insert(s.tabs, tab)
	-- (Nothing in front to leave there: the panel would show no tab at all.)
	if not s.active then
		s.active = tab.id
		visit(s, tab.id)
	end
	write(key, s)
end

function M.open(key: string, kind: Kind, extra: { [string]: any }?): string
	local s = copy(peek(key))
	local id = M.new_id()
	local tab: Tab = { id = id, kind = kind, path = if extra then extra.path else nil }
	if kind == "plugin" and extra then
		tab.plugin, tab.plugin_kind = extra.plugin, extra.plugin_kind
		tab.title, tab.icon, tab.data = extra.title, extra.icon, extra.data
	end
	if kind == "browser" and extra then
		tab.url, tab.profile = extra.url, extra.profile
	end
	if (kind == "side_chat" or kind == "subagent") and extra then
		tab.chat, tab.title, tab.data = extra.chat, extra.title, extra.data
	end
	if kind == "terminal" and extra then
		tab.title, tab.run = extra.title, extra.run
	end
	if kind == "terminal" then
		local count = 0
		for _, t in s.tabs do
			if t.kind == "terminal" then
				count = math.max(count, t.n or 0)
			end
		end
		tab.n = count + 1
	end
	add(s, tab)
	write(key, s)
	M.want_keys(key, id)
	return id
end

-- The New tab: one a panel, at its end.
function M.open_launcher(key: string): string
	for _, t in peek(key).tabs do
		if t.kind == "launcher" then
			M.activate(key, t.id)
			return t.id
		end
	end
	return M.open(key, "launcher")
end

-- A tab chosen from the launcher: that one in front, the launcher gone.
function M.choose(key: string, id: string)
	local s = peek(key)
	local front = if s.active then M.find(key, s.active) else nil
	M.activate(key, id)
	if front and front.kind == "launcher" and front.id ~= id then
		M.close(key, front.id)
	end
end

function M.reopen(key: string, n: number?): string?
	local stack = table.clone(M.closed:peek()[key] or {})
	local was = table.remove(stack, #stack + 1 - (n or 1))
	if not was then
		return nil
	end
	M.closed:set_key(key, stack)
	local s = copy(peek(key))
	local tab = store.reopen(was.tab, M.new_id())
	add(s, tab, was.at)
	write(key, s)
	M.want_keys(key, tab.id)
	return tab.id
end

-- The tab started afresh, in its place.
function M.again(key: string, id: string)
	local s = copy(peek(key))
	for i, t in s.tabs do
		if t.id == id then
			local tab = store.again(t, M.new_id())
			table.remove(s.tabs, i)
			add(s, tab, i)
			write(key, s)
			return
		end
	end
end

-- The same tab (its terminal with it) from one place to another: the dock and the panel.
function M.transfer(from: string, id: string, to: string): boolean
	local tab = M.find(from, id)
	if not tab or from == to then
		return false
	end
	ui.batch(function()
		M.close(from, id, true)
		local s = copy(peek(to))
		add(s, tab)
		write(to, s)
	end)
	M.want_keys(to, id)
	return true
end

local function change(key: string, id: string, fields: { [string]: any })
	local s = copy(peek(key))
	for i, t in s.tabs do
		if t.id == id then
			local next_tab: any = table.clone(t)
			for k, v in fields do
				next_tab[k] = if v == ui.null then nil else v
			end
			s.tabs[i] = next_tab
			write(key, s)
			return
		end
	end
end
-- The file a Files tab shows by now, which may not be the one it was opened on.
function M.set_file(key: string, id: string, file: string)
	local tab = M.find(key, id)
	if tab and (tab.file or tab.path) ~= file then
		change(key, id, { file = file })
	end
end
function M.rename(key: string, id: string, title: string)
	change(key, id, if title == "" then { title = ui.null, named = ui.null } else { title = title, named = true })
end

function M.activate(key: string, id: string?, keys: boolean?)
	if keys == false and id then
		wanted[`{key}\0{id}`] = nil
	end
	local s = copy(peek(key))
	if s.active ~= id then
		s.active = id
		visit(s, id)
		ui.batch(function()
			write(key, s)
		end)
	end
	if keys ~= false then
		M.want_keys(key, id)
	end
end

function M.find(key: string, id: string): Tab?
	for _, t in peek(key).tabs do
		if t.id == id then
			return t
		end
	end
	return nil
end

-- Which place holds a tab now.
function M.place_of(id: string): string?
	for key, s in M.sessions:peek() do
		for _, t in s.tabs do
			if t.id == id then
				return key
			end
		end
	end
	return nil
end

-- `moving`: it isn't closed by the person: on its way elsewhere, or gone by itself.
function M.close(key: string, id: string, moving: boolean?)
	local s = copy(peek(key))
	local at = nil
	for i, t in s.tabs do
		if t.id == id then
			at = i
			break
		end
	end
	if not at then
		return
	end
	local gone = table.remove(s.tabs, at) :: Tab
	if not moving and gone.kind ~= "launcher" and not (M.transient and M.transient(gone)) then
		M.closed:set_key(key, model.push(M.closed:peek()[key] or {}, { tab = gone, at = at :: number }, store.CLOSED))
	end
	local v = table.find(s.visited, id)
	if v then
		table.remove(s.visited, v)
	end
	local was_active = s.active == id
	ui.batch(function()
		if was_active then
			local next_active: string? = nil
			for _, seen in s.visited do
				for _, t in s.tabs do
					if t.id == seen then
						next_active = seen
						break
					end
				end
				if next_active then
					break
				end
			end
			s.active = next_active or (if s.tabs[1] then s.tabs[1].id else nil)
			write(key, s)
		else
			write(key, s)
		end
	end)
	if was_active then
		M.want_keys(key, s.active)
	end
end

local function update_terminal(id: string, change: (Tab) -> ())
	local key = M.place_of(id)
	if not key then
		return
	end
	local s = copy(peek(key))
	for i, t in s.tabs do
		if t.id == id then
			local next_tab = table.clone(t)
			change(next_tab)
			s.tabs[i] = next_tab
			write(key, s)
			return
		end
	end
end

function M.set_result(id: string, result: any, ended: boolean?)
	update_terminal(id, function(tab)
		tab.result = result
		if ended then
			tab.ended, tab.restored, tab.command, tab.claim = true, nil, nil, nil
		end
	end)
end

function M.set_history(id: string, enabled: boolean)
	update_terminal(id, function(tab)
		tab.history = if enabled then true else nil
		if tab.ended and not enabled then
			tab.result = nil
		end
	end)
end

function M.set_terminal(key: string, id: string, terminal: string?, device: string?, command: string?, claim: string?)
	local s = copy(peek(key))
	for i, t in s.tabs do
		if t.id == id then
			local next_tab = table.clone(t)
			next_tab.terminal = terminal
			next_tab.device = device
			next_tab.command = command
			next_tab.claim = claim
			next_tab.restored = nil
			s.tabs[i] = next_tab
		end
	end
	write(key, s)
end

function M.set_url(key: string, id: string, url: string?)
	local s = copy(peek(key))
	for i, t in s.tabs do
		if t.id == id and t.url ~= url then
			local next_tab = table.clone(t)
			next_tab.url = url
			s.tabs[i] = next_tab
			write(key, s)
		end
	end
end

function M.move(key: string, id: string, to: number)
	local tabs = peek(key).tabs
	local rest: { string } = {}
	for _, t in tabs do
		if t.id ~= id then
			table.insert(rest, t.id)
		end
	end
	M.place(key, id, rest[to - 1], rest[1])
end

-- `id` put after one tab, else before another.
function M.place(key: string, id: string, after: string?, before: string?)
	local s = copy(peek(key))
	local by: { [string]: Tab }, ids: { string } = {}, {}
	for _, t in s.tabs do
		by[t.id] = t
		table.insert(ids, t.id)
	end
	local out: { Tab } = {}
	for _, k in model.moved(ids, id, after, before) do
		table.insert(out, by[k])
	end
	s.tabs = out
	write(key, s)
end

return M
