-- The main window's shortcuts, one list: what the shell's commands are made from (screens/shell/init, each its `ui.command`, its menu item and its key) and what S

export type Key = {
	id: string,
	title: string,
	key: string,
	group: string,
	menu: string,
	reserved: boolean?,
	rule: boolean?,
	elsewhere: boolean?,
}

local M = {}

M.LIST = {
	{ id = "shell.new_chat", title = "New chat", key = "cmd+n", group = "Sessions", menu = "File", reserved = true },
	{ id = "shell.new_project", title = "New project", key = "cmd+shift+n", group = "Sessions", menu = "File", reserved = true },
	{ id = "shell.archive", title = "Archive chat", key = "cmd+shift+a", group = "Sessions", menu = "File", reserved = true },
	{ id = "shell.pin", title = "Pin or unpin this chat", key = "cmd+shift+p", group = "Sessions", menu = "File", reserved = true },
	{ id = "shell.model_picker", title = "Choose model", key = "cmd+/", group = "Sessions", menu = "View", reserved = true },
	{ id = "shell.focus_composer", title = "Focus composer", key = "cmd+l", group = "Sessions", menu = "View" },
	{ id = "shell.toggle_sidebar", title = "Toggle sidebar", key = "cmd+b", group = "Panels", menu = "View", reserved = true },
	{ id = "shell.toggle_files", title = "Toggle panel", key = "cmd+r", group = "Panels", menu = "View", reserved = true },
	{ id = "shell.maximise_panel", title = "Maximise panel", key = "", group = "Panels", menu = "View" },
	{ id = "shell.toggle_files_tab", title = "Toggle files", key = "cmd+e", group = "Panels", menu = "View", reserved = true },
	{ id = "shell.toggle_terminal", title = "Toggle terminal", key = "cmd+j", group = "Panels", menu = "View", reserved = true },
	{ id = "shell.find_in_files", title = "Find in Files", key = "cmd+shift+f", group = "Panels", menu = "View", elsewhere = true },
	{ id = "shell.source_control", title = "Source control", key = "cmd+shift+g", group = "Panels", menu = "View", elsewhere = true },
	{ id = "shell.services", title = "Project services", key = "cmd+shift+s", group = "Panels", menu = "View", elsewhere = true },
	{ id = "panel.annotate", title = "Annotate Element", key = "cmd+shift+i", group = "Panels", menu = "View", elsewhere = true },
	{ id = "panel.new_browser_tab", title = "New Browser Tab", key = "", group = "Panels", menu = "File", elsewhere = true },
	{ id = "panel.focus_address", title = "Open Location", key = "", group = "Panels", menu = "View", elsewhere = true },
	{ id = "panel.reload_page", title = "Reload Page", key = "cmd+shift+r", group = "Panels", menu = "View", elsewhere = true },
	{ id = "shell.new_tab", title = "New tab", key = "cmd+t", group = "Tabs", menu = "File", reserved = true },
	{ id = "shell.close", title = "Close tab", key = "cmd+w", group = "Tabs", menu = "File", reserved = true },
	{ id = "shell.reopen_tab", title = "Reopen closed tab", key = "cmd+shift+t", group = "Tabs", menu = "File", reserved = true },
	{ id = "shell.next_session", title = "Next tab", key = "ctrl+tab", group = "Tabs", menu = "Go", reserved = true },
	{ id = "shell.previous_session", title = "Previous tab", key = "ctrl+shift+tab", group = "Tabs", menu = "Go", reserved = true },
	-- (Not reserved: a terminal has Ctrl+\\ and a code editor Ctrl+Alt+↑ ↓ while they have the keys.)
	{ id = "shell.split_right", title = "Split right", key = "cmd+\\", group = "Tabs", menu = "View" },
	{ id = "shell.next_side", title = "Next side of a split", key = "cmd+alt+arrowright", group = "Tabs", menu = "Go" },
	{ id = "shell.previous_side", title = "Previous side of a split", key = "cmd+alt+arrowleft", group = "Tabs", menu = "Go" },
	-- (F6 and ⇧F6 too, which a menu can't have: the shell's own, outside a terminal.)
	{ id = "shell.next_level", title = "Focus page, panel or dock", key = "cmd+`", group = "Go", menu = "Go", reserved = true },
	{ id = "shell.previous_level", title = "Focus page, panel or dock, backwards", key = "cmd+shift+`", group = "Go", menu = "Go", reserved = true },
	{ id = "shell.next_chat", title = "Next chat in the list", key = "cmd+alt+arrowdown", group = "Go", menu = "Go" },
	{ id = "shell.previous_chat", title = "Previous chat in the list", key = "cmd+alt+arrowup", group = "Go", menu = "Go" },
} :: { Key }
for i = 1, 9 do
	table.insert(M.LIST, { id = `shell.session_{i}`, title = if i == 9 then "Last tab" else `Tab {i}`, key = `cmd+{i}`, group = "Tabs", menu = "Go", reserved = true })
