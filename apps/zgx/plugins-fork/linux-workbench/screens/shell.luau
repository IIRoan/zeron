-- The main window, after setup: Zeron's shell.

local ds = require("@ds")
local auth = require("@account/auth")
local activity = require("@app/screens/shell/activity")
local sessions = require("@account/sessions")
local route = require("@app/screens/shell/route")
local boundary = require("@app/screens/shell/boundary")
local view = require("@app/screens/shell/view")
local Links = require("@ds/links")
local plugin_links = require("@app/screens/shell/plugin_links")
local MenuAt = require("@ds/menu_at")
local prefs = require("@app/screens/settings/prefs")
local fit = require("@app/screens/shell/fit")
local keys = require("@app/screens/shell/keys")
local host = require("@app/screens/settings/host")
local appearance = require("@app/screens/shell/appearance")
local motion = require("@ds/motion")
local CommandPalette = require("@ds/command_palette")
local fork_layout = require("./fork_layout")

for _, module in {
	"@app/screens/shell/sidebar",
	"@app/screens/shell/page",
	"@app/screens/shell/title_bar",
	"@app/screens/shell/palette",
	"@app/screens/shell/add_project",
	"@app/screens/shell/settings",
	"@app/screens/settings",
	"@app/screens/chat",
	"@app/screens/panel",
	"@app/screens/files",
} do
	boundary.load(module)
end

local seen_told: string? = nil

