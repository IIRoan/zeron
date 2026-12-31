-- The session page's right panel: tabs, as Zeron's right panel has them (crates/ui/src/shell.rs `render_right_tab_strip`, surface_chrome.rs), each tab a file view

local ds = require("@ds")
local control = require("@ds/control")
local token = require("@ds/token")
local locale = require("@ds/locale")
local levels = require("@app/screens/shell/levels")
local TabStrip = require("@ds/tab_strip")
local Icon = require("@ds/icon")
local FileIcon = require("@ds/file_icons")
local IconButton = require("@ds/icon_button").IconButton

local state = require("@app/screens/panel/state")
local TermTab = require("@app/screens/panel/terminal_tab")
local TabDialogs = require("@app/screens/panel/tab_dialogs")
local TabMenu = require("@app/screens/panel/tab_menu")
require("@app/screens/panel/lanes_seen")
local Files = require("@app/screens/files")
local FilePaths = require("@app/screens/files/paths")
local shell_view: any = nil
do
	local ok, found = pcall(function()
		return (require :: any)("@app/screens/shell/view")
	end)
	if ok then
		shell_view = found
	end
end

type TerminalModule = {
	title: (tab: state.Tab) -> string?,
	history_entry: (tab: state.Tab) -> any,
	closing: (tab: state.Tab, done: (busy: boolean) -> ()) -> (),
	close: (tab: state.Tab) -> (),
	Terminal: (props: { key: string, tab: string, project: any?, session: any? }) -> Node,
}
local Terminal: TerminalModule? = nil
do
	local ok, found = pcall(function(): TerminalModule
		return (require :: any)("@app/screens/panel/terminal")
	end)
	if ok then
		Terminal = found
	else
		print(`zeron-zgx: the panel's terminals didn't load: {found}`)
	end
end

type LaneModule = {
	Tab: (props: { tab: any }) -> Node,
	title: (tab: any) -> string,
	icon: (tab: any) -> string,
	tile: (tab: any, size: number?) -> Node,
	state: (tab: any) -> string?,
	open_find: (tab: any) -> boolean,
	open_model: (tab: any) -> boolean,
	focus_composer: (tab: any) -> boolean,
}
local Lanes: LaneModule? = nil
local lanes_card: any = nil
do
	local ok, found = pcall(function(): LaneModule
		return (require :: any)("@app/screens/chat/lane_tab")
	end)
	if ok then
		Lanes = found
		lanes_card = (require :: any)("@app/screens/chat/lanes")
	else
		print(`zeron-zgx: the panel's side chats didn't load: {found}`)
	end
end

type BrowserModule = {
	title: (tab: state.Tab) -> string?,
	icon: (tab: state.Tab) -> string?,
	has_keyboard: (tab: state.Tab) -> boolean,
	page_has_keyboard: (tab: state.Tab) -> boolean,
	open_find: (tab: state.Tab) -> (),
	focus_address: (tab: state.Tab) -> boolean,
	close: (tab: state.Tab) -> (),
	Browser: (props: { key: string, tab: string, project: any?, session: any?, open_url: ((url: string) -> ())? }) -> Node,
}
local Browser: BrowserModule? = nil
do
	local ok, found = pcall(function(): BrowserModule
		return (require :: any)("@app/screens/panel/browser")
	end)
	if ok then
		Browser = found
	else
		print(`zeron-zgx: the panel's browser didn't load: {found}`)
	end
end

type HomeModule = { Page: (props: any) -> Node, key: (e: any) -> boolean }
local Home: HomeModule? = nil
do
	local ok, found = pcall(function(): HomeModule
		return (require :: any)("@app/screens/panel/home")
	end)
	if ok then
		Home = found
	else
		print(`zeron-zgx: the panel's home didn't load: {found}`)
	end
end

type Tab = state.Tab

local M = {}

function M.home_key(e: any): boolean
	return Home ~= nil and Home.key(e)
end