end
for _, k in
	{
		{ id = "shell.palette", title = "Search", key = "cmd+k", group = "App", menu = "File", reserved = true },
		{ id = "shell.check_updates", title = "Check for Updates…", key = "", group = "App", menu = "Application", rule = true },
		{ id = "shell.settings", title = "Settings", key = "cmd+,", group = "App", menu = "Application", reserved = true },
		{ id = "shell.find", title = "Find", key = "cmd+f", group = "App", menu = "Edit" },
		{ id = "shell.dictate", title = "Hold to dictate", key = "cmd+d", group = "App", menu = "Edit", elsewhere = true },
		{ id = "shell.reload", title = "Reload Zeron", key = "", group = "App", menu = "View" },
		{ id = "shell.reload_interface", title = "Reload interface", key = "", group = "App", menu = "View" },
	} :: { Key }
do
	table.insert(M.LIST, k)
end

local by_id: { [string]: Key } = {}
for _, k in M.LIST do
	by_id[k.id] = k
end
function M.get(id: string): Key?
	return by_id[id]
end

M.bound = (if ui ~= nil then ui.persist("shell_keymap", {} :: { [string]: string }) else nil) :: State<{ [string]: string }>

function M.combo(id: string): string
	local own = if M.bound then M.bound:get()[id] else nil
	if own ~= nil then
		return own
	end
	local k = by_id[id]
	return if k then k.key else ""
end
-- For a menu's row: nil without one.
function M.shortcut(id: string): string?
	local combo = M.combo(id)
	return if combo ~= "" then combo else nil
end
function M.key(id: string): () -> string
	return function(): string
		return M.combo(id)
	end
end
function M.customized(id: string): boolean
	return M.bound:get()[id] ~= nil
end
function M.bind(id: string, combo: string)
	local map = table.clone(M.bound:peek())
	local k = by_id[id]
	map[id] = if k and k.key == combo then nil else combo
	M.bound:set(map)
end
function M.reset(id: string)
	if M.bound:peek()[id] ~= nil then
		M.bind(id, (by_id[id] :: Key).key)
	end
end
function M.reset_all()
	if next(M.bound:peek()) ~= nil then
		M.bound:set({})
	end
end
function M.owner(combo: string, id: string?): string?
	local owner = ui.shortcut_owner(combo)
	return if owner ~= id then owner else nil
end

function M.title(k: Key): string
	local n = string.match(k.id, "^shell%.session_(%d+)$")
	if n == "9" then
		return ui.t("shell.keys.title.last_tab"):get()
	elseif n then
		return ui.t("shell.keys.title.session_n", { i = n }):get()
	end
	local key = `shell.keys.title.{(string.gsub(k.id, "%.", "_"))}`
	local said = ui.t(key):get()
	return if said == key then k.title else said
end

local GROUPS: { [string]: string } = {
	Sessions = "shell.keys.group.sessions",
	Panels = "shell.keys.group.panels",
	Tabs = "shell.keys.group.tabs",
	Go = "shell.keys.group.go",
	App = "shell.keys.group.app",
}
function M.group_title(group: string): string
	local key = GROUPS[group]
	return if key then ui.t(key):get() else group
end

return M