return function(): Node
	route.make()
	local files = view.files
	local collapsed = ui.computed(function(): boolean
		return view.collapsed:get() or not fit.current:get().sidebar
	end)
	local function sidebar_limit(): number
		return fit.sidebar_room:get()
	end
	local sidebar_seen_vw = fit.viewport:peek()
	local function sidebar_direct(): boolean
		local vw = fit.viewport:get()
		local moved = vw ~= sidebar_seen_vw
		sidebar_seen_vw = vw
		return moved
	end

	local runs: { [string]: () -> ...unknown } = {}
	runs["shell.find"] = function()
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.find_in_editor and panel.find_in_editor() then return true end
		if panel and panel.find_in_browser and (panel.find_in_browser :: any)() == true then
			return true
		end
		if panel and panel.find_in_lane and (panel.find_in_lane :: any)() == true then
			return true
		end
		local search: any = boundary.load("@app/screens/settings/search")
		if search ~= nil and search.focus ~= nil and (search.focus :: any)() == true then
			return true
		end
		local find: any = boundary.load("@app/screens/chat/find")
		return find ~= nil and find.open ~= nil and (find.open :: any)() == true
	end
	runs["shell.new_chat"] = function()
		route.new_chat()
		local shared: any = boundary.load("@app/screens/chat/shared")
		if shared and shared.focus then
			shared.focus:add(1)
		end
	end
	runs["shell.focus_composer"] = function()
		if CommandPalette.type_path() or view.palette:peek() or view.add_project:peek() then
			return
		end
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.address_in_browser and (panel.address_in_browser :: any)() == true then
			return
		end
		if panel and panel.focus_in_lane and (panel.focus_in_lane :: any)() == true then
			return
		end
		local name = route.current:peek().name
		if name == "session" or name == "home" then
			local shared: any = boundary.load("@app/screens/chat/shared")
			if shared and shared.focus then
				shared.focus:add(1)
			end
		end
	end
	runs["shell.palette"] = function()
		view.palette:set(not view.palette:peek())
	end
	runs["shell.settings"] = function()
		route.settings()
	end
	runs["shell.check_updates"] = function()
		route.settings("about")
		local about: any = boundary.load("@app/screens/settings/about")
		if about and about.check then
			about.check()
		end
	end
	runs["shell.toggle_sidebar"] = function()
		fit.toggle_sidebar()
	end
	runs["shell.toggle_files"] = function()
		local name = route.chat:peek().name
		if name == "session" or name == "plugin" or name == "home" then
			fit.toggle_panel()
		end
	end
	runs["shell.close"] = function()
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.close_active_tab and (panel.close_active_tab :: any)() then
			return
		end
		if route.current:peek().name == "session" then
			local splits: any = boundary.load("@app/screens/shell/split")
			local focused = if splits then splits.focused:peek() else nil
			if splits and focused and splits.shown:peek() ~= nil then
				splits.close(focused)
				return
			end
			local tabs: any = boundary.load("@app/screens/shell/session_tabs")
			if tabs and tabs.close_showing() then
				return
			end
		end
		ui.invoke("close")
	end
	local function step(by: number)
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.step_tab and (panel.step_tab :: any)(by) then
			return
		end
		local sidebar: any = boundary.load("@app/screens/shell/sidebar")
		local ids: { string } = if sidebar then sidebar.order:peek() else {}
		if #ids == 0 then
			return
		end
		local at = table.find(ids, route.current:peek().session or "")
		local i = if at then (at - 1 + by) % #ids + 1 elseif by > 0 then 1 else #ids
		route.open_session(ids[i])
	end
	runs["shell.next_session"] = function()
		step(1)
	end
	runs["shell.previous_session"] = function()
		step(-1)
	end
	Links.panel = function(url: string): boolean
		local panel: any = boundary.load("@app/screens/panel")
		local session = route.session:peek()
		local page = if session then nil else route.page:peek()
		if not panel or not panel.open_url or not (session or page) then
			return false
		end
		return (panel.open_url :: any)(session, url, route.project:peek(), page) == true
	end
	Links.in_app = function(): boolean
		return prefs.open_links:peek() == "zeron"
	end
	Links.panel_ready = function(): boolean
		return route.session:peek() ~= nil or route.page:peek() ~= nil
	end
	Links.opener = function(url: string): boolean
		if plugin_links.take(route.session:peek(), url) then
			return true
		end
		if prefs.open_links:peek() ~= "zeron" then
			return false
		end
		return (Links.panel :: (string) -> boolean)(url)
	end
	local function panel_call(name: string): () -> ()
		return function()
			local panel: any = boundary.load("@app/screens/panel")
			local call = panel and panel[name]
			if call then
				call()
			end
		end
	end
	runs["shell.toggle_files_tab"] = panel_call("toggle_files")
	runs["shell.toggle_terminal"] = function()
        fork_layout.toggle_terminal()
    end
	-- ⌘/: the composer's model picker (a focused code editor keeps ⌘/ for
	-- its comments: it takes the key first).
	runs["shell.model_picker"] = function()
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.model_in_lane and (panel.model_in_lane :: any)() == true then
			return
		end
		local chat: any = boundary.load("@app/screens/chat")
		if chat and chat.open_model_picker then
			(chat.open_model_picker :: any)()
		end
	end
	runs["shell.archive"] = function()
		local id = route.current:peek().session
		if not id then
			return
		end
		for _, c in sessions.now:peek().chats do
			if c.id == id and c.status ~= "working" then
				local sidebar: any = boundary.load("@app/screens/shell/sidebar")
				if sidebar then
					sidebar.archive(id)
				end
			end
		end
	end
	for i = 1, 9 do
		runs[`shell.session_{i}`] = function()
			local sidebar: any = boundary.load("@app/screens/shell/sidebar")
			local id = sidebar and sidebar.order:peek()[i]
			if id then
				route.open_session(id)
			end
		end
	end
	runs["shell.new_project"] = function()
		if route.current:peek().name == "settings" then
			return
		end
		local add: any = boundary.load("@app/screens/shell/add_project")
		if add then
			if add.shown:peek() then
				add.shown:set(false)
			else
				add.open()
			end
		end
	end
	runs["shell.reload"] = function()
		host.invoke("app.relaunch")
	end
	runs["shell.reload_interface"] = function()
		host.invoke("app.reload_interface")
	end
	runs["shell.pin"] = function()
		local s = route.current:peek().session
		local sidebar = boundary.load("@app/screens/shell/sidebar")
		if s and sidebar then
			sidebar.pin(s)
		end
	end
	for _, k in keys.LIST do
		local run = runs[k.id]
		if run then
			local jump = string.match(k.id, "^shell%.session_%d$") ~= nil
			ui.command {
				id = k.id,
				title = keys.title(k),
				menu = k.menu,
				key = keys.key(k.id),
				reserved = k.reserved,
				run = function()
					local sidebar: any = boundary.load("@app/screens/shell/sidebar")
					if sidebar and sidebar.key_pressed then
						sidebar.key_pressed(jump)
					end
					run()
				end,
			}
			if k.rule then
				ui.command { separator = true, menu = k.menu }
			end
		end
	end

	local finished = ui.computed(function(): string?
		local s = route.session:get()
		if not s then
			return nil
		end
		for _, c in sessions.now:get().chats do
			if c.id == s.id and (c.status == "done" or c.status == "failed") then
				return c.id
			end
		end
		return nil
	end)
	ui.effect(function()
		local id = finished:get()
		if id == seen_told then
			return
		end
		seen_told = id
		if id then
			sessions.seen(id)
		end
	end)
	local was_signed_in = auth.signed_in:peek()
	ui.effect(function()
		local state = auth.state:get()
		if state == "signed_in" then
			was_signed_in = true
		elseif state == "signed_out" and was_signed_in then
			was_signed_in = false
			ui.invoke("app.onboard")
		end
	end)

	local root = ui.ref()
	local function window_w(): number
		return root.width or 1240
	end
	local function in_settings(): boolean
		return route.current:get().name == "settings"
	end
	local was_settings = in_settings()
	ui.effect(function()
		local now = in_settings()
		if was_settings and not now then
			ui.after(0, function()
				local el = root:peek()
				if el then
					el:blur()
				end
			end)
		end
		was_settings = now
	end)
	local function settings_view(): Node
		return
		ui.show(
				in_settings,
				ui.column {
					id = "shell-settings",
					w_full = true,
					h_full = true,
					focusable = true,
					focus = { outline = 0 },
					on_mount = function(el)
						el:focus()
					end,
					on_key = function(e): boolean
						if e.key == "Escape" then
							route.leave_settings()
							return true
						end
						return false
					end,
					boundary.screen(boundary.named("shell.boundary.screen.settings"), "@app/screens/shell/settings", function(settings): Node
						return settings.View({ inset = true, collapsed = collapsed :: any })
					end),
				}
			)
	end
	return ui.column {
		ref = root,
		on_resize = function(size)
			fit.set_viewport(math.max(0,size.w-44))
		end,
		id = "shell",
		on_aux_click = route.aux_click,
		theme = function()
			local tokens = table.clone(ds.look.window_theme() or {})
			-- Popups must cover the content beneath them, including when the
			-- window itself uses glass. Keep each theme's own menu colour.
			tokens["zeron.menu.tint"] = "alpha({zeron.menu.solid}, 1)"
			tokens["zeron.menu.blur"] = 0
			tokens["menu.bg"] = "{zeron.menu.tint}"
			return tokens
		end,
		provide = {
			appearance = ui.computed(function(): string
				local kind = ui.theme.kind()
				return if kind == "light" or kind == "high-contrast-light" then "light" else "dark"
			end),
			route = ui.computed(function(): { [string]: string }
				local c = route.current:get()
				return { name = c.name, session = c.session, page = c.page } :: any
			end),
		},
		w_full = true,
		h_full = true,
		relative = true,
        -- Agents' browser tabs no view shows, out of sight (their pages
        -- live only while a box shows them).
        require("@app/screens/panel/browser_agents").Stage {},
        require("./project_icons").View {},
        require("./release_notes").View {},
		-- A bare Escape nothing took (nothing focused): the chat's, which
		-- stops its turn when settings say Escape does (and does nothing
		-- otherwise). Menus and dialogs have it first, holding focus. Keys
		-- bubble here from whatever has focus, too.
		on_key = function(e): boolean
			local sidebar: any = boundary.load("@app/screens/shell/sidebar")
			if sidebar and sidebar.key_pressed then
				sidebar.key_pressed(string.match(e.key, "^[1-9]$") ~= nil and not (e.shift or e.alt or (e.ctrl and e.meta)))
			end
			if e.key == "Escape" and not (e.shift or e.cmd or e.alt or e.ctrl) then
				local store: any = boundary.load("@app/screens/chat/store")
				return store ~= nil and store.escape ~= nil and (store.escape :: any)() == true
			end
			if e.key == "i" and not (e.editing or e.shift or e.cmd or e.alt or e.ctrl or e.meta or e["repeat"]) then
				local name = route.current:peek().name
				if name == "session" or name == "home" then
					local shared: any = boundary.load("@app/screens/chat/shared")
					if shared and shared.focus then
						shared.focus:add(1)
						return true
					end
				end
			end
			local panel: any = boundary.load("@app/screens/panel")
			if panel and panel.home_key and (panel.home_key :: any)(e) == true then
				return true
			end
			return false
		end,
		on_focus = function()
			local panel: any = boundary.load("@app/screens/panel")
			if panel and panel.focus_moved then
				(panel.focus_moved :: any)()
			end
		end,
		-- The Linux fork's window: the theme's chrome (its `shell`, which
		-- the menus' tint is made of), opaque, as the desktop app's was;
		-- the chats on it with no card of their own.
		bg = function(): string
			local tint = tostring(ui.theme.get("zeron.menu.tint") or "")
			local rgb = string.match(tint, "^#(%x%x%x%x%x%x)")
			return if rgb then ui.raw(`#{rgb}`, "the theme's chrome, opaque: its menus' tint without the alpha") else "$zeron.window"
		end,
		-- The chats: the sidebar, the page (its composer, a session's files),
		-- the rail and the title bar. Kept while settings shows, out of
		-- sight and out of the way, so they come back as they were (scroll,
		-- draft, files and all).
		ui.column {
			id = "shell-chats",
			w_full = true,
			h_full = true,
			relative = true,
			ui.row {
				grow = 1,
				min_h = 0,
				w_full = true,
				fork_layout.Activity(),
				boundary.screen(boundary.named("shell.boundary.screen.page"), "@app/screens/shell/page", function(Page): Node
					return Page {
						files = files,
						width = function() return math.max(0, window_w() - 44) end,
						away = in_settings,
						settings = settings_view,
					}
				end, { pass = true }),
				-- The chat list at the right (the Linux fork's layout); Settings
				-- stand in its place and the page's, under the top bar.
				ui.div {
					h_full = true,
					shrink = 0,
					hidden = in_settings,
					boundary.screen(boundary.named("shell.boundary.screen.sidebar"), "@app/screens/shell/sidebar", function(Sidebar): Node
						return Sidebar { collapsed = collapsed :: any, limit = sidebar_limit, direct = sidebar_direct, top = ds.TitleBar.bar_height }
					end),
				},
			},
			if view.rail
				then ui.div {
					id = "shell-rail",
					absolute = true,
					hidden = in_settings,
					left = ds.island.metrics().inset,
					bottom = ds.island.metrics().inset,
					boundary.screen(boundary.named("shell.boundary.screen.rail"), "@app/screens/shell/sidebar", function(Sidebar): Node
						return Sidebar { collapsed = collapsed :: any, island = true }
					end, { pass = true }),
				}
				else nil,
			boundary.screen(boundary.named("shell.boundary.screen.title_bar"), "@app/screens/shell/title_bar", function(TitleBar): Node
				return TitleBar {
					collapsed = collapsed :: any,
					files = files,
					art = function(): boolean
						return false
					end,
					panel_on_home = true,
				}
			end, { pass = true }),
		},
		ui.div {
			absolute = true,
			left = 0,
			top = 0,
			w = 0,
			h = 0,
			overflow = "visible",
			pointer_events = "none",
			hidden = in_settings,
			ui.presence(function(): string
				local sidebar: any = boundary.load("@app/screens/shell/sidebar")
				local c = sidebar and sidebar.card:get()
				return if c then c.id else ""
			end, function(id: string): Node
				local sidebar: any = boundary.load("@app/screens/shell/sidebar")
				local at = sidebar and sidebar.card:peek()
				if id == "" or not at then
					return ui.div {}
				end
				local function chat(): any
					local now = sessions.now:get()
					for _, list in { now.chats, now.archived or {} } do
						for _, c in list do
							if c.id == id then
								return c
							end
						end
					end
					return nil
				end
				local function device(): (string?, boolean)
					local c = chat()
					for _, d in sessions.devices:get() do
						if c and d.id == c.device then
							return d.name, d.here or d.id == sessions.here:get()
						end
					end
					return nil, false
				end
				local card = ui.ref()
				return ui.div {
					pointer_events = "none",
					w = function(): number
						return root.width or 0
					end,
					h = function(): number
						return root.height or 0
					end,
					ui.div {
						ref = card,
						absolute = true,
						-- (Linux fork) Left of the row when the right has no room:
						-- the chat list is at the window's right.
						left = function(): number
							local w = card.width or 300
							local right = at.x + at.w + 10
							return if right + w <= (root.width or 0) - 8 then right else math.max(8, at.x - w - 10)
						end,
						-- (Beside the row's top, kept inside the window.)
						top = function(): number
							local h = card.height or 0
							return math.max(8, math.min(at.y, (root.height or 0) - h - 8))
						end,
						-- (Linux fork) The usage card, for ds.SessionCard.
						require("./chat_usage") {
							id = id,
							project = function(): string?
								local c = chat()
								return if c then c.project else nil
							end,
							title = function(): string
								local c = chat()
								return if c then c.title else ""
							end,
							device = function(): string?
								return (device())
							end,
							here = function(): boolean
								local _, here = device()
								return here
							end,
							waiting = function(): string?
								local c = chat()
								if not c or c.status ~= "waiting" then
									return nil
								end
								local names: { [string]: string } = {}
								for _, d in sessions.devices:get() do
									names[d.id] = d.name
								end
								return activity.waiting_on(c, names)
							end,
							project_name = function(): string?
								local c = chat()
								if not c or not c.project then
									return nil
								end
								for _, p in sessions.projects:get() do
									if p.id == c.project then
										return p.name
									end
								end
								return nil
							end,
							branch = function(): string?
								local c = chat()
								return if c then c.branch else nil
							end,
						},
					},
				}
			end, {
				w_full = true,
				h_full = true,
				enter = motion.transition({ opacity = { 0, 1 }, duration = 140 }),
				exit = motion.transition({ opacity = 0, duration = 100 }),
			}),
		},
		ds.toast.Host {},
		MenuAt.Host {},
		boundary.screen(boundary.named("shell.boundary.screen.update_watch"), "@app/screens/engine/update", function(update): Node
			return update.Watch()
		end, { pass = true }),
		ui.div {
			absolute = true,
			left = 0,
			top = 0,
			boundary.screen(boundary.named("shell.boundary.screen.search"), "@app/screens/shell/palette", function(Palette): Node
				return Palette()
			end),
			boundary.screen(boundary.named("shell.boundary.screen.new_project"), "@app/screens/shell/add_project", function(AddProject): Node
				return AddProject()
			end),
		},
	}
end
