-- The tools rail, the window's tool bar at its left: the checkout's tools,
-- the project's, then the shell. A tool is on while its tab is the one in
-- front of the panel (the terminal: while this chat's dock shows).
local ds = require("@ds")
local HoverCard = require("@ds/hover_card")
local SVGS: { [string]: string } = require("@ds/icon_svgs")
local Kbd = require("@ds/kbd")
local Tooltip = require("@ds/tooltip")
local icon_button = require("@ds/icon_button")
local motion = require("@ds/motion")
local route = require("@app/screens/shell/route")
local keys = require("@app/screens/shell/keys")
local view = require("@app/screens/shell/view")
local fit = require("@app/screens/shell/fit")
local lanes = require("@app/screens/chat/lanes")
local state = require("@app/screens/panel/state")
local fork_layout = require("./fork_layout")
local search = require("./files_search")

local M = {}

local BUTTON = 32

local plugins = ui.shared("plugins", { list = {} } :: any)
local function enabled(id: string): boolean
	for _, plugin in plugins:get().list or {} do
		if plugin.id == id then
			return plugin.status == "on"
		end
	end
	return false
end

local function panel(): any
	return require("@app/screens/panel")
end

-- The tab in front of the panel, while the panel shows. (Settings stand in
-- the panel's place.)
local front = ui.computed(function(): any
	local chat = route.session:get()
	if not chat or route.current:get().name == "settings" or not view.files:get() or not fit.current:get().right then
		return nil
	end
	local s = state.of(state.key(chat, nil))
	for _, tab in s.tabs do
		if tab.id == s.active then
			return tab
		end
	end
	return nil
end)

-- A chat's side chats and subagents, listed in the panel's New tab: `any` it
-- has some, `count` how many are at work, `shown` it's in front.
local details = {}
M.details = details
function details.any(): boolean
	local chat = route.session:get()
	return chat ~= nil and (#lanes.side(chat.id) > 0 or #lanes.subagents() > 0 or lanes.badge() > 0)
end
details.count = lanes.badge
details.shown = ui.computed(function(): boolean
	local tab = front:get()
	return route.session:get() ~= nil and route.current:get().name ~= "settings" and view.files:get() and fit.current:get().right and (tab == nil or tab.kind == "launcher")
end)
function details.toggle()
	if details.shown:peek() then
		fit.toggle_panel()
	else
		panel().new_tab()
	end
end

local function plugin_in_front(id: string): () -> boolean
	return function(): boolean
		local tab = front:get()
		return tab ~= nil and tab.kind == "plugin" and tab.plugin == id
	end
end
local function exploring(mode: string): () -> boolean
	return function(): boolean
		local tab = front:get()
		return tab ~= nil and tab.kind == "files" and search.mode:get() == mode
	end
end
local function leave_settings()
	if route.current:peek().name == "settings" then
		route.leave_settings()
	end
end

-- What each tool does, by the rail and by its key.
local runs: { [string]: (chat: any) -> () } = {}
local function plugin_tab(plugin: string, kind: string, title: string, icon: string): (chat: any) -> ()
	return function(chat: any)
		if chat and enabled(plugin) then
			panel().open_plugin_tab(chat, { plugin = plugin, kind = kind, title = title, icon = icon, data = { session = chat.id, project = chat.project } })
		end
	end
end
function runs.explorer()
	search.mode:set("files")
	panel().show_files()
end
function runs.find()
	search.show()
end
runs.git = plugin_tab("zeron-git", "git-changes", "Source control", "git-branch")
function runs.services(chat: any)
	if chat then
		plugin_tab("project-services", "services", "Services", "widget")(chat)
	elseif enabled("project-services") then
		-- (With no chat, the services running anywhere.)
		route.plugin_page("project-services", "running-services")
	end
end
runs.sandbox = plugin_tab("project-sandbox", "sandbox", "Sandbox", "shield-check")
runs.vm = plugin_tab("windows-vm", "windows-vm", "Windows VM", "monitor")
function runs.terminal()
	fork_layout.toggle_terminal()
end
function runs.review()
	route.plugin_page("pr-review", "review")
end
function M.run(name: string)
	leave_settings()
	runs[name](route.session:peek())
end

type Tool = {
	run: string | (() -> ()),
	icon: string,
	label: string,
	needs: string?,
	key: string?,
	plugin: string?,
	on: () -> boolean,
	mark: (() -> Node)?,
}

local function tip(tool: Tool, idle: () -> boolean): Node
	return HoverCard.Tip {
		px = "$space.2",
		h = 28,
		justify = "center",
		ui.row {
			gap = "$space.2",
			items = "center",
			ui.text { ui.t(tool.label), text_size = "$font.size.xs", color = "$text.primary" },
			if tool.needs
				then ui.show(idle, ui.text { ui.t(tool.needs), text_size = "$font.size.xs", color = "$text.tertiary" })
				else nil,
			if tool.key
				then ui.presence(function(): string
					return keys.combo(tool.key :: string)
				end, function(combo: string): Node
					return if combo == "" then ui.div {} else Kbd { keys = combo }
				end)
				else nil,
		},
	}
end

-- An icon's closed shapes, filled: what a tool that is on wears under its
-- lines. (Open strokes would close across the glyph, so they stay lines.)
local function solid(name: string): string
	local src = SVGS[if name == "magnifer" then "search" else name] or ""
	local shapes = {}
	for shape in string.gmatch(src, "<[cpr][^>]*/>") do
		local path = string.match(shape, ' d="([^"]*)"')
		if path == nil or string.match(path, "[zZ]%s*$") then
			table.insert(shapes, (string.gsub(shape, ' stroke[%w%-]*="[^"]*"', "")))
		end
	end
	return `code:<svg xmlns="http://www.w3.org/2000/svg" viewBox="{string.match(src, 'viewBox="([^"]*)"') or "0 0 24 24"}" fill="currentColor">{table.concat(shapes)}</svg>`
end

local function button(tool: Tool): Node
	local function idle(): boolean
		return tool.needs ~= nil and route.session:get() == nil
	end
	local node = ui.row {
		w = fork_layout.RAIL,
		h = BUTTON,
		shrink = 0,
		relative = true,
		items = "center",
		justify = "center",
		ui.div {
			absolute = true,
			left = 0,
			top = 8,
			w = 2,
			h = 16,
			rounded = "$radius.full",
			bg = "$accent",
			pointer_events = "none",
			opacity = motion.tween(ui.computed(function(): number
				return if tool.on() then 1 else 0
			end), motion.hover()),
			scale_y = motion.tween(ui.computed(function(): number
				return if tool.on() then 1 else 0
			end), { duration = 160, ease = "out(3)" }),
		},
		icon_button.Explained {
			label = ui.t(tool.label),
			w = BUTTON,
			h = BUTTON,
			selected = tool.on,
			color = function(): string?
				return if tool.on() then "$text.primary" else "$text.tertiary"
			end,
			opacity = function(): number
				return if idle() then 0.45 else 1
			end,
			disabled = idle,
			tooltip = tip(tool, idle),
			tooltip_placement = { side = "right", align = "center", offset = 8 },
			on_click = function()
				local run = tool.run
				if type(run) == "function" then
					leave_settings()
					run()
				else
					M.run(run)
				end
			end,
			ui.div {
				relative = true,
				w = 16,
				h = 16,
				ui.svg {
					src = solid(tool.icon),
					absolute = true,
					left = 0,
					top = 0,
					w = 16,
					h = 16,
					tint = "currentColor",
					aria_hidden = true,
					opacity = motion.tween(ui.computed(function(): number
						return if tool.on() then 0.22 else 0
					end), motion.hover()),
				},
				ds.Icon { name = tool.icon :: any, size = 16 },
			},
		},
		if tool.mark then tool.mark() else nil,
	}
	local plugin = tool.plugin
	if not plugin then
		return node
	end
	return ui.show(function(): boolean
		return enabled(plugin)
	end, node)
end

-- What a plugin says on its tool, from what it already knows: Source
-- control's uncommitted files, a failed service.
local function mark(name: string): () -> Node
	return function(): Node
		return ui.div {
			absolute = true,
			right = ui.raw(1, "over the icon's top right"),
			top = -5,
			pointer_events = "none",
			ui.slot(`linux-workbench.rail.{name}`, { items = "end" }),
		}
	end
end

local function rule(): Node
	return ui.div { w = 16, h = 1, my = "$space.1", shrink = 0, bg = "$border" }
end

function M.Rail(): Node
	-- Buttons the desktop asks for at the left stand over the rail's top: the
	-- mark gives them its place.
	local function buttons_left(): boolean
		local controls, area = ui.window.controls:get(), ui.window.titlebar_area:get()
		return controls ~= nil and area ~= nil and controls.x < area.x
	end
	return ui.column {
		id = "fork-activity",
		role = "toolbar",
		label = ui.t("shell.rail.label"),
		w = fork_layout.RAIL,
		h_full = true,
		shrink = 0,
		items = "center",
		gap = "$space.1",
		window_drag = true,
		-- (The open chat, for what the plugins say on their tools.)
		provide = {
			session = ui.computed(function(): string?
				local s = route.session:get()
				return if s then s.id else nil
			end),
		},
		ui.div {
			id = "fork-brand",
			w = fork_layout.RAIL,
			h = "$zeron.size.bar",
			shrink = 0,
			items = "center",
			justify = "center",
			role = "img",
			label = "Zeron",
			tooltip = Tooltip.of("Zeron"),
			tooltip_placement = { side = "right", align = "center", offset = 8 },
			opacity = function(): number
				return if buttons_left() then 0 else 1
			end,
			ui.svg { src = `code:{require("../ui/solace_logo")}`, w = 20, h = 20, tint = "$text.primary", aria_hidden = true },
		},
		button { run = "explorer", icon = "folder", label = "shell.rail.explorer", needs = "shell.rail.needs.checkout", key = "shell.toggle_files_tab", on = exploring("files") },
		button { run = "find", icon = "magnifer", label = "shell.rail.find", needs = "shell.rail.needs.search", key = "shell.find_in_files", on = exploring("code") },
		button { run = "git", icon = "git-branch", label = "shell.rail.source_control", needs = "shell.rail.needs.checkout", key = "shell.source_control", plugin = "zeron-git", on = plugin_in_front("zeron-git"), mark = mark("git") },
		rule(),
		require("@app/screens/panel/browser_picker") {
			session = route.session,
			anchor = function(click): Node
				return button {
					run = click,
					icon = "global",
					label = "shell.rail.browser",
					needs = "shell.rail.needs.browse",
					on = function(): boolean
						local tab = front:get()
						return tab ~= nil and tab.kind == "browser"
					end,
				}
			end,
		},
		button { run = "services", icon = "widget", label = "shell.rail.services", key = "shell.services", plugin = "project-services", on = plugin_in_front("project-services"), mark = mark("services") },
		button { run = "sandbox", icon = "shield-check", label = "shell.rail.sandbox", needs = "shell.rail.needs.sandbox", plugin = "project-sandbox", on = plugin_in_front("project-sandbox") },
		button { run = "vm", icon = "monitor", label = "shell.rail.vm", needs = "shell.rail.needs.vm", plugin = "windows-vm", on = plugin_in_front("windows-vm") },
		button {
			run = "review",
			icon = "pull-request",
			label = "shell.rail.review",
			plugin = "pr-review",
			on = function(): boolean
				local c = route.current:get()
				return c.name == "plugin" and c.plugin == "pr-review"
			end,
		},
		rule(),
		button {
			run = "terminal",
			icon = "terminal",
			label = "shell.rail.terminal",
			needs = "shell.rail.needs.checkout",
			key = "shell.toggle_terminal",
			on = function(): boolean
				return fork_layout.terminal:get() and route.session:get() ~= nil
			end,
		},
	}
end

return M