-- (Which the chat's own side chats and forks aren't, until they're sent.)
state.transient = function(tab: any): boolean
	return lanes_card ~= nil and tab.chat ~= nil and (lanes_card.unsent:get()[tab.chat] ~= nil or lanes_card.forks:get()[tab.chat] ~= nil)
end

local close_gen: { [string]: number } = {}
local closer: ((id: string) -> ())? = nil
local held_id: ((k: string) -> string?)? = nil
local finish_hold: ((key: string) -> ())? = nil
local shown_key: (() -> string?)? = nil
local is_shown: (() -> boolean)? = nil

local function active_tab(k: string): Tab?
	local id = state.of(k).active
	return if id and not (held_id and held_id(k) == id) then state.find(k, id) else nil
end

local function live_tabs(k: string, skip: string?): { Tab }
	local list = state.of(k).tabs
	if not skip then
		return list
	end
	local live: { Tab } = {}
	for _, tab in list do
		if tab.id ~= skip then
			table.insert(live, tab)
		end
	end
	return live
end

local function terminal_focused(k: string): boolean
	local tab = active_tab(k)
	return tab ~= nil and tab.kind == "terminal" and TermTab.focused(tab.id)
end

M.focus_moved = levels.moved

local no_project_panel = false

local function shell_route(): any
	local ok, route = pcall(function(): any
		return (require :: any)("@app/screens/shell/route")
	end)
	return if ok then route else nil
end

-- (Where the chats are composed: whose panel it is, and where a side chat's tab can be dropped.)
local function shell_split(): any
	local ok, found = pcall(function(): any
		return (require :: any)("@app/screens/shell/split")
	end)
	return if ok then found else nil
end

local function route_key(): string?
	local route = shell_route()
	if not route then
		return nil
	end
	local session = if route.session then route.session:peek() else nil
	local project = if route.project then route.project:peek() else nil
	local page = if route.page then route.page:peek() else nil
	local k = state.key(session, project, page)
	if k or not no_project_panel then
		return k
	end
	return if route.chat and route.chat:peek().name == "home" then state.NO_PROJECT else nil
end

local function panel_open(): boolean
	local files = if shell_view then shell_view.files else nil
	return files ~= nil and files:peek() == true
end

local function set_panel(on: boolean)
	local set_files = (if shell_view then shell_view.set_files else nil) :: ((boolean) -> ())?
	if set_files then
		set_files(on)
	end
end

local function open_if_shown(k: string)
	if k == (route_key() or (if shown_key then shown_key() else nil)) then
		set_panel(true)
		levels.take("panel")
	end
end

-- With nothing open the panel shows the launcher, no tab of anyone's yet.
local ALONE: { Tab } = { { id = "launcher", kind = "launcher" } }

local function finish_before_open(k: string)
	if finish_hold then
		finish_hold(k)
	end
end

-- Whether the panel has the keys: its tab's own content too (a terminal, a page).
local function has_keys(k: string): boolean
	return levels.now:peek() == "panel" or terminal_focused(k)
end

-- (Files': its tree's tab, not a file's.)
local function is_first(t: Tab, kind: state.Kind): boolean
	return t.kind == kind and t.path == nil
end

local function toggle_kind(kind: state.Kind): boolean
	local k = route_key() or (if shown_key then shown_key() else nil)
	if not k then
		return false
	end
	finish_before_open(k)
	local s = state.of(k)
	local active = active_tab(k)
	if panel_open() and active and is_first(active, kind) then
		if is_shown == nil or is_shown() then
			set_panel(false)
		else
			set_panel(true)
		end
		return true
	end
	local first: string? = nil
	for _, t in s.tabs do
		if is_first(t, kind) then
			first = t.id
			break
		end
	end
	if first then
		state.choose(k, first)
	else
		state.open(k, kind)
	end
	set_panel(true)
	levels.take("panel")
	return true
end

local function show_kind(kind: state.Kind): boolean
	local k = route_key() or (if shown_key then shown_key() else nil)
	if not k then
		return false
	end
	local active = active_tab(k)
	if panel_open() and active and is_first(active, kind) then
		if is_shown and not is_shown() then
			set_panel(true)
		end
		return true
	end
	return toggle_kind(kind)
end

function M.show_files(): boolean
	return show_kind("files")
end

function M.show_terminal(): boolean
	local k = route_key() or (if shown_key then shown_key() else nil)
	if not k then
		return false
	end
	finish_before_open(k)
	state.open(k, "terminal")
	set_panel(true)
	levels.take("panel")
	return true
end

function M.toggle_files(): boolean
	return toggle_kind("files")
end

function M.toggle_terminal(): boolean
	return toggle_kind("terminal")
end

local function visible_key(): string?
	if is_shown and not is_shown() then
		return nil
	end
	return if shown_key then shown_key() else nil
end

function M.step_tab(by: number): boolean
	local k = visible_key()
	if not k or (not has_keys(k)) then
		return false
	end
	local tabs = live_tabs(k, if held_id then held_id(k) else nil)
	local n = #tabs
	if n == 0 then
		return false
	end
	finish_before_open(k)
	local active = state.of(k).active
	local at = 0
	for i, t in tabs do
		if t.id == active then
			at = i
		end
	end
	local to = ((at - 1 + by) % n) + 1
	state.activate(k, tabs[to].id)
	return true
end

-- The launcher, as the panel's New tab; the panel opens for it.
function M.new_tab(): boolean
	local k = route_key() or (if shown_key then shown_key() else nil)
	if not k then
		return false
	end
	finish_before_open(k)
	state.open_launcher(k)
	set_panel(true)
	levels.take("panel")
	return true
end

function M.reopen_tab(n: number?): boolean
	local k = visible_key()
	if not k then
		return false
	end
	finish_before_open(k)
	return state.reopen(k, n) ~= nil
end

-- The app's ⌘F, in a code editor with the keys: its find bar.
function M.find_in_editor(): boolean
	local k = visible_key()
	if not k or not has_keys(k) then
		return false
	end
	local tab = active_tab(k)
	return tab ~= nil and tab.kind == "files" and Files.find ~= nil and Files.find(tab.id)
end

function M.find_in_browser(): boolean
	local k = visible_key()
	if not k or not Browser then
		return false
	end
	local tab = active_tab(k)
	if not tab or tab.kind ~= "browser" then
		return false
	end
	if not has_keys(k) and not Browser.has_keyboard(tab) then
		return false
	end
	Browser.open_find(tab)
	return true
end

function M.find_in_lane(): boolean
	local k = visible_key()
	if not k or not Lanes or not has_keys(k) then
		return false
	end
	local tab = active_tab(k)
	if not tab or (tab.kind ~= "side_chat" and tab.kind ~= "subagent") then
		return false
	end
	return Lanes.open_find(tab)
end

function M.model_in_lane(): boolean
	local k = visible_key()
	if not k or not Lanes or not has_keys(k) then
		return false
	end
	local tab = active_tab(k)
	if not tab or tab.kind ~= "side_chat" then
		return false
	end
	return Lanes.open_model(tab)
end

function M.address_in_browser(): boolean
	local k = if shown_key then shown_key() else nil
	if not k or not Browser or (is_shown and not is_shown()) then
		return false
	end
	local s = state.of(k)
	local tab = if s.active then state.find(k, s.active) else nil
	if not tab or tab.kind ~= "browser" then
		return false
	end
	if not has_keys(k) and not Browser.page_has_keyboard(tab) then
		return false
	end
	return Browser.focus_address(tab)
end

function M.focus_in_lane(): boolean
	local k = if shown_key then shown_key() else nil
	if not k or not Lanes or not has_keys(k) or (is_shown and not is_shown()) then
		return false
	end
	local s = state.of(k)
	local tab = if s.active then state.find(k, s.active) else nil
	if not tab or (tab.kind ~= "side_chat" and tab.kind ~= "subagent") then
		return false
	end
	return Lanes.focus_composer(tab)
end

function M.close_active_tab(): boolean
	local k = visible_key()
	local close_tab = closer
	if not k or not close_tab then
		return false
	end
	local active = active_tab(k)
	if not active and #state.of(k).tabs > 0 then
		return false
	end
	close_tab(if active then active.id else ALONE[1].id)
	return true
end

function M.close_focused_tab(): boolean
	local k = visible_key()
	if not k or (not has_keys(k)) then
		return false
	end
	return M.close_active_tab()
end

local BAND_H = 40

local read = control.value :: (v: any) -> any
local base_name = require("@app/screens/files/paths").base_name
local SessionRow = require("@ds/session_row")

-- The file a Files tab shows, or will once it's built. (Where the tab with no
-- path is the tree's, a file saved with it isn't its: `Files.tree_tabs`.)
local function kept_file(t: Tab): string?
	return if t.path or not Files.tree_tabs then t.file or t.path else nil
end

local function file_of(t: Tab): string?
	return (Files.tab_file(t.id)) or kept_file(t)
end

function M.tab_with_file(key: string, path: string, except: string?): string?
	for _, t in state.of(key).tabs do
		if t.kind == "files" and t.id ~= except then
			if file_of(t) == path then
				return t.id
			end
		end
	end
	return nil
end

function M.open_file(session: any, path: string, project: any?, at: any?)
	local k = state.key(session, project)
	if not k then
		return
	end
	finish_before_open(k)
	local other = M.tab_with_file(k, path)
	local active = active_tab(k)
	local shown: string
	if other then
		state.choose(k, other)
		shown = other
	elseif active and active.kind == "files" and active.path and Files.show_in_tab(active.id, path) then
		shown = active.id
	else
		shown = state.open(k, "files", { path = path })
	end
	if at ~= nil and Files.show_line then
		Files.show_line(shown, path, at)
	end
	open_if_shown(k)
end

function M.show_browser_tab(session: any, id: string): boolean
	local k = state.key(session, nil)
	if not k then
		return false
	end
	finish_before_open(k)
	local tab = state.find(k, id)
	if not tab or tab.kind ~= "browser" then
		return false
	end
	state.choose(k, id)
	open_if_shown(k)
	return true
end

function M.open_url(session: any, url: string?, project: any?, page: any?): boolean
	local k = state.key(session, project, page)
	if not k then
		return false
	end
	finish_before_open(k)
	local found: string? = nil
	if url then
		for _, t in state.of(k).tabs do
			if t.kind == "browser" and not t.profile and t.url == url then
				found = t.id
			end
		end
	end
	if found then
		state.choose(k, found)
	else
		state.open(k, "browser", { url = url })
	end
	open_if_shown(k)
	return true
end

-- What a plugin last said on its tab (`badge`), by the panel and the kind of tab.
local badges = state.badges
local function badge_now(tab: Tab, k: string?): state.Badge?
	return if k and tab.kind == "plugin" then badges:get()[`{k}\0{tab.plugin}\0{tab.plugin_kind}`] else nil
end

-- (The Linux Workbench's dock: a plugin's "shell-terminal" opens there.)
M.open_dock = nil :: ((session: any) -> ())?
-- (There too: a project's action, and a terminal moved out of the panel.)
M.run_in_dock = nil :: ((title: string, run: { [string]: any }) -> ())?
M.to_dock = nil :: ((from: string, id: string) -> ())?

-- A badge is a count, or one status dot; nothing else.
local BADGES = { failed = true, running = true, waiting = true }
local function badge_of(v: any): state.Badge?
	if type(v) ~= "table" then
		return nil
	end
	if type(v.count) == "number" and v.count >= 1 then
		return { count = math.floor(v.count) }
	end
	return if BADGES[v.dot] then { dot = v.dot } else nil
end

-- Whether a plugin's tab says anything of its own: one that only says whose it is (its chat, its project) is the only one of its kind.
local function plain(data: any): boolean
	for name in if type(data) == "table" then data else {} do
		if name ~= "session" and name ~= "project" and name ~= "badge" and name ~= "scope" and name ~= "opened" then
			return false
		end
	end
	return true
end
function M.open_plugin_tab(session: any, tab: { [string]: any })
	if tab.plugin == "project-sandbox" and tab.kind == "shell-terminal" and M.open_dock then
		M.open_dock(session)
		return
	end
	-- (A service's port: a page of the browser's.)
	if tab.plugin == "project-services" and tab.kind == "browser" then
		local url = type(tab.data) == "table" and tab.data.url
		if type(url) == "string" and string.match(url, "^http://localhost:%d+$") then
			M.open_url(session, url, nil, tab.page)
		end
		return
	end
	-- (Source control's checkout chip: the app's own tab.)
	if tab.plugin == "zeron-git" and tab.kind == "worktrees" then
		local chat = if type(session) == "table" then session else (require :: any)("@app/screens/worktrees/data").chat(session)
		if chat then
			(require :: any)("@app/screens/worktrees/actions").show(chat)
		end
		return
	end
	-- (A service's log stands with the shells, where there's a dock.)
	if tab.plugin == "project-services" and tab.kind == "service-log" and M.plugin_in_dock then
		M.plugin_in_dock(tab)
		return
	end
	local page = tab.page
	if type(page) == "table" and page.plugin ~= tab.plugin then
		return
	end
	local k = state.key(session, nil, page)
	if not k then
		return
	end
	-- (What it says on its tab, with the tab or on its own: `badge_only` opens nothing.)
	local data = if type(tab.data) == "table" then tab.data else {}
	if data.badge ~= nil then
		badges:set_key(`{k}\0{tab.plugin}\0{tab.kind}`, badge_of(data.badge))
	end
	if data.badge_only then
		return
	end
	finish_before_open(k)
	local key = data.key
	local address = data.url
	local found: string? = nil
	for _, t in state.of(k).tabs do
		if t.kind == "plugin" and t.plugin == tab.plugin and t.plugin_kind == tab.kind then
			local there = if type(t.data) == "table" then t.data else {}
				local same = if key ~= nil then there.key == key else (plain(data) and plain(there)) or t.title == tab.title or (address ~= nil and there.url == address)
			if same then
				found = t.id
			end
		end
	end
	if found then
		state.choose(k, found)
	else
		state.open(k, "plugin", { plugin = tab.plugin, plugin_kind = tab.kind, title = tab.title, icon = tab.icon, data = tab.data })
	end
	open_if_shown(k)
end

function M.open_lane_tab(session: string, lane: { kind: string, id: string, title: string, data: any? })
	local k = state.key(session, nil)
	if not k then
		return
	end
	finish_before_open(k)
	local found: string? = nil
	for _, t in state.of(k).tabs do
		if t.kind == lane.kind and t.chat == lane.id then
			found = t.id
		end
	end
	if found then
		state.choose(k, found)
	else
		state.open(k, lane.kind :: any, { chat = lane.id, title = lane.title, data = lane.data })
	end
	open_if_shown(k)
end
if lanes_card then
	lanes_card.opener = M.open_lane_tab
end

function M.tab_menu(tab: Tab): { any }
	if tab.kind ~= "side_chat" or not tab.chat or not lanes_card then
		return {}
	end
	if lanes_card.unsent:peek()[tab.chat] ~= nil or lanes_card.forks:peek()[tab.chat] ~= nil then
		return {}
	end
	local sidebar: any = (require :: any)("@app/screens/shell/boundary").load("@app/screens/shell/sidebar")
	local more = if sidebar and sidebar.session_menu then sidebar.session_menu(tab.chat) else nil
	return more or {}
end

local function title_of(tab: Tab): (string, boolean)
	if tab.kind == "launcher" then
		return ui.t("panel.strip.new_tab"):get(), false
	end
	if (tab.kind == "side_chat" or tab.kind == "subagent") and Lanes then
		return Lanes.title(tab), false
	end
	if tab.kind == "plugin" then
		return tab.title or ui.t("panel.tab.plugin"):get(), false
	end
	if tab.kind == "browser" then
		local t = if Browser then Browser.title(tab) else nil
		return if t and t ~= "" then t else ui.t("panel.tab.browser"):get(), false
	end
	if tab.kind == "files" then
		local path, dirty = Files.tab_file(tab.id)
		path = path or kept_file(tab)
		return if path then base_name(path) else ui.t("panel.tab.files"):get(), dirty
	end
	return TermTab.title(tab), false
end

export type Props = { project: any?, session: any?, page: any?, visible: (() -> boolean)?, on_last_closed: (() -> ())?, content: { [any]: any }?, head: { [any]: any }?, [any]: any }


M.Panel = ui.component(function(props: Props): Node
	local project, session, page = props.project, props.session, props.page
	if project == nil and session == nil then
		local route = require("@app/screens/shell/route") :: any
		project, session, page = route.project, route.session, route.page
	end
	if props.no_project then
		no_project_panel = true
	end
	local key = ui.computed(function(): string?
		local k = state.key(read(session), read(project), read(page))
		if k or not props.no_project then
			return k
		end
		local route = shell_route()
		return if not route or (route.chat and route.chat:get().name == "home") then state.NO_PROJECT else nil
	end)
	local leaving = ui.use_state(nil :: { key: string, tab: Tab }?)
	local function held(k: string?): Tab?
		local l = leaving:get()
		return if l and l.key == k then l.tab else nil
	end
	-- (With none open, the launcher stands alone, no tab of anyone's yet.)
	local function tabs(): { Tab }
		local k = key:get()
		local h = held(k)
		if h then
			return { h }
		end
		local list = state.of(k).tabs
		return if #list == 0 then ALONE else list
	end
	local function active(): string?
		local k = key:get()
		local h = held(k)
		if h then
			return h.id
		end
		local s = state.of(k)
		return if #s.tabs == 0 then ALONE[1].id else s.active
	end

	local dialogs = TabDialogs.new()
	local function let_go(k: string, tab: Tab)
		close_gen[`{k}\0{tab.id}`] = nil
		if tab.kind == "terminal" and Terminal and Terminal.close then
			Terminal.close(tab)
		elseif tab.kind == "browser" and Browser then
			Browser.close(tab)
		elseif (tab.kind == "side_chat" or tab.kind == "subagent") and lanes_card then
			lanes_card.watch(tab.id, nil)
		elseif tab.kind == "files" then
			Files.close_tab(tab.id)
		end
	end
	local disposed = false
	local function release(l: { key: string, tab: Tab }, disposing: boolean?)
		if disposed or not leaving:peek() then
			return
		end
		if disposing then
			disposed = true
		else
			leaving:set(nil)
		end
		local cur = state.find(l.key, l.tab.id)
		if cur then
			state.close(l.key, l.tab.id)
		end
		let_go(l.key, cur or l.tab)
	end
	local function finish(k: string)
		local l = leaving:peek()
		if l and l.key == k then
			release(l)
		end
	end
	local function release_held(k: string, id: string): boolean
		local l = leaving:peek()
		if l and l.key == k and l.tab.id == id then
			release(l)
			return true
		end
		return false
	end
	local function hide()
		if props.on_last_closed then
			props.on_last_closed()
		else
			set_panel(false)
		end
	end
	local function close_now(k: string, id: string)
		if disposed then
			if held_id and held_id(k) == id then
				return
			end
			local cur = state.find(k, id)
			if cur then
				state.close(k, id)
				let_go(k, cur)
			end
			return
		end
		if release_held(k, id) then
			return
		end
		local tab = state.find(k, id)
		if not tab then
			return
		end
		local close_with_last = require("@app/screens/settings/prefs").close_panel_with_last_tab:peek() == true
		local list = state.of(k).tabs
		if close_with_last and #list == 1 and list[1].id == id and key:peek() == k then
			local shell_files = if shell_view then shell_view.files else nil
			local was_open = shell_files ~= nil and shell_files:peek() == true
			hide()
			if was_open and shell_files and shell_files:peek() == false then
				leaving:set({ key = k, tab = tab })
				return
			end
		end
		state.close(k, id)
		let_go(k, tab)
	end
	local function close(id: string)
		local k = key:peek()
		if not k then
			return
		end
		local request = `{k}\0{id}`
		local gen = (close_gen[request] or 0) + 1
		close_gen[request] = gen
		if release_held(k, id) then
			return
		end
		local tab = state.find(k, id)
		if not tab then
			close_gen[request] = nil
			if id == ALONE[1].id and #state.of(k).tabs == 0 then
				hide()
			end
			return
		end
		local title, dirty = title_of(tab)
		local function ask(why: "unsaved" | "running")
			dialogs.ask {
				tab = id,
				title = title,
				why = why,
				still = function(): boolean
					return close_gen[request] == gen and state.find(k, id) ~= nil
				end,
				yes = function()
					if close_gen[request] == gen and not (disposed and why == "running") then
						close_now(k, id)
					end
				end,
			}
		end
		if dirty then
			ask("unsaved")
		elseif tab.kind == "terminal" and Terminal and Terminal.closing then
			Terminal.closing(tab, function(busy: boolean)
				if close_gen[request] ~= gen then
					return
				end
				if not busy then
					close_now(k, id)
				elseif not disposed then
					ask("running")
				end
			end)
		else
			close_now(k, id)
		end
	end
	local function close_many(ids: { string })
		for _, id in ids do
			close(id)
		end
	end

	-- The file each Files tab shows, kept with it: a file picked in its tree takes the place of the one it was opened on.
	ui.effect(function()
		local k = key:get()
		for _, t in if k then state.of(k).tabs else {} do
			local file = if t.kind == "files" then (Files.tab_file(t.id)) else nil
			if k and file then
				state.set_file(k, t.id, file)
			end
		end
	end)

	local shell_files = if shell_view then shell_view.files else nil
	local function files_shown(): boolean
		return shell_files == nil or shell_files:get() == true
	end
	local function find(id: string): Tab?
		for _, t in tabs() do
			if t.id == id then
				return t
			end
		end
		return nil
	end
	local function lead(id: string): Node
		local tab = find(id)
		if not tab then
			return ui.div {}
		elseif tab.kind == "launcher" then
			return Icon { name = "plus", size = 16 }
		elseif tab.kind == "terminal" then
			return TermTab.lead(tab)
		elseif tab.kind == "browser" and tab.profile then
			-- (Linux fork) One an agent opened, in a session of its own.
			return Icon { name = "bot", size = 16 }
		elseif tab.kind == "browser" then
			return ui.presence(function(): string
				return if Browser then Browser.icon(tab) or "" else ""
			end, function(path: string): Node
				if path == "" then
					return Icon { name = "global", size = 16 }
				end
				return ui.image { src = path, w = 16, h = 16, fit = "contain", rounded = "$radius.sm" }
			end)
		elseif tab.kind == "plugin" then
			return Icon { name = (tab.icon or "widget") :: any, size = 16 }
		elseif tab.kind == "side_chat" or tab.kind == "subagent" then
			return ui.presence(function(): string
				return if Lanes then Lanes.state(tab) or "" else ""
			end, function(kind: string): Node
				if kind ~= "" then
					return SessionRow.state(kind :: any)
				end
				return if tab.kind == "side_chat" and Lanes then Lanes.tile(tab, 16) else Icon { name = "side-chat", size = 16 }
			end)
		end
		return ui.presence(function(): string
			local path = file_of(tab)
			return if path then base_name(path) else ""
		end, function(name: string): Node
			return if name == "" then Icon { name = "folder-with-files", size = 16 } else FileIcon { name = name, size = 16 }
		end)
	end
	local strip = TabStrip.Bar {
		key = "panel_tab",
		name = "panel-strip",
		label = ui.t("panel.strip.label") :: any,
		scope = function(): string
			return key:get() or ""
		end,
		items = function(): { string }
			local out: { string } = {}
			for _, t in tabs() do
				table.insert(out, t.id)
			end
			return out
		end,
		active = active,
		tool = function(id: string): boolean
			local tab = find(id)
			return tab ~= nil and state.tool(tab) and (tab.kind ~= "files" or file_of(tab) == nil)
		end,
		title = function(id: string): string
			local tab = find(id)
			return if tab then (title_of(tab)) else ""
		end,
		lead = lead,
		count = function(id: string): string?
			local tab = find(id)
			local badge = if tab then badge_now(tab, key:get()) else nil
			return if badge and badge.count then tostring(badge.count) else nil
		end,
		dot = function(id: string): string?
			local tab = find(id)
			if not tab then
				return nil
			end
			local _, dirty = title_of(tab)
			local badge = badge_now(tab, key:get())
			return if dirty then "unsaved" elseif badge then badge.dot else nil
		end,
		status = function(id: string): string?
			local tab = find(id)
			if not tab then
				return nil
			elseif tab.kind == "terminal" then
				local kind = TermTab.kind(id)
				return if kind == "running" then nil else kind
			elseif (tab.kind == "side_chat" or tab.kind == "subagent") and Lanes then
				return Lanes.state(tab)
			end
			local badge = badge_now(tab, key:get())
			return if badge and badge.dot == "failed" then "failed" elseif badge and badge.dot == "waiting" then "approval" else nil
		end,
		go = function(id: string, take_keys: boolean?)
			local k = key:peek()
			if k and not held(k) and state.find(k, id) then
				state.activate(k, id, take_keys)
				levels.set("panel")
			end
		end,
		close = close,
		move = function(id: string, after: string?, before: string?)
			local k = key:peek()
			if k then
				state.place(k, id, after, before)
			end
		end,
		menu = function(id: string): { any }
			local k = key:peek()
			local tab = find(id)
			if not k or not tab then
				return {}
			end
			local function others(side: string?): { string }
				local out: { string } = {}
				local list = tabs()
				local me = table.find(list, tab) or 0
				for i, t in list do
					if t.id ~= id and (side == nil or (side == "left" and i < me) or (side == "right" and i > me)) then
						table.insert(out, t.id)
					end
				end
				return out
			end
			local entries: { any } = TabMenu.entries {
				close = function()
					close(id)
				end,
				close_side = function(side: string?)
					close_many(others(side))
				end,
				reopen = if #(state.closed:peek()[k] or {}) > 0
					then function()
						M.reopen_tab()
					end
					else nil,
			}
			local more = M.tab_menu(tab)
			if tab.kind == "terminal" then
				table.insert(more, { label = locale.s("panel.tab.rename"), icon = "pen", on_select = function()
					dialogs.rename(title_of(tab), function(title: string)
						state.rename(k, id, title)
					end)
				end })
				local history = if Terminal then Terminal.history_entry(tab) else nil
				if history then
					table.insert(more, history)
				end
				if M.to_dock then
					table.insert(more, { label = locale.s("panel.tab.to_dock"), icon = "terminal", on_select = function()
						(M.to_dock :: any)(k, id)
					end })
				end
			end
			if #more > 0 then
				table.insert(entries, { separator = true })
				table.move(more, 1, #more, #entries + 1, entries)
			end
			return entries
		end,
		payload = function(id: string): any
			local tab = find(id)
			local payload: any = {}
			if tab and tab.kind == "files" then
				local path = file_of(tab)
				if path then
					local target = FilePaths.target_of(project, session)
					payload.paths = { path }
					payload.root = if target then target.root else nil
				end
			elseif tab and tab.kind == "side_chat" and tab.chat and not state.transient(tab) then
				payload.session = tab.chat
			end
			return payload
		end,
		on_away = function(away: boolean)
			local splits = shell_split()
			if splits then
				splits.dragging:set(away)
			end
		end,
		extra = function(id: string): { [string]: any }
			local tab = find(id)
			if not tab or tab.kind ~= "files" then
				return { class = "panel-tab", provide = { panel = id } }
			end
			return {
				class = "panel-tab file-tab",
				provide = {
					panel = id,
					file = ui.computed(function(): string?
						return token.file(file_of(tab))
					end),
				},
			}
		end,
		closed = function(): { TabStrip.Closed }
			local k = key:get()
			local out = {}
			local stack = if k then state.closed:get()[k] or {} else {}
			for i = #stack, 1, -1 do
				table.insert(out, { title = (title_of(stack[i].tab)) })
			end
			return out
		end,
		reopen = function(n: number)
			M.reopen_tab(n)
		end,
		tail = IconButton {
			label = ui.t("panel.strip.new_tab"),
			-- zgx-lint: allow(untracked-get)
			tooltip = `{ui.t("panel.strip.new_tab"):get()}  {ui.shortcut_text("cmd+t")}`,
			tooltip_side = "bottom",
			size = "sm",
			tone = "quiet",
			w = TabStrip.H,
			h = TabStrip.H,
			on_click = function()
				local k = key:peek()
				if k then
					finish(k)
					state.open_launcher(k)
					levels.take("panel")
				end
			end,
			Icon { name = "plus", size = 16 },
		},
	}
	local head: { [any]: any } = {
		id = "panel-head",
		w_full = true,
		h = "$zeron.size.bar",
		shrink = 0,
		px = "$space.1",
		border_sides = { 0, 0, 1, 0 },
		border_color = "$border",
		gap = "$space.1",
		items = "center",
		window_drag = true,
		strip,
		-- (Zeron's own page has one in its title bar; the Workbench asks for it here.)
		if M.maximise and shell_view
			then ui.presence(function(): string
				return if string.sub(key:get() or "", 1, 5) ~= "chat:" then "" elseif shell_view.expanded:get() then "collapse" else "expand"
			end, function(which: string): Node
				if which == "" then
					return ui.div {}
				end
				return IconButton {
					id = "panel-maximise",
					icon = if which == "collapse" then "collapse-arrows" else "expand-arrows",
					label = ui.t(if which == "collapse" then "panel.strip.restore" else "panel.strip.maximise"),
					size = "sm",
					tone = "quiet",
					w = TabStrip.H,
					h = TabStrip.H,
					on_click = shell_view.toggle_expanded,
				}
			end)
			else nil,
		ui.show(function(): boolean
			local splits = shell_split()
			return splits ~= nil and #splits.members:get() >= 2 and string.sub(key:get() or "", 1, 5) == "chat:"
		end, function(): Node
			local function owner(): string
				return shell_split().title(string.sub(key:get() or "", 6))
			end
			return ui.row {
				id = "panel-owner",
				h = "$zeron.size.button_sm",
				min_w = 0,
				-- (It gives way before the tabs do.)
				shrink = 1000,
				max_w = 180,
				px = "$space.2",
				items = "center",
				rounded = "$radius.md",
				border = 1,
				border_color = "$border",
				tooltip = ds.Tooltip { function(): string
					return locale.s("panel.strip.owner", { title = owner() })
				end },
				ui.text { owner, literal = true, min_w = 0, truncate = true, text_size = "$font.size.xs", color = "$text.tertiary" },
			}
		end),
		ui.row { hook = "panel.strip", items = "center", gap = "$space.1", shrink = 0 },
		TermTab.Watch {
			tabs = function(): { any }
				return if files_shown() then tabs() else {}
			end,
			front = function(): string?
				return if files_shown() then active() else nil
			end,
		},
	}

	-- (A layout's own: where the strip stands, what else is on it.)
	for k, v in props.head or {} do
		if type(k) == "number" then
			table.insert(head, v)
		else
			head[k] = v
		end
	end
	local strip_row = ui.row(head)

	local function open_kind(kind: state.Kind)
		local k = key:peek()
		if not k then
			return
		end
		finish(k)
		for _, t in state.of(k).tabs do
			if kind == "files" and is_first(t, kind) and Files.tab_file(t.id) == nil then
				state.choose(k, t.id)
				levels.take("panel")
				return
			end
		end
		state.open(k, kind)
		levels.take("panel")
	end
	local function empty_page(k: string, visible: () -> boolean): Node
		if not Home then
			return ds.EmptyState {
				icon = "split-columns",
				size = "sm",
				fill = true,
				title = ui.t("panel.nothing.title") :: any,
				body = ui.t("panel.nothing.body") :: any,
			}
		end
		local sid = if string.sub(k, 1, 5) == "chat:" then string.sub(k, 6) else nil
		return Home.Page {
			key = k,
			open_now = function(): { [string]: boolean }
				local out: { [string]: boolean } = {}
				for _, t in state.of(k).tabs do
					if t.kind == "plugin" and t.plugin_kind then
						out[t.plugin_kind] = true
					elseif t.kind == "files" and t.path == nil then
						out.files = true
					end
				end
				return out
			end,
			session = sid,
			showing = visible,
			keys_on = function(): boolean
				return visible() and (props.visible == nil or props.visible()) and levels.now:peek() == "panel"
			end,
			above = BAND_H,
			open_kind = function(kind: string)
				open_kind(kind :: state.Kind)
			end,
			open_plugin_tab = function(session_id: string, tab: { [string]: any })
				M.open_plugin_tab(session_id, tab)
			end,
			open_action = function(title: string, run: { [string]: any })
				finish(k)
				if M.run_in_dock then
					M.run_in_dock(title, run)
				else
					state.open(k, "terminal", { title = title, run = run })
				end
			end,
			new_side_chat = if lanes_card then lanes_card.new_side_chat else nil,
			fork = if lanes_card then lanes_card.fork else nil,
			side = if lanes_card then lanes_card.side else nil,
			subagents = if lanes_card then lanes_card.subagents else nil,
			open_side = if lanes_card
				then function(session_id: string, child: any)
					lanes_card.open(session_id, { kind = "side_chat", id = child.id, title = child.title })
				end
				else nil,
			open_subagent = if lanes_card then lanes_card.open_subagent else nil,
			open_url = function(session_id: string, url: string)
				M.open_url(session_id, url)
			end,
		}
	end

	local function body(k: string, tab: Tab): Node
		if (tab.kind == "side_chat" or tab.kind == "subagent") and Lanes then
			return Lanes.Tab { tab = tab }
		end
		if tab.kind == "plugin" then
			local plugin = tab.plugin or ""
			if plugin == "zeron" and tab.plugin_kind == "worktrees" then
				return require("@app/screens/worktrees/pane").Tab(tab)
			end
			return require("@app/screens/panel/plugin_body")(tab)
		end
		if tab.kind == "browser" then
			if Browser then
				return Browser.Browser {
					key = k,
					tab = tab.id,
					project = project,
					session = session,
					open_url = function(url: string)
						state.open(k, "browser", { url = url })
					end,
				}
			end
			return ds.EmptyState {
				icon = "global",
				size = "sm",
				fill = true,
				title = ui.t("panel.broken.browser.title") :: any,
				body = ui.t("panel.broken.browser.body") :: any,
			}
		end
		if tab.kind == "files" then
			return Files.Tab {
				project = project,
				session = session,
				view = tab.id,
				initial = kept_file(tab),
				escape_hint = ui.t("panel.escape_hint"):get(),
				open_elsewhere = function(path: string, at: any?): boolean
					local h = held(k)
					if h and h.id == tab.id then
						return true
					end
					local other = M.tab_with_file(k, path, tab.id)
					if other then
						state.activate(k, other)
						if at ~= nil and Files.show_line then
							Files.show_line(other, path, at)
						end
						return true
					end
					return false
				end,
				on_open_in_new_tab = function(path: string)
					local h = held(k)
					if h and h.id == tab.id then
						return
					end
					local other = M.tab_with_file(k, path, if h then h.id else nil)
					if other then
						state.activate(k, other)
					else
						state.open(k, "files", { path = path })
					end
				end,
			}
		end
		if Terminal then
			return Terminal.Terminal { key = k, tab = tab.id, project = project, session = session }
		end
		return ds.EmptyState {
			icon = "terminal",
			size = "sm",
			fill = true,
			title = ui.t("panel.broken.terminals.title") :: any,
			body = ui.t("panel.broken.terminals.body") :: any,
		}
	end

	local own = ui.ref()
	local measured: { width: number? }? = nil
	local files = if shell_view then shell_view.files else nil
	local function showing(): boolean
		if files and files:get() == true then
			return true
		end
		local w = if measured then measured.width else nil
		return w == nil or w > 0.5
	end
	local function closed(): boolean
		return not showing()
	end
	ui.effect(function()
		local l = leaving:get()
		if not l then
			return
		end
		local others = false
		for _, t in state.of(l.key).tabs do
			if t.id ~= l.tab.id then
				others = true
				break
			end
		end
		if key:get() ~= l.key or others or (files and files:get() == true) or closed() then
			release(l)
		end
	end)

	local content = ui.presence(function(): string
		local k = key:get()
		if not k then
			return "none"
		end
		local a = active()
		if a and a ~= ALONE[1].id then
			return `{k}\0{a}`
		end
		if closed() then
			return "shut"
		end
		return `{k}\0{ALONE[1].id}`
	end, function(which: string): Node
		local k = key:peek()
		if which == "shut" then
			return ui.div {}
		end
		if which == "none" or not k then
			return ds.EmptyState {
				icon = "split-columns",
				size = "sm",
				fill = true,
				title = ui.t("panel.nothing.title") :: any,
				body = ui.t("panel.nothing.body") :: any,
			}
		end
		local a = state.of(k).active
		local tab = if a then state.find(k, a) else nil
		local h = leaving:peek()
		if not tab and h and h.key == k then
			tab = h.tab
		end
		if not tab or tab.kind == "launcher" then
			return empty_page(k, showing)
		end
		local ok, built = pcall(body, k, tab)
		if ok then
			return built
		end
		print(`zeron-zgx: a panel tab didn't build: {built}`)
		return ds.EmptyState {
			icon = "danger-triangle",
			size = "sm",
			fill = true,
			title = ui.t("panel.broken.tab.title") :: any,
			body = ui.t("panel.broken.tab.body") :: any,
		}
	end, { w_full = true, grow = 1, min_h = 0, hidden = closed })

	local panes = ui.column {
		w_full = true,
		grow = 1,
		min_h = 0,
		relative = true,
		hidden = closed,
		content,
	}

	local box: { [any]: any } = {}
	for k, v in props do
		if k ~= "project" and k ~= "session" and k ~= "page" and k ~= "no_project" and k ~= "visible" and k ~= "on_last_closed" and k ~= "children" and k ~= "content" and k ~= "head" then
			box[k] = v
		end
	end
	box.id = box.id or "panel"
	box.hook = "panel"
	if box.w == nil and box.w_full == nil then
		box.w_full = true
	end
	if box.h == nil and box.h_full == nil and box.grow == nil then
		box.h_full = true
	end
	box.min_h = 0
	closer = close
	finish_hold = finish
	held_id = function(k: string): string?
		local l = leaving:peek()
		return if l and l.key == k then l.tab.id else nil
	end
	is_shown = props.visible
	shown_key = function(): string?
		return key:peek()
	end
	box.focusable = true
	box.focus = { outline = 0 }
	box.on_focus = function()
		levels.claim("panel")
	end
	box.on_press = function()
		levels.claim("panel")
	end
	local root = box.ref or own
	ui.on_cleanup(levels.add("panel", {
		shown = function(): boolean
			return key:get() ~= nil and (if props.visible then props.visible() else showing())
		end,
		holds = function(): boolean
			local k = key:get()
			local id = if k then state.of(k).active else nil
			local tab = if id then find(id) else nil
			if not tab then
				return false
			end
			return if tab.kind == "terminal" then TermTab.focused(tab.id) else tab.kind == "browser" and Browser ~= nil and Browser.page_has_keyboard(tab)
		end,
		focus = function()
			local k = key:peek()
			local tab = if k then active_tab(k) else nil
			if k and tab and tab.kind == "terminal" then
				state.want_keys(k, tab.id)
				return
			elseif tab and (tab.kind == "side_chat" or tab.kind == "subagent") and Lanes and Lanes.focus_composer(tab) then
				return
			end
			-- (An empty browser tab's is its address, which takes them itself as it's made.)
			if tab and tab.kind == "browser" and not tab.url and Browser then
				Browser.focus_address(tab)
				return
			end
			local el = root:peek()
			if el then
				el:focus()
			end
		end,
		close = function()
			M.close_active_tab()
		end,
		step = function(by: number)
			M.step_tab(by)
		end,
		new = function()
			M.new_tab()
		end,
		reopen = function()
			M.reopen_tab()
		end,
	}))
	ui.on_cleanup(function()
		local l = leaving:peek()
		if l then
			release(l, true)
		end
		disposed = true
		if closer == close then
			closer, finish_hold, held_id, shown_key, is_shown = nil, nil, nil, nil, nil
		end
	end)
	box.on_key = function(e): boolean?
		local k = key:peek()
		if not k then
			return nil
		end
		local s = state.of(k)
		if e.key == "Escape" and not (e.cmd or e.ctrl or e.alt or e.shift) then
			-- (The launcher goes; from anything else, back to the chat.)
			local front = active_tab(k)
			if front and front.kind == "launcher" then
				close(front.id)
			else
				levels.take("page")
			end
			return true
		end
		if e.cmd and not e.shift and not e.alt and string.lower(e.key) == "w" then
			return M.close_active_tab()
		end
		if e.ctrl and string.lower(e.key) == "tab" then
			local h = held(k)
			local tabs = live_tabs(k, if h then h.id else nil)
			local n = #tabs
			if n == 0 then
				return nil
			end
			finish(k)
			local active = state.of(k).active
			local at = 0
			for i, t in tabs do
				if t.id == active then
					at = i
				end
			end
			local to = if e.shift then (if at <= 1 then n else at - 1) else (at % n) + 1
			state.activate(k, tabs[to].id)
			return true
		end
		return nil
	end
	box.ref = box.ref or own
	measured = box.ref
	box.relative = true
	local inner: { [any]: any } = {
		w_full = true,
		grow = 1,
		min_h = 0,
		ui.column { w_full = true, shrink = 0, hidden = closed, strip_row },
		panes,
	}
	for k, v in props.content or {} do
		inner[k] = v
	end
	if inner.w ~= nil then
		local w = inner.w
		inner.w_full = nil
		inner.w = function(): number
			local v = if type(w) == "function" then w() else w
			return ui.raw(math.max(v, 0), "the width the shell lays it out at")
		end
	end
	box[#box + 1] = ui.column {
		w_full = true,
		grow = 1,
		min_h = 0,
		relative = true,
		overflow = "hidden",
		rounded = props.rounded or "$zeron.inset.radius",
		bg = "$zeron.sheet",
		ui.column(inner),
	}
	box[#box + 1] = dialogs.node
	return ui.column(box)
end)

return M
