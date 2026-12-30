local Prefs=require("./prefs")
-- The main window's page, beside the sidebar: where the route is (a new
-- chat over its wallpaper, a session, settings), the window's one composer
-- over it, travelling between a new chat and a session (the chat page's),
-- and a session's files beside it (the files pane's), shown and hidden by
-- the title bar's toggle.
--
-- `Page { files = state, width = fn }`: `files` whether a session's files
-- show, `width` the window's (the wallpaper is laid at it, so it holds
-- still as the sidebar comes and goes).
--
-- The chat page and the files pane are other screens' (`@app/screens/chat`,
-- `@app/screens/files`), each loaded on its own: one that fails to load
-- shows what went wrong in its place, and the rest of the window works.

local ds = require("@ds")
local motion = require("@ds/motion")
local seam = require("@ds/seam")
local locale = require("@ds/locale")
local route = require("@app/screens/shell/route")
local shell_view = require("@app/screens/shell/view")
local fit = require("@app/screens/shell/fit")
local sessions = require("@account/sessions")
local appearance = require("@app/screens/shell/appearance")
local art = require("@app/screens/shell/art")
local boundary = require("@app/screens/shell/boundary")
local splits = require("@app/screens/shell/split")
local SplitHead = require("@app/screens/shell/split_header")
local lanes = require("@app/screens/chat/lanes")
local LaneTab = require("@app/screens/chat/lane_tab")
local chat_shared = require("@app/screens/chat/shared")
local DropOverlay = require("@ds/drop_overlay")
local Dock = require("@app/screens/chat/dock")
local control = require("@ds/control")
local Glass = require("@ds/glass")

export type Props = {
	files: State<boolean>,
	width: () -> number,
	away: (() -> boolean)?,
	settings: (() -> Node)?,
}

-- The sheet (page, panel, dock) stands this far off the window's bottom, and
-- off its right while no chat list is there.
local WINDOW_EDGE = 6
local FILES_MIN, FILES_W = fit.RIGHT_PANE_MIN, 660
local COMPOSER_ROOM = 130
fit.page_holds(function(): number
	return fit.floor_of(splits.across:get(), splits.GAP)
end)

return function(props: Props): Node
	local function away(): boolean
		return props.away ~= nil and props.away()
	end
	local box = ui.ref()
	local conversation_box = ui.ref()
	local px = ui.state("shell_wallpaper_px", 0.5)
	local py = ui.state("shell_wallpaper_py", 0.5)
	local function home(): boolean
		return route.chat:get().name == "home"
	end
	local function in_session(): boolean
		return route.chat:get().name == "session"
	end
	local function on_plugin(): boolean
		return route.current:get().name == "plugin"
	end
	-- (PR Review's page has a header of its own: a pull request's name, checks
	-- and branch. The page's would say its name twice.)
	local function own_header(): boolean
		return on_plugin() and route.current:get().plugin == "pr-review"
	end

	local view = ui.presence(function(): string
		if route.chat:get().name == "plugin" then
			return "none"
		end
		return if in_session() then "session" else "home"
	end, function(kind: string): Node
		if kind == "none" then
			return ui.div {}
		end
		if kind == "session" then
			return boundary.screen(boundary.named("shell.boundary.screen.session_page"), "@app/screens/chat", function(chat): Node
				return chat.Session()
			end)
		end
		return boundary.screen(boundary.named("shell.boundary.screen.new_chat_page"), "@app/screens/chat", function(chat): Node
			return chat.Home()
		end)
	end, { w_full = true, h_full = true })

	local members = ui.computed(function(): { string }
		local list = splits.members:get()
		if #list > 0 then
			return list
		end
		local f = splits.focused:get()
		return if f then { f } else {}
	end)
	local grouped_now = ui.computed(function(): boolean
		return #members:get() >= 2
	end)
	local function grouped(): boolean
		return grouped_now:get()
	end
	-- Fit the two chats to the actual room left by the panel and sidebar.
	-- Only the displayed boxes change. Keep the saved row and its shares
	-- intact so widening the window restores the user's divider position.
	local pane_min = require("@app/screens/shell/fit_policy").PANE_MIN
	local stacked = ui.computed(function(): any
		local tree = splits.shown:get()
		if not tree or tree.kind ~= "row" or #splits.members:get() ~= 2 then
			return nil
		end
		local width = conversation_box.width or 0
		local shares = tree.shares
		local least = if shares and #shares == 2 then math.min(shares[1], shares[2]) else 0.5
		if width > 0 and (width - splits.GAP) * least < pane_min then
			return splits.tree.frames({ kind = "col", children = tree.children }, splits.GAP)
		end
		return nil
	end)
	local function box_of(id: string?): any
		local b = if id then (stacked:get() or splits.shown_frames:get())[id] else nil
		return b or splits.WHOLE
	end
	local panel_open: () -> boolean = function(): boolean
		return false
	end
	local panel_beside: () -> number = function(): number
		return 0
	end

	local pane: ContainerProps = ds.wallpaper.follow(box, px, py, function(): boolean
		return home() and string.find(appearance.showing:peek(), "^plugin:") ~= nil
	end)
	pane.ref = box
	pane.id = "shell-page"
	pane.hook = "shell.page"
	pane.min_w = 0
	pane.overflow = "hidden"
	splits.place(pane, function(): any
		return if grouped() then box_of(splits.focused:get()) else splits.WHOLE
	end)
	-- (A card of its own, its corners clipping the wallpaper. In a split,
	-- every chat's transcript is its pane's own (each kept as the focus
	-- moves, so none is made again and none moves): this is only the frame
	-- of the window's composer, at the focused pane's foot, over that
	-- pane's card, letting the pointer through to it but for the composer.)
	-- (Whole corners: the cards' token, which follows the window's own corner
	-- where the host says it: ds/tokens.)
	-- (The Linux fork's: square, flush.)
	-- (Its edge's room; the edge itself is drawn with the fill, below.)
	pane.border = 1
	pane.border_color = "#00000000"
	local card_shown = motion.tween(ui.computed(function(): number
		return if grouped() then 0 else 1
	end), motion.sidebar)
	local page_card = ui.div {
		id = "shell-page-card",
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		bottom = 0,
		pointer_events = "none",
		-- (The Linux fork's chat has no card: the window's own colour.)
		opacity = card_shown,
	}
	pane.pointer_events = function(): any
		return if grouped() then "none" else "auto"
	end
	ui.effect(function()
		local on = home() and not on_plugin() and appearance.showing:get() ~= "none"
		if art.showing:peek() ~= on then
			art.showing:set(on)
		end
	end)
	table.insert(
		pane,
		ds.Wallpaper {
			effect = appearance.effect_now,
			shown = function(): boolean
				return home() and not on_plugin()
			end,
			width = fit.viewport,
			beside = function(): number
				return panel_beside()
			end,
			picture = function(): any
				return if appearance.showing:peek() == "image" then appearance.image:peek() else nil
			end,
			key = function(): string
				local showing = appearance.showing:get()
				if showing == "image" then
					local image = appearance.image:get()
					return if image then `image:{image.x}:{image.y}:{image.zoom}:{image.path}` else ""
				end
				return if showing == "none" then "" else showing
			end,
			content = function(key: string): Node
				local image = appearance.image:peek()
				if string.find(key, "^image:") and image then
					return ds.wallpaper.Picture { src = image.path, w = image.w, h = image.h, x = image.x, y = image.y, zoom = image.zoom }
				end
				return ui.div { id = "new-chat-background", absolute = true, left = 0, right = 0, top = 0, bottom = 0 }
			end,
			provide = {
				pointer = ui.computed(function(): { x: number, y: number }
					return { x = px:get(), y = py:get() }
				end),
			},
		}
	)
	table.insert(pane, ui.column {
		absolute = true,
		left = 0,
		right = 0,
		pointer_events = function(): any
			return if grouped() then "none" else "auto"
		end,
		top = 0,
		bottom = 0,
		opacity = function(): number
			return if on_plugin() then 0 else 1
		end,
		ui.show(function(): boolean
			return not grouped()
		end, view),
	})
	local chat_store = require("@app/screens/chat/store")
	ui.effect(function()
		local key = if grouped() then `lane.split-{splits.focused:get()}` else "page"
		if chat_shared.at_foot:peek() ~= key then
			chat_shared.at_foot:set(key)
		end
	end)
	ui.effect(function()
		if grouped() then
			chat_store.open(splits.focused:get())
		end
	end)
	local chat_screen = boundary.load("@app/screens/chat")
	if chat_screen and chat_screen.Composer then
		table.insert(pane, boundary.screen(boundary.named("shell.boundary.screen.composer"), "@app/screens/chat", function(c): Node
			return c.Composer()
		end, { pass = true }))
	end
	table.insert(pane, ui.div {})
	local open_chat = ui.computed(function(): sessions.Chat?
		local s = route.session:get()
		if not s then
			return nil
		end
		for _, c in sessions.now:get().chats do
			if c.id == s.id then
				return c
			end
		end
		for _, c in sessions.now:get().archived or {} do
			if c.id == s.id then
				return c
			end
		end
		return nil
	end)
	local has_chat = ui.computed(function(): boolean
		return open_chat:get() ~= nil
	end)
	local function head_preview(id: string?, card: any): Node
		local el = if card then card:peek() else nil
		local cw, ch = if el then el.width or 0 else 0, if el then el.height or 0 else 0
		local w = math.clamp(math.floor(cw * 0.22), 140, 320)
		local h = if cw > 0 then math.floor(w * ch / cw) else 90
		if h > 220 then
			w, h = math.floor(w * 220 / h), 220
		end
		local picture: string? = if el then el:snapshot(math.ceil(w * 2)) else nil
		local title = ""
		for _, c in sessions.now:peek().chats do
			if c.id == id then
				title = c.title
			end
		end
		local card_props: { [any]: any } = {
			w = w,
			h = h,
			overflow = "hidden",
			items = "center",
			justify = "center",
			px = "$space.3",
			color = "$text.primary",
			if picture
				then ui.image { src = picture, absolute = true, left = 0, top = 0, w = w, h = h, fit = "cover" }
				else ds.FadeText { title, min_w = 0, text_size = "$font.size.sm", weight = "$font.weight.medium" },
		}
		Glass.style(card_props, "menu")
		card_props.rounded = "$radius.md"
		return ui.row(card_props)
	end
	local function pane_grip(chat: () -> string?, near: () -> boolean, card: any): Node
		local held = ui.use_state(false)
		local function show(): boolean
			if splits.dragging:get() then
				return held:get()
			end
			return near() and (#splits.members:get() >= 2 or #splits.tabs:get() > 1)
		end
		local face: { [any]: any } = {
			class = "pane-grip",
			w = 26,
			h = 16,
			items = "center",
			justify = "center",
			color = "$text.secondary",
			rounded = "$radius.md",
			bg = function(): string
				return if ds.material.see_through() then "$zeron.composer.tint" else "$zeron.composer.solid"
			end,
			backdrop_blur = function(): number
				return if ds.material.see_through() then 16 else 0
			end,
			pointer_events = "auto",
			cursor = function(): string
				return if held:get() then "grabbing" else "grab"
			end,
			opacity = ui.tween(ui.computed(function(): number
				return if show() then 1 else 0
			end), { duration = 160 }),
			on_drag = function(): any
				local id = chat()
				if not id then
					return nil
				end
				held:set(true)
				splits.dragging:set(true)
				return { split_pane = id, session = id }
			end,
			drag_preview = function(): Node
				return head_preview(chat(), card)
			end,
			drag_preview_anchor = { 0.5, 0 },
			drag_preview_offset = { 0, 18 },
			on_drag_end = function()
				held:set(false)
				splits.dragging:set(false)
			end,
			ds.Icon { name = "grip-horizontal", size = (ui.theme.get("zeron.menu.glyph.size") :: number?) or 16 },
		}
		return ui.row {
			absolute = true,
			top = ui.raw(6, "off the card's top"),
			left = 0,
			right = 0,
			justify = "center",
			pointer_events = "none",
			hidden = function(): boolean
				return not show()
			end,
			ui.column(face),
		}
	end
	local NEAR_TOP = 32
	local function tracks_near(props: { [any]: any }, near: any)
		local was_move = props.on_pointer_move
		props.on_pointer_move = function(e: any)
			if was_move then
				was_move(e)
			end
			local now = e.local_y < NEAR_TOP
			if near:peek() ~= now then
				near:set(now)
			end
		end
		local was = props.on_hover
		props.on_hover = function(inside: boolean)
			if was then
				was(inside)
			end
			if not inside then
				near:set(false)
			end
		end
	end
	local lone_near = ui.use_state(false)
	tracks_near(pane, lone_near)
	table.insert(pane, ui.show(function(): boolean
		return has_chat:get() and not on_plugin() and not grouped()
	end, pane_grip(function(): string?
		local s = route.session:peek()
		return if s then s.id else nil
	end, function(): boolean
		return lone_near:get()
	end, box)))
	local function plugin_page(key: string): Node
		local plugin, page = string.match(key, "^([^/]*)/(.*)$")
		local listed: any = nil
		for _, p in (ui.shared("plugins.pages", {} :: { any }):peek() or {}) :: { any } do
			if p.plugin == plugin and p.id == page then
				listed = p
			end
		end
		local title = if listed then listed.title else "Plugin"
		return ui.column {
			w_full = true,
			h_full = true,
			provide = { page = { id = page, title = title }, panel = { page = { plugin = plugin, id = page } } },
			ui.column {
				class = `plugin-page plugin-{plugin}`,
				w_full = true,
				h_full = true,
				ds.EmptyState {
					icon = "widget",
					size = "sm",
					fill = true,
					title = if listed then title else function(): string
						return locale.s("shell.page.plugin")
					end,
					body = ui.t("shell.page.plugin_off") :: any,
				},
			},
		}
	end
	table.insert(
		pane,
		ui.show(
			function(): boolean
				return route.current:get().name == "plugin"
			end,
			ui.column {
				id = "plugin-page-area",
				absolute = true,
				left = 0,
				right = 0,
				-- (Fork: from the card's top. The strip above is a chat's
				-- header, which a plugin page doesn't have, so it stood empty.)
				top = 0,
				bottom = 0,
				ui.presence(function(): string
					local c = route.current:get()
					return `{c.plugin or ""}/{c.page or ""}`
				end, plugin_page, { w_full = true, h_full = true }),
			}
		)
	)

	local TREE = fit.TREE
	-- The width it would take, its tree docked: as last split (opening, a
	-- neighbour opening or closing) or dragged. Kept across launches.
	local files_w = Prefs.persist("shell_files_width", FILES_W)
	-- Whether a width was chosen (its edge dragged, or keyed): it holds that
	-- width (opened again, another chat's panel, a relaunch), the fit
	-- narrowing it only as it must, as the Linux fork's desktop app kept its
	-- panel's width. Until one is, or after its edge's double-click puts it
	-- back, it opens at its share and keeps to it as the window is resized.
	local chosen = Prefs.persist("shell_panel_width_chosen", false)
	-- Each chat keeps its own (and its shell dock's height): screens/chat_sizes.
	require("./chat_sizes").follow(files_w, chosen)
	local from_x, from_w, resizing = 0, 0, false
	local drag_held = ui.use_state(nil :: { w: number }?)
	local edge_over = ui.use_state(false)
	local edge_drag = seam.drag()
	local stepping = ui.use_state(false)
	-- (Open for this session, and the window has room for it: hidden for
	-- room, it stays open, and comes back as the window widens.)
	-- (A plugin's page has a panel of its own too: its plugin's tabs.)
	-- (The Linux fork's tools step aside for settings, as the chat list does.)
	local shown = ui.computed(function(): boolean
		return props.files:get() and (in_session() or on_plugin() or home()) and fit.current:get().right and not away()
	end)
	local function sidebar_settled(): number
		local f = fit.current:get()
		return if f.sidebar and not shell_view.collapsed:get() then f.sidebar_limit else 0
	end
	local function tree_part(): number
		return if fit.current:get().files then TREE else 0
	end
	local function less_gaps(v: number, sd: number): number
		return v - (if sd > 0 then 0 else WINDOW_EDGE)
	end
	local row_ref = ui.ref()
	local function expanded(): boolean
		return shown:get() and shell_view.expanded:get()
	end
	ui.effect(function()
		if (not shown:get() or expanded()) and (resizing or drag_held:peek() ~= nil) then
			resizing = false
			drag_held:set(nil)
		end
	end)
	local function reserve(): number
		return if on_plugin() then 0 else TREE
	end
	local right_w = ui.state("shell_panel_right_now", math.max(files_w:peek() - reserve(), 0))
	local function right_pref(): number
		return math.max(files_w:get() - reserve(), 0)
	end
	local alloc = { vw = fit.viewport:peek(), side = sidebar_settled(), tree = tree_part(), pref = right_pref(), floor = fit.page_floor:peek() }
	ui.effect(function()
		local vw, side, tree, pref, floor = fit.viewport:get(), sidebar_settled(), tree_part(), right_pref(), fit.page_floor:get()
		local was = alloc
		alloc = { vw = vw, side = side, tree = tree, pref = pref, floor = floor }
		if vw <= 0 or not shown:get() then
			return
		end
		local allowed = fit.panel_room(vw, side, tree, floor)
		local r = right_w:peek()
		local function share(v: number, sd: number): number
			return fit.content_split(math.max(less_gaps(v, sd) - sd - reserve(), 0), floor)
		end
		local toggled = (side > 0) ~= (was.side > 0) and vw == was.vw and floor == was.floor
		if toggled and floor <= fit.CHAT_PANEL_MIN and not shell_view.expanded:peek() then
			if chosen:peek() then
				chosen:set(false)
			end
			local part = share(vw, side)
			alloc.pref = part
			files_w:set(reserve() + part)
			r = math.min(part, allowed)
		elseif pref ~= was.pref then
			r = math.min(pref, allowed)
		elseif not chosen:peek() and floor <= fit.CHAT_PANEL_MIN and floor == was.floor and vw ~= was.vw then
			-- (Its share, outright: adding what the window grew by, as this
			-- did, widened a panel that opens with the window at each launch,
			-- while the window was still coming to its size.)
			local moved_pref = share(vw, side)
			r = math.min(moved_pref, allowed)
			if moved_pref ~= pref then
				alloc.pref = moved_pref
				files_w:set(reserve() + moved_pref)
			end
		elseif r > allowed then
			r = if floor > fit.CHAT_PANEL_MIN and vw < was.vw
				then math.max(math.min(allowed, r - (was.vw - vw)), fit.RIGHT_PANE_MIN - tree)
				else allowed
		elseif floor > fit.CHAT_PANEL_MIN then
			local least = fit.RIGHT_PANE_MIN - tree
			if floor > was.floor then
				r = least
			elseif vw < was.vw then
				r = math.max(r - (was.vw - vw), least)
			end
		elseif vw > was.vw and r < pref then
			local was_allowed = fit.panel_room(was.vw, was.side, was.tree, was.floor)
			if r >= was_allowed - 0.5 then
				r = math.min(pref, allowed)
			end
		elseif (side < was.side or floor < was.floor) and r < pref then
			r = math.min(pref, allowed)
		end
		r = math.max(r, math.min(fit.RIGHT_PANE_MIN - tree, allowed))
		r = math.max(r, 0)
		if r ~= right_w:peek() then
			right_w:set(r)
		end
	end)
	local function resplit()
		local vw = fit.viewport:peek()
		if vw <= 0 then
			return
		end
		local r = math.max(fit.RIGHT_PANE_MIN - tree_part(), 0)
		local floor = fit.page_floor:peek()
		if floor <= fit.CHAT_PANEL_MIN then
			local side, keep = sidebar_settled(), reserve()
			local part = fit.content_split(math.max(less_gaps(vw, side) - side - keep, 0), floor)
			files_w:set(keep + part)
			r = math.min(part, fit.panel_room(vw, side, tree_part(), floor))
		end
		if r ~= right_w:peek() then
			right_w:set(r)
		end
	end
	-- It opens at its share, unless a width was chosen (its edge dragged:
	-- then opened again, another chat's panel shown, a relaunch, or the fit
	-- hiding it for room and bringing it back, it's at that width). Its
	-- toggle keeps that width, as the Linux fork's desktop app did: opening
	-- it forgot the width, so a relaunch (every panel closed) opened it at
	-- its share and that was kept as the chat's own (screens/chat_sizes).
	-- (The sidebar folding or coming back splits them again, above, as
	-- Zeron's does: Gaël's call over Wing's earlier rule, where the chat
	-- took all the sidebar gave and the panel held.)
	local was_on = shown:peek()
	ui.effect(function()
		local on = shown:get()
		local changed = on ~= was_on
		was_on = on
		local vw = fit.viewport:peek()
		if changed and on and not shell_view.expanded:peek() and vw > 0 then
			local side = sidebar_settled()
			if fit.page_floor:peek() > fit.CHAT_PANEL_MIN or not chosen:peek() then
				resplit()
			else
				local allowed = fit.panel_room(vw, side, tree_part(), fit.page_floor:peek())
				local r = math.max(math.min(math.max(right_pref(), fit.RIGHT_PANE_MIN - tree_part()), allowed), 0)
				if r ~= right_w:peek() then
					right_w:set(r)
				end
			end
		end
	end)
	local resets = shell_view.seam_reset:peek()
	ui.effect(function()
		local n = shell_view.seam_reset:get()
		if n == resets then
			return
		end
		resets = n
		if not shown:peek() or shell_view.expanded:peek() then
			return
		end
		if chosen:peek() then
			chosen:set(false)
		end
		resplit()
	end)
	-- The Explorer's tree, or Find in Files, beside a file: the panel is up
	-- to WIDE while it shows, the page keeping PAGE_KEEPS. A width of its own
	-- (`wide_w`, 0 until its edge is dragged then): the panel's width without
	-- them (`files_w`) is never touched by it, nor adds up from it.
	local WIDE, PAGE_KEEPS = 840, 480
	local wide_w = Prefs.persist("shell_files_wide_width", 0)
	local tree_shown = Prefs.persist("files_tree", true)
	local panels = require("@app/screens/panel/state")
	local function widened(): number?
		if not tree_shown:get() or fit.page_floor:get() > fit.CHAT_PANEL_MIN then
			return nil
		end
		local key = panels.key(route.session:get(), route.project:get(), route.page:get())
		local front = if key then panels.of(key) else nil
		local files = false
		for _, t in if front then front.tabs else {} do
			files = files or (t.id == front.active and t.kind == "files")
		end
		if not files then
			return nil
		end
		local side = sidebar_settled()
		local room = less_gaps(fit.viewport:get(), side) - side
		local own = wide_w:get()
		if own > 0 then
			return math.max(math.min(own, room - fit.CHAT_PANEL_MIN), FILES_MIN)
		end
		local wide = math.min(WIDE, room - PAGE_KEEPS)
		return if wide > tree_part() + right_w:get() then wide else nil
	end
	local held_rest: number? = nil
	local rest_w = ui.computed(function(): number
		if shown:get() then
			local r = widened() or tree_part() + right_w:get()
			held_rest = r
			return r
		end
		return held_rest or files_w:get()
	end)
	local function target(): number
		if expanded() then
			local room: number = row_ref.width or 0
			if away() and not shell_view.collapsed:get() then
				local sidebar: any = require("@app/screens/shell/sidebar")
				room -= math.clamp(sidebar.width:get(), fit.SIDEBAR_MIN, fit.SIDEBAR_MAX) + 6
			end
			if room > 0 then
				return room
			end
		end
		return if shown:get() then rest_w:get() else 0
	end
	local open_w = ui.state("shell_files_shown_width", target())
	local goal = ui.use_state(open_w:peek())
	local holding = ui.use_state(false)
	local left_at: number? = nil
	local showing_w = 0
	local content_el: any = nil
	local page_el: any = nil
	local page_hold = ui.use_state(nil :: number?)
	local held_from: { w: number, vw: number, panel: number }? = nil
	local base = open_w:peek()
	local off = ui.use_state(0)
	local easing: any = nil
	local steps = 0
	local function owner(peek: boolean): string
		local c: any = if peek then route.chat:peek() else route.chat:get()
		if c.name == "plugin" then
			return `page:{c.plugin or ""}/{c.page or ""}`
		end
		return if c.name == "session" then `chat:{c.session or ""}` else c.name or ""
	end
	local function now_of(): { [string]: any }
		local f = fit.current:peek()
		return {
			vw = fit.viewport:peek(),
			shown = shown:peek(),
			expanded = expanded(),
			sidebar = f.sidebar and not shell_view.collapsed:peek(),
			side = if f.sidebar and not shell_view.collapsed:peek() then f.sidebar_limit else 0,
			files = f.files,
			away = away(),
			owner = owner(true),
		}
	end
	local seen: { [string]: any } = now_of()
	ui.effect(function()
		local f = fit.current:get()
		local now: { [string]: any } = {
			vw = fit.viewport:get(),
			shown = shown:get(),
			expanded = expanded(),
			sidebar = f.sidebar and not shell_view.collapsed:get(),
			side = if f.sidebar and not shell_view.collapsed:get() then f.sidebar_limit else 0,
			files = f.files,
			away = away(),
			owner = owner(false),
		}
		local to = target()
		local opened = now.shown ~= seen.shown or now.expanded ~= seen.expanded
		local flipped = opened or now.sidebar ~= seen.sidebar or now.files ~= seen.files
		local resized = now.vw ~= seen.vw
		-- (Back from settings the panel is as it was left, not opened again: the composer slid out from over it.)
		local moved = now.owner ~= seen.owner or now.away ~= seen.away
		local was = seen
		seen = now
		if now.shown ~= was.shown and content_el then
			anime.animate(content_el, motion.content(now.shown, moved))
		end
		if now.expanded ~= was.expanded then
			if page_el then
				anime.animate(page_el, motion.content(not now.expanded, moved, not now.expanded and easing == nil))
			end
			local area = splits.area().w
			if moved and not now.expanded then
				page_hold:set(nil)
			elseif now.expanded then
				page_hold:set(area)
				held_from = { w = area, vw = now.vw, panel = base + off:peek() }
			elseif held_from and held_from.vw == now.vw and held_from.panel == to then
				page_hold:set(held_from.w)
			else
				local whole = area + base + off:peek()
				page_hold:set(math.max(whole - to, 0))
			end
		end
		if to == base and not moved then
			return
		end
		if moved then
			if easing then
				easing:cancel()
				easing = nil
			end
			holding:set(false)
			off:set(0)
			base = to
		elseif resizing then
			if easing then
				easing:cancel()
				easing = nil
			end
			holding:set(false)
			off:set(0)
			base = to
		elseif flipped or not (resized or (now.expanded and not opened)) then
			local showing = base + off:peek()
			base = to
			if easing then
				easing:cancel()
				easing = nil
			end
			if now.shown ~= was.shown then
				left_at = if now.shown then nil else showing_w
				holding:set(true)
			elseif opened then
				holding:set(false)
			end
			off:set(showing - to)
			local params = if now.sidebar ~= was.sidebar and not opened
				then motion.column(math.max(now.side, was.side), 0)
				else motion.panel(0)
			steps += 1
			local this = steps
			params.onComplete = function()
				if steps == this then
					easing = nil
					stepping:set(false)
					holding:set(false)
					if page_el and shown:peek() and shell_view.expanded:peek() then
						anime.animate(page_el, { opacity = 0, duration = 0 } :: any)
					end
					if not (shown:peek() and shell_view.expanded:peek()) and page_hold:peek() ~= nil then
						page_hold:set(nil)
					end
				end
			end
			easing = anime.animate(off, params)
		else
			base = to
		end
		if not easing and not now.expanded and page_hold:peek() ~= nil then
			page_hold:set(nil)
		end
		if goal:peek() ~= base then
			goal:set(base)
		end
		if stepping:peek() ~= (easing ~= nil) then
			stepping:set(easing ~= nil)
		end
		open_w:set(base + off:peek() + edge_drag.nudge:peek())
	end)
	ui.effect(function()
		local o = off:get()
		local w = base + o + edge_drag.nudge:get()
		if open_w:peek() ~= w then
			open_w:set(w)
		end
	end)
	local function inner_w(): number
		local w: number
		if not holding:get() and shown:get() then
			w = open_w:get()
		else
			local g = goal:get()
			w = if g > 0 then g else left_at or rest_w:get()
		end
		showing_w = w
		return w
	end
	local function most_w(): number
		return math.max(FILES_MIN, fit.viewport:peek() - sidebar_settled() - fit.page_floor:peek())
	end
	local function set_width(want: number)
		local tree = if fit.current:peek().files then TREE else 0
		local w = math.clamp(want, FILES_MIN, most_w())
		if widened() ~= nil then
			wide_w:set(w)
			return
		end
		files_w:set(reserve() + w - tree)
		if not chosen:peek() then
			chosen:set(true)
		end
	end
	local panel_seen = ui.computed(function(): boolean
		return open_w:get() >= 2
	end)
	local beside = ui.column {
		id = "shell-files",
		hook = "shell.files",
		w = open_w,
		shrink = 0,
		h_full = true,
		overflow = "hidden",
		relative = true,
		opacity = function(): number
			return if panel_seen:get() then 1 else 0
		end,
		ui.column {
			w_full = true,
			h_full = true,
			hidden = function(): boolean
				return not shown:get() and not panel_seen:get()
			end,
			if boundary.load("@app/screens/panel")
				then boundary.screen(boundary.named("shell.boundary.screen.panel"), "@app/screens/panel", function(panel): Node
					return panel.Panel {
						visible = function(): boolean
							return shown:get()
						end,
						project = route.project,
						session = route.session,
						page = route.page,
						no_project = true,
						content = {
							id = "shell-files-content",
							w = inner_w,
							-- (At its left, the side it's attached to, out of its flow:
							-- laid out at its width while its edge sweeps over it.)
							absolute = true,
							left = 0,
							top = 0,
							bottom = 0,
							on_mount = function(el: any)
								content_el = el
								anime.animate(el, motion.content(shown:peek(), true))
							end,
						},
					}
				end)
				else ui.column {
					w = inner_w,
					h_full = true,
					boundary.screen(boundary.named("shell.boundary.screen.files"), "@app/screens/files", function(files): Node
						return files.Pane { project = route.project, session = route.session }
					end),
				},
		},
		ui.div { absolute = true, right = 0, top = 0, bottom = 0, w = 1, pointer_events = "none", bg = "$border" },
	}
	panel_open = function(): boolean
		return shown:get()
	end
	panel_beside = function(): number
		return open_w:get()
	end
	local panel_edge = ui.div {
			absolute = true,
			-- (Its right edge, between it and the conversation.)
			left = function(): number
				return ui.raw(open_w:get() - seam.REACH, "the seam's reach either side of the hairline")
			end,
			top = 0,
			bottom = 0,
			w = function(): number
				return if expanded() then 0 else ui.raw(2 * seam.REACH, "the seam's reach either side")
			end,
			cursor = "col_resize",
			label = ui.t("shell.page.resize_files"),
			on_hover = function(inside: boolean)
				edge_over:set(inside)
			end,
			role = "slider",
			min = FILES_MIN,
			max = 8192,
			step = 16,
			value = function(): number
				return open_w:get()
			end,
			value_text = function(): string
				return `{math.floor(open_w:get())} points wide`
			end,
			on_change = function(v: number)
				set_width(v)
			end,
			focusable = true,
			hidden = function(): boolean
				return not shown:get() or expanded()
			end,
			focus = { outline = 0, bg = "$border.strong" },
			on_key = function(e): boolean
				if e.key ~= "ArrowLeft" and e.key ~= "ArrowRight" then
					return false
				end
				local by = (if e.shift then 64 else 16) * (if e.key == "ArrowRight" then 1 else -1)
				set_width(open_w:peek() + by)
				return true
			end,
			on_press = function(e)
				if stepping:peek() then
					return
				end
				if e.clicks == 2 then
					if wide_w:peek() > 0 and widened() ~= nil then
						wide_w:set(0)
						return
					end
					if chosen:peek() then
						chosen:set(false)
					end
					resplit()
					return
				end
				from_x, from_w, resizing = e.x, open_w:peek(), true
				drag_held:set({ w = inner_w() })
			end,
			on_pointer_move = function(e)
				if resizing then
					local want = from_w + (e.x - from_x)
					edge_drag.at(want, FILES_MIN, most_w())
					set_width(want)
				end
			end,
			on_release = function()
				resizing = false
				drag_held:set(nil)
				edge_drag.release()
			end,
			ui.div {
				absolute = true,
				-- (Flush columns leave no gap to light, as upstream's cards do:
				-- the hairline between them lights, as the chat list's.)
				left = ui.raw(seam.REACH - 1, "the hairline, in the seam's reach"),
				top = 0,
				bottom = 0,
				w = ui.raw(2, "the hairline, lit"),
				pointer_events = "none",
				bg = "$border.strong",
				opacity = seam.lit(function(): boolean
					return edge_over:get() or drag_held:get() ~= nil
				end, edge_drag),
			},
	}

	local over = ui.use_state(nil :: { id: string, side: string, chat: string? }?)
	ui.effect(function()
		if not splits.dragging:get() and over:peek() ~= nil then
			over:set(nil)
		end
	end)
	local watched: { [string]: boolean } = {}
	ui.effect(function()
		local want: { [string]: boolean } = {}
		if grouped() then
			for _, id in members:get() do
				want[id] = true
			end
		end
		for id in watched do
			if not want[id] then
				lanes.watch(`split-{id}`, nil)
			end
		end
		for id in want do
			if not watched[id] then
				lanes.watch(`split-{id}`, id)
			end
		end
		watched = want
	end)
	local BAND, LEAST = "25%", 48
	local ZONES: { [string]: { [string]: any } } = {
		top = { left = BAND, right = BAND, top = 0, h = BAND, min_h = LEAST },
		bottom = { left = BAND, right = BAND, top = "75%", mt = ui.raw(-(Dock.GAP + Dock.REST), "over a composer at rest"), min_h = LEAST },
		left = { left = 0, top = 0, w = BAND, min_w = LEAST },
		right = { right = 0, top = 0, w = BAND, min_w = LEAST },
	}
	local function zone(id: string, side: string): Node
		local props: { [any]: any } = table.clone(ZONES[side])
		props.absolute = true
		if side ~= "top" then
			local own = LaneTab.dock_height(`split-{id}`)
			props.bottom = function(): number
				local h = if splits.focused:get() == id then chat_shared.dock_h:get() else own:get()
				return ui.raw(Dock.GAP + h, "the pane's composer, which attaches")
			end
		end
		props.pointer_events = "auto"
		props.drop_when = function(payload: any): boolean
			local d = splits.dragged(payload)
			return d ~= nil and d ~= id and splits.can_take(d)
		end
		props.on_drag_over = function(payload: any)
			local o = over:peek()
			if not o or o.id ~= id or o.side ~= side then
				over:set({ id = id, side = side, chat = splits.dragged(payload) })
			end
		end
		props.on_drag_leave = function()
			local o = over:peek()
			if o and o.id == id and o.side == side then
				over:set(nil)
			end
		end
		props.on_drop = function(payload: any)
			local d = splits.dragged(payload)
			over:set(nil)
			splits.dragging:set(false)
			if d then
				splits.drop(d, id, side, payload.split_pane == nil)
			end
		end
		return ui.div(props)
	end
	local HALF: { [string]: { [string]: any } } = {
		left = { left = 0, top = 0, bottom = 0, right = "50%" },
		right = { left = "50%", top = 0, bottom = 0, right = 0 },
		top = { left = 0, right = 0, top = 0, bottom = "50%" },
		bottom = { left = 0, right = 0, top = "50%", bottom = 0 },
	}
	local divider_ids = ui.computed(function(): { string }
		local out: { string } = {}
		if expanded() or splits.dragging:get() or stacked:get() then
			return out
		end
		for _, d in splits.dividers:get() do
			table.insert(out, d.id)
		end
		return out
	end)
	local function pane_item(id: string): Node
		local lane_slot = `split-{id}`
		local function focused(): boolean
			return splits.focused:get() == id
		end
		local card_ref = ui.ref()
		local files_zone = chat_shared.drop_zone(`split-{id}`)
		local carrying = ui.use_state(nil :: string?)
		local function after_focus(f: () -> ())
			carrying:set(nil)
			splits.focus(id)
			ui.after(0, f)
		end
		local card = ui.column {
			ref = card_ref,
			absolute = true,
			left = 0,
			right = 0,
			top = 0,
			bottom = 0,
			min_w = function(): number
				local size = splits.opening_size(id)
				return if size then ui.raw(size.w, "the size it's opening to") else 0
			end,
			min_h = function(): number
				local size = splits.opening_size(id)
				return if size then ui.raw(size.h, "the size it's opening to") else 0
			end,
			overflow = "hidden",
			bg = "$zeron.sheet",
			-- (The room the window's composer has in its frame: focused or not, a side's stands in one place.)
			border = 1,
			border_color = "#00000000",
			rounded = 0,
			on_file_hover = function(inside: boolean)
				if focused() then
					files_zone.on_file_hover(inside)
				else
					carrying:set(if inside then "files" else nil)
				end
			end,
			on_file_drop = function(files: { any })
				if focused() then
					files_zone.on_file_drop(files)
				else
					after_focus(function()
						files_zone.on_file_drop(files)
					end)
				end
			end,
			drop_when = files_zone.drop_when,
			on_drag_over = function(payload: any, e: any)
				if focused() then
					files_zone.on_drag_over(payload, e)
				else
					carrying:set(if type(payload) == "table" and type(payload.session) == "string" then "session" else "files")
				end
			end,
			on_drag_leave = function(payload: any)
				if focused() then
					files_zone.on_drag_leave(payload)
				else
					carrying:set(nil)
				end
			end,
			on_drop = function(payload: any, e: any)
				if focused() then
					files_zone.on_drop(payload, e)
				else
					after_focus(function()
						files_zone.on_drop(payload, e)
					end)
				end
			end,
			on_press = function(e)
				if focused() then
					return
				end
				local on_composer = (e.local_y or 0) > (card_ref.height or 0) - COMPOSER_ROOM
				splits.focus(id)
				if on_composer then
					ui.after(0, function()
						chat_shared.focus:add(1)
					end)
				end
			end,
			on_focus = function()
				if not focused() then
					splits.focus(id)
					ui.after(0, function()
						chat_shared.focus:add(1)
					end)
				end
			end,
			SplitHead.Header {
				chat = id,
				focused = focused,
				preview = function(): Node
					return head_preview(id, card_ref)
				end,
			},
			ui.column((function()
				local lane: { [any]: any } = {
					id = `split-lane-{id}`,
					absolute = true,
					left = 0,
					right = 0,
					top = SplitHead.H,
					bottom = 0,
					LaneTab.Tab {
						tab = {
							id = lane_slot,
							kind = "side_chat",
							chat = id,
							title = "",
							data = { split = true, focused = focused },
						},
					},
				}
				lane.on_mount = function(el: any)
					if splits.just_added(id) then
						anime.animate(el, motion.content(true, false, true))
					end
				end
				return lane
			end)()),
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				border = 1,
				border_color = function(): string
					return if focused() then "$zeron.split.ring" else "#00000000"
				end,
			},
			DropOverlay {
				id = `split-drop-{id}`,
				shown = function(): boolean
					return carrying:get() == "files"
				end,
			},
			DropOverlay {
				id = `split-drop-mention-{id}`,
				shown = function(): boolean
					return carrying:get() == "session"
				end,
				label = ui.t("chat.composer.drop_to_mention") :: any,
			},
		}
		local item: { [any]: any } = {
			id = `split-pane-{id}`,
			class = "split-pane",
			provide = { session = id },
			pointer_events = "none",
			rounded = "$zeron.inset.radius",
			overflow = function(): string
				return if splits.opening_size(id) then "hidden" else "visible"
			end,
			ui.show(grouped, card),
		}
		splits.place(item, function(): any
			return box_of(id)
		end)
		return ui.column(item)
	end
	local function landing(id: string): Node
		local function held(): string
			local o = over:get()
			return if o and o.id == id then o.side else ""
		end
		local preview = ui.show(function(): boolean
			return held() ~= ""
		end, ui.div {
			id = "split-landing",
			absolute = true,
			left = function(): any
				return (HALF[held()] or HALF.left).left
			end,
			right = function(): any
				return (HALF[held()] or HALF.left).right
			end,
			top = function(): any
				return (HALF[held()] or HALF.left).top
			end,
			bottom = function(): any
				return (HALF[held()] or HALF.left).bottom
			end,
			pointer_events = "none",
			bg = "$zeron.inset.drop",
			border = 2,
			border_color = "$zeron.inset.drop_edge",
			rounded = "$zeron.inset.radius",
			items = "center",
			justify = "center",
			ui.row {
				h = 28,
				max_w = "90%",
				px = "$space.3",
				items = "center",
				rounded = "$radius.md",
				bg = "$surface.overlay",
				border = 1,
				border_color = "$border.strong",
				shadow = "$shadow.md",
				ui.text {
					function(): string
						local o = over:get()
						return if o then locale.s(`shell.split.drop.{o.side}`, { title = if o.chat then splits.title(o.chat) else "" }) else ""
					end,
					literal = true,
					min_w = 0,
					truncate = true,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
				},
			},
		})
		local item: { [any]: any } = {
			pointer_events = "none",
			preview,
			zone(id, "top"),
			zone(id, "bottom"),
			zone(id, "left"),
			zone(id, "right"),
		}
		splits.place(item, function(): any
			return box_of(id)
		end)
		return ui.column(item)
	end
	local PANE_LEAST_WIDE, PANE_LEAST_TALL = 320, 160
	local DIVIDER_REACH = seam.REACH - splits.GAP / 2
	local function divider(id: string): Node
		local function find(list: { any }): any
			for _, d in list do
				if d.id == id then
					return d
				end
			end
			return nil
		end
		local function now(): any
			return find(splits.dividers:get()) or { left = splits.WHOLE.left, right = splits.WHOLE.right, top = splits.WHOLE.top, bottom = splits.WHOLE.bottom }
		end
		local first = find(splits.dividers:peek())
		local row = first == nil or first.axis == "row"
		local lit = ui.use_state(false)
		local held = ui.use_state(false)
		local drag = seam.drag()
		local start: any = nil
		local last: any = nil
		local function apply(s: any)
			splits.resize(s.path, s.part, s.shares, s.moved, s.least, drag.nudge:peek() / s.length)
		end
		local was_nudge = 0
		ui.effect(function()
			local n = drag.nudge:get()
			if n == 0 and was_nudge == 0 then
				return
			end
			was_nudge = n
			if last then
				apply(last)
			end
		end)
		local item: { [any]: any } = {
			id = `split-divider-{id}`,
			pointer_events = "auto",
			cursor = if row then "col_resize" else "row_resize",
			on_hover = function(inside: boolean)
				lit:set(inside)
			end,
			on_press = function(e: any)
				local d = find(splits.dividers:peek())
				if not d then
					return
				end
				last = nil
				if e.clicks == 2 then
					splits.even(d.path)
					return
				end
				local area = splits.area()
				local span = if row then area.w else area.h
				start = { at = if row then e.x else e.y, shares = splits.shares_at(d.path), path = d.path, part = d.at, length = d.length.p * span + d.length.q }
				held:set(true)
			end,
			on_pointer_move = function(e: any)
				local s = start
				if s and s.length > 0 then
					local moved = ((if row then e.x else e.y) - s.at) / s.length
					local least = math.min(0.45, (if row then PANE_LEAST_WIDE else PANE_LEAST_TALL) / s.length)
					local lo, hi = splits.bounds(s.shares, s.part, least)
					drag.at((s.shares[s.part] + moved) * s.length, lo * s.length, hi * s.length)
					last = { path = s.path, part = s.part, shares = s.shares, moved = moved, least = least, length = s.length }
					apply(last)
				end
			end,
			on_release = function()
				start = nil
				held:set(false)
				drag.release()
			end,
			ui.div {
				absolute = true,
				left = if row then DIVIDER_REACH else 0,
				right = if row then DIVIDER_REACH else 0,
				top = if row then 0 else DIVIDER_REACH,
				bottom = if row then 0 else DIVIDER_REACH,
				rounded = "$radius.full",
				pointer_events = "none",
				bg = "$border.strong",
				opacity = seam.lit(function(): boolean
					return lit:get() or held:get()
				end, drag),
			},
		}
		local WHY = "a divider's place: a share of the page, plus points"
		local along = if row then DIVIDER_REACH else 0
		local across = if row then 0 else DIVIDER_REACH
		item.absolute = true
		item.snap = true
		item.left = function(): string
			return `{now().left.p * 100}%`
		end
		item.ml = function(): number
			return ui.raw(now().left.q - along, WHY)
		end
		item.right = function(): string
			return `{(1 - now().right.p) * 100}%`
		end
		item.mr = function(): number
			return ui.raw(-now().right.q - along, WHY)
		end
		item.top = function(): string
			return `{now().top.p * 100}%`
		end
		item.mt = function(): number
			return ui.raw(now().top.q - across, WHY)
		end
		item.bottom = function(): string
			return `{(1 - now().bottom.p) * 100}%`
		end
		item.mb = function(): number
			return ui.raw(-now().bottom.q - across, WHY)
		end
		return ui.div(item)
	end
	local landing_ids = ui.computed(function(): { string }
		return if splits.dragging:get() and not expanded() then members:get() else {}
	end)
	local split_area = ui.row {
		grow = 1,
		min_w = 0,
		min_h = 0,
		h_full = true,
		relative = true,
		hidden = function(): boolean
			return away()
		end,
		on_mount = function(el: any)
			splits.set_area(el)
		end,
		pointer_events = function(): any
			return if grouped() then "none" else "auto"
		end,
		overflow = function(): string
			return if page_hold:get() then "hidden" else "visible"
		end,
		rounded = "$zeron.inset.radius",
		ui.div {
			id = "shell-page-room",
			absolute = true,
			-- (Held against its right as the panel sweeps over it from the left.)
			right = 0,
			top = 0,
			bottom = 0,
			w = function(): any
				local held = page_hold:get()
				return if held then ui.raw(held, "the page's width held as the panel expands over it") else "100%"
			end,
			pointer_events = function(): any
				return if grouped() then "none" else "auto"
			end,
			on_mount = function(el: any)
				page_el = el
				anime.animate(el, { opacity = if expanded() then 0 else 1, duration = 0 } :: any)
			end,
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				ui.each(members, function(id: string): Node
					return pane_item(id)
				end, {
					key = function(id: string): string
						return id
					end,
					w_full = true,
					h_full = true,
					relative = true,
				}),
			},
			page_card,
			ui.column(pane),
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				ui.each(divider_ids, divider, {
					key = function(id: string): string
						return id
					end,
					w_full = true,
					h_full = true,
					relative = true,
				}),
			},
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				ui.each(landing_ids, landing, {
					key = function(id: string): string
						return id
					end,
					w_full = true,
					h_full = true,
					relative = true,
				}),
			},
		},
	}

	-- The sheet: the panel, then the page (its header, the conversation, the
	-- shell dock under it), beside the chat list. Settings take the sheet over.
	return ui.div {
		grow = 1,
		min_w = 0,
		h_full = true,
		relative = true,
		pt = function(): number
			return ui.raw(math.max(require("./fork_layout").bar(), WINDOW_EDGE), "the window's edge, or its controls' bar")
		end,
		pb = ui.raw(WINDOW_EDGE, "the window's edge"),
		pr = function(): number
			local list = if away() then 0 else math.min(shell_view.sidebar_shown:get(), WINDOW_EDGE)
			return ui.raw(WINDOW_EDGE - list, "the window's edge, closed as the chat list comes in")
		end,
		ui.row {
			id = "shell-sheet",
			ref = row_ref,
			w_full = true,
			h_full = true,
			relative = true,
			overflow = "hidden",
			rounded = "$radius.xl",
			bg = "$zeron.sheet",
			beside,
			ui.column {
				id = "fork-conversation-column",
				ref = conversation_box,
				grow = 1,
				min_w = 0,
				min_h = 0,
				h_full = true,
				-- (Settings take the page's place: the chat out of their way.)
				hidden = away,
				-- (A plugin's page only: a chat's tab says its title, and the line
				-- under its composer where it works, as before 2.0.)
				ui.show(function(): boolean
					return on_plugin() and not own_header()
				end, require("./page_header").Header),
				split_area,
				require("./fork_layout").Dock({ room = conversation_box }),
			},
			panel_edge,
			if props.settings
				then ui.column {
					grow = 1,
					min_w = 0,
					h_full = true,
					overflow = "hidden",
					hidden = function(): boolean
						return not away()
					end,
					props.settings(),
				}
				else nil,
			-- (Its edge over what's in it: a border would take 2 from the
			-- columns the fit counts.)
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				rounded = "$radius.xl",
				border = 1,
				border_color = "$border",
			},
		},
	}
end
