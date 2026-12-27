-- The chats open, as tabs in the title bar (`splits` keeps them): pinned ones, those kept, and last the preview, which the next chat opened
-- replaces; a split is one tab. A new chat stands in the preview's place. After the chats, a tab for each plugin's page opened (never
-- pinned, split, dragged or in the closed tabs: its plugin's button opens it again). How a tab looks and moves: ds/tab_strip.

local ds = require("@ds")
local SessionRow = require("@ds/session_row")
local TabStrip = require("@ds/tab_strip")
local locale = require("@ds/locale")
local model = require("@ds/tab_model")
local motion = require("@ds/motion")
local status = require("@ds/status")
local boundary = require("@app/screens/shell/boundary")
local fit = require("@app/screens/shell/fit")
local keys = require("@app/screens/shell/keys")
local levels = require("@app/screens/shell/levels")
local look = require("@app/screens/shell/project_look")
local route = require("@app/screens/shell/route")
local sessions = require("@account/sessions")
local splits = require("@app/screens/shell/split")
local view = require("@app/screens/shell/view")
local checkouts = require("@app/screens/worktrees/data")

local M = {}

-- A new chat's tab: no chat of its own yet.
local NEW = "new"

local function chat_of(id: string): any
	for _, c in sessions.now:get().chats do
		if c.id == id then
			return c
		end
	end
	return nil
end
local function project_of(c: any): any
	if not c or not c.project then
		return nil
	end
	for _, p in sessions.projects:get() do
		if p.id == c.project then
			return p
		end
	end
	return nil
end

local recent = ui.persist("shell_session_tabs_recent", {} :: { string })
ui.effect(function()
	local s = route.session:get()
	if s and recent:peek()[1] ~= s.id then
		recent:set(model.touch(recent:peek(), s.id))
	end
end)

splits.sweeps.recent = function(gone: (id: string) -> boolean)
	local left: { string } = {}
	for _, id in recent:peek() do
		if not gone(id) then
			table.insert(left, id)
		end
	end
	if #left ~= #recent:peek() then
		recent:set(left)
	end
end
splits.sweeps.panels = view.sweep

-- The plugins' pages open, by tab: their plugin's while it lists them (off, its tab waits for it).
local PAGE = "page:"
local pages = ui.persist("shell_page_tabs", {} :: { string })
local listed = ui.shared("plugins.pages", {} :: { any })
-- (What a page's tab says while something is open in it, by `plugin/page`, if its plugin says so; else the page's title.)
local page_titles = ui.shared("plugins.page_titles", {} :: { [string]: string })
local function page_of(key: string): any
	if string.sub(key, 1, #PAGE) ~= PAGE then
		return nil
	end
	for _, p in listed:get() or {} do
		if `{PAGE}{p.plugin}/{p.id}` == key then
			return p
		end
	end
	return nil
end
local function current_page(): string?
	local p = route.page:get()
	return if p then `{PAGE}{p.plugin}/{p.id}` else nil
end
ui.effect(function()
	local key = current_page()
	if key and not table.find(pages:peek(), key) then
		local out = table.clone(pages:peek())
		table.insert(out, key)
		pages:set(out)
	end
end)

-- How many strips are drawn. A layout with none (the Linux Workbench's) has the chat list alone: the keys go by that, never by tabs
-- nobody sees.
local strips = ui.state("shell_session_tabs_strips", 0)
local function in_list(): { string }
	local sidebar: any = boundary.load("@app/screens/shell/sidebar")
	return if sidebar then sidebar.order:get() else {}
end

local function on_new(): boolean
	return route.chat:get().name == "home"
end
local shown = ui.computed(function(): { string }
	local out: { string } = {}
	for _, key in splits.tabs:get() do
		for _, id in splits.panes(key) do
			if chat_of(id) then
				table.insert(out, key)
				break
			end
		end
	end
	for _, key in pages:get() do
		if page_of(key) then
			table.insert(out, key)
		end
	end
	if on_new() then
		table.insert(out, NEW)
	end
	return out
end)
M.shown = shown

local function active(): string?
	if on_new() then
		return NEW
	end
	return current_page() or (if route.session:get() then splits.current_key() else nil)
end

-- A tab's chats, the one used last first: the one it opens on, and is named after.
local function sides(key: string): { string }
	local peers = splits.panes(key)
	local out: { string } = {}
	for _, r in recent:get() do
		if table.find(peers, r) and chat_of(r) then
			table.insert(out, r)
		end
	end
	for _, peer in peers do
		if not table.find(out, peer) and chat_of(peer) then
			table.insert(out, peer)
		end
	end
	return out
end
local function face(key: string): string
	return sides(key)[1] or splits.panes(key)[1] or key
end

local function kind_of(id: string): string?
	local c = chat_of(id)
	return if c and c.status and SessionRow.URGENCY[c.status] then c.status else nil
end
local function rank(id: string): number
	local kind = kind_of(id)
	return if kind then SessionRow.URGENCY[kind] else 100
end
local function tab_status(key: string): string?
	local first = model.by_urgency(sides(key), rank)[1]
	return if first then kind_of(first) else nil
end

local function go(key: string)
	local page = page_of(key)
	if key == NEW then
		route.new_chat()
	elseif page then
		route.plugin_page(page.plugin, page.id)
	else
		route.open_session(face(key))
	end
end

-- Where a page's tab closed goes: the chat used last, as its Back would.
local function last_chat(list: { string }, gone: { string }): string?
	for _, id in recent:peek() do
		for _, key in list do
			if not table.find(gone, key) and table.find(splits.panes(key), id) then
				return key
			end
		end
	end
	return nil
end

local function close_many(gone: { string })
	local list = shown:peek()
	local now = active()
	local to = now
	if now and table.find(gone, now) then
		to = (if page_of(now) then last_chat(list, gone) else nil) or (if strips:peek() > 0 then model.neighbour(list, now, gone) else nil)
	end
	if table.find(gone, NEW) and not to then
		return
	end
	local left: { string } = {}
	for _, key in pages:peek() do
		if not table.find(gone, key) then
			table.insert(left, key)
		end
	end
	if #left ~= #pages:peek() then
		pages:set(left)
	end
	splits.close_tabs(gone, face)
	if to ~= now or to == nil then
		if to then
			go(to)
		elseif now then
			route.new_chat()
		end
	end
end
local function close(key: string)
	close_many({ key })
end

local function others(id: string, side: string?): { string }
	local list = shown:peek()
	local me = table.find(list, id) or 0
	local out: { string } = {}
	for i, other in list do
		if other ~= id and other ~= NEW and not splits.pinned(other) and (side == nil or (side == "left" and i < me) or (side == "right" and i > me)) then
			table.insert(out, other)
		end
	end
	return out
end

function M.go_at(n: number): boolean
	if strips:peek() == 0 then
		local id = in_list()[n]
		if id then
			route.open_session(id)
		end
		return id ~= nil
	end
	local key = model.at(shown:peek(), n)
	if key then
		go(key)
	end
	return key ~= nil
end

function M.step_in_list(by: number)
	local id = model.step(in_list(), route.current:peek().session, by)
	if id then
		route.open_session(id)
	end
end

-- The number whose key (⌘1…9) goes to a chat: said on its row while ⌘ is held.
function M.jump_of(chat: string): number?
	if strips:get() == 0 then
		local at = table.find(in_list(), chat)
		return if at and at <= 9 then at else nil
	end
	local list = shown:get()
	for i, key in list do
		if table.find(splits.panes(key), chat) then
			return if i < 9 then i elseif i == #list then 9 else nil
		end
	end
	return nil
end

-- Picks a chat to put at the right of the one showing.
function M.split_right()
	if splits.focused:peek() then
		splits.picking:set(true)
		view.palette:set(true)
	end
end

local function toggle_pin(key: string)
	local sidebar: any = boundary.load("@app/screens/shell/sidebar")
	if not sidebar or not sidebar.pin then
		return
	end
	local now = splits.pinned(key)
	for _, id in splits.panes(key) do
		if (table.find(sessions.now:peek().places.pinned, id) ~= nil) == now then
			sidebar.pin(id)
		end
	end
end

local function shortcut(id: string): string?
	local combo = keys.combo(id)
	return if combo ~= "" then combo else nil
end

local function menu(id: string): { any }
	if id == NEW then
		return {
			{ label = locale.s("panel.tab.reopen"), icon = "restart", shortcut = shortcut("shell.reopen_tab"), disabled = #splits.closed:peek() == 0, on_select = splits.reopen },
		}
	end
	local function entry(label: string, on_select: () -> (), more: { [string]: any }?): any
		local e: { [string]: any } = more or {}
		e.label = locale.s(label)
		e.on_select = on_select
		return e
	end
	local page = page_of(id) ~= nil
	local pinned = splits.pinned(id)
	local out: { any } = {}
	if splits.preview(id) then
		table.insert(out, entry("shell.tabs.keep", function()
			splits.keep(id)
		end, { icon = "check-circle" }))
	end
	if not page then
		table.insert(out, entry(if pinned then "shell.tabs.unpin" else "shell.tabs.pin", function()
			toggle_pin(id)
		end, { icon = "pin", shortcut = shortcut("shell.pin") }))
		table.insert(out, entry("shell.tabs.split_right", function()
			go(id)
			M.split_right()
		end, { icon = "split-columns", shortcut = shortcut("shell.split_right") }))
		table.insert(out, { separator = true })
	end
	table.insert(out, entry("panel.tab.close", function()
		close(id)
	end, { icon = "close-thin", shortcut = shortcut("shell.close") }))
	table.insert(out, entry("panel.tab.close_others", function()
		close_many(others(id))
	end))
	table.insert(out, entry("panel.tab.close_left", function()
		close_many(others(id, "left"))
	end))
	table.insert(out, entry("panel.tab.close_right", function()
		close_many(others(id, "right"))
	end))
	table.insert(out, { separator = true })
	table.insert(out, entry("panel.tab.reopen", splits.reopen, { icon = "restart", shortcut = shortcut("shell.reopen_tab"), disabled = #splits.closed:peek() == 0 }))
	if page then
		return out
	end
	table.insert(out, entry("shell.tabs.show_in_list", function()
		go(id)
		if view.collapsed:peek() or not fit.current:peek().sidebar then
			fit.toggle_sidebar()
		end
	end))
	return out
end

-- A chat's mark: its status, else its project.
local function mark(chat: () -> string?): Node
	return ui.presence(function(): string
		local id = chat()
		if not id then
			return ""
		end
		local kind = kind_of(id)
		if kind then
			return `:{kind}`
		end
		local p = project_of(chat_of(id))
		return if p then p.id else "loose"
	end, function(which: string): Node
		if which == "" then
			return ui.div {}
		elseif string.sub(which, 1, 1) == ":" then
			return SessionRow.state(string.sub(which, 2) :: any)
		elseif which == "loose" then
			return ds.Icon { name = "side-chat", size = 16 }
		end
		local function now(): any
			for _, p in sessions.projects:get() do
				if p.id == which then
					return p
				end
			end
			return nil
		end
		local function of(field: string): () -> string?
			return function(): string?
				local p = now()
				return if p then (look.of(p) :: any)[field] else nil
			end
		end
		return ds.Tile {
			size = 16,
			label = function(): string?
				local p = now()
				return if p then p.name else nil
			end,
			hue = of("hue"),
			src = of("src"),
			emoji = of("emoji"),
			project = which,
		}
	end, { shrink = 0 })
end

local function lead(key: string): Node
	if key == NEW then
		return ds.Icon { name = "plus", size = 16 }
	end
	local page = page_of(key)
	if page then
		return ds.Icon { name = page.icon or "widget", size = 16 }
	end
	local function side(n: number): () -> string?
		return function(): string?
			return model.by_urgency(sides(key), rank)[n]
		end
	end
	return ui.row {
		class = "tab-marks",
		shrink = 0,
		items = "center",
		mark(side(1)),
		ui.show(function(): boolean
			return #sides(key) >= 2
		end, ui.div { ml = ui.raw(-4, "over the first mark's edge"), rounded = "$radius.sm", bg = "$zeron.window", outline = 1, outline_color = "$zeron.window", mark(side(2)) }),
	}
end

local function title(key: string): string
	if key == NEW then
		return locale.s("shell.tabs.new_chat")
	end
	local page = page_of(key)
	if page then
		return page_titles:get()[`{page.plugin}/{page.id}`] or page.title
	end
	local c = chat_of(face(key))
	return if c then c.title else ""
end
local function where(id: string): string
	local c = chat_of(id)
	local p = project_of(c)
	return if p then p.name else ""
end

local function card(key: string): Node
	if key == NEW or page_of(key) then
		return ui.text {
			function(): string
				return title(key)
			end,
			literal = true,
			p = "$space.2",
			text_size = "$font.size.sm",
		}
	end
	local list = ui.computed(function(): { string }
		return sides(key)
	end)
	return ui.column {
		w_full = true,
		ui.column {
			w_full = true,
			p = "$space.1",
			ui.each(list, function(id: string): Node
				return ui.row {
					w_full = true,
					h = "$zeron.size.row",
					px = "$space.2",
					gap = "$space.2",
					items = "center",
					ui.row {
						w = 16,
						shrink = 0,
						justify = "center",
						mark(function(): string?
							return id
						end),
					},
					ui.text {
						function(): string
							local c = chat_of(id)
							return if c then c.title else ""
						end,
						literal = true,
						grow = 1,
						min_w = 0,
						truncate = true,
						text_size = "$font.size.md",
					},
					ui.text {
						function(): string
							local kind = kind_of(id)
							if kind then
								return status.KINDS[kind :: any].long
							end
							local c = chat_of(id)
							return if c then status.ago(status.since(c.updated)) else ""
						end,
						literal = true,
						shrink = 0,
						text_size = "$font.size.sm",
						color = function(): string
							local kind = kind_of(id)
							return if kind then `$zeron.status.{kind}` else "$text.tertiary"
						end,
					},
				}
			end, {
				key = function(id: string): string
					return id
				end,
				w_full = true,
			}),
		},
		ui.div { w_full = true, h = 1, bg = "$border" },
		ui.text {
			function(): string
				local first = chat_of(face(key))
				local parts: { string } = {}
				local p = where(face(key))
				if p ~= "" then
					table.insert(parts, p)
				end
				for _, d in sessions.devices:get() do
					if first and d.id == first.device then
						table.insert(parts, d.name)
					end
				end
				local at = checkouts.where_line(first)
				if at then
					table.insert(parts, at)
				end
				local n = #list:get()
				if n > 1 then
					table.insert(parts, locale.s("shell.tabs.split", { n = n }))
				end
				return table.concat(parts, " · ")
			end,
			literal = true,
			px = "$space.3",
			py = "$space.2",
			w_full = true,
			wrap = true,
			lines = 2,
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		},
	}
end

-- A chat carried from elsewhere: the list, a split's side, a side chat's tab.
local function carried(payload: any): string?
	if type(payload) ~= "table" or payload.session_tab then
		return nil
	end
	return splits.dragged(payload)
end

levels.add("page", {
	shown = function(): boolean
		return true
	end,
	focus = function()
		local name = route.current:peek().name
		if name == "session" or name == "home" then
			local shared: any = boundary.load("@app/screens/chat/shared")
			if shared and shared.focus then
				shared.focus:add(1)
			end
		end
	end,
	close = function()
		local name = route.current:peek().name
		if name == "settings" then
			route.leave_settings()
			return
		end
		local focused = splits.focused:peek()
		if focused and splits.shown:peek() ~= nil then
			splits.close(focused)
			return
		end
		local key = active()
		if key then
			close(key)
		end
	end,
	step = function(by: number)
		if strips:peek() == 0 then
			M.step_in_list(by)
			return
		end
		local to = model.step(shown:peek(), active(), by)
		if to then
			go(to)
		end
	end,
	new = function()
		local panel: any = boundary.load("@app/screens/panel")
		if panel and panel.new_tab then
			panel.new_tab()
		end
	end,
	reopen = function()
		splits.reopen()
	end,
})

export type Props = { window_x: (() -> number)?, start: (() -> number)?, right: (() -> number)? }
function M.Strip(props: Props?): Node
	strips:add(1)
	ui.on_cleanup(function()
		strips:add(-1)
	end)
	local bar = TabStrip.Bar {
		key = "session_tab",
		name = "session-tabs",
		label = locale.t("shell.tabs.label") :: any,
		items = function(): { string }
			return shown:get()
		end,
		active = active,
		title = title,
		lead = lead,
		marks = function(key: string): number
			return math.clamp(#sides(key), 1, 2)
		end,
		count = function(key: string): string?
			local n = #sides(key)
			return if n > 1 then `+{n - 1}` else nil
		end,
		status = tab_status,
		detail = function(key: string): string
			local kind = tab_status(key)
			local page = page_of(key)
			return if kind then status.KINDS[kind :: any].label elseif page then page.plugin_name or "" else where(face(key))
		end,
		pinned = function(key: string): boolean
			return splits.pinned(key)
		end,
		preview = function(key: string): boolean
			return splits.preview(key)
		end,
		card = card,
		menu = menu,
		aux = route.aux_click,
		go = function(key: string, take_keys: boolean?)
			if take_keys == false then
				route.keep_keys()
			end
			go(key)
		end,
		close = close,
		closable = function(key: string): boolean
			return key ~= NEW or #shown:get() > 1
		end,
		keep = function(key: string)
			splits.keep(key)
		end,
		move = function(key: string, after: string?, before: string?)
			splits.move_tab(key, after, before)
		end,
		payload = function(key: string): any
			return if key == NEW or page_of(key) then nil else { session = face(key) }
		end,
		on_away = function(away: boolean)
			splits.dragging:set(away)
		end,
		join = {
			takes = function(payload: any): boolean
				return carried(payload) ~= nil
			end,
			can = function(payload: any, key: string): boolean
				local chat = carried(payload)
				return chat ~= nil and splits.can_join(chat, key)
			end,
			drop = function(payload: any, key: string)
				local chat = carried(payload)
				if chat then
					splits.join_tab(chat, key)
				end
			end,
			spring = function(payload: any, key: string): boolean
				if payload.split_pane or active() == key or page_of(key) then
					return false
				end
				go(key)
				return true
			end,
		},
		adopt = {
			takes = function(payload: any): boolean
				return carried(payload) ~= nil
			end,
			drop = function(payload: any)
				local chat = carried(payload)
				if chat then
					splits.own_tab(chat)
				end
			end,
		},
		closed = function(): { TabStrip.Closed }
			local out = {}
			local stack = splits.closed:get()
			for i = #stack, 1, -1 do
				local id = stack[i].focus
				local c = chat_of(id)
				table.insert(out, { title = if c then c.title else locale.s("shell.tabs.new_chat"), detail = where(id) })
			end
			return out
		end,
		reopen = function(n: number)
			splits.reopen(n)
		end,
	}
	local p = props or {} :: any
	if not p.window_x then
		return bar
	end
	-- (Laid over the page's top, from the window's left.)
	return ui.row {
		absolute = true,
		left = function(): number
			return -p.window_x()
		end,
		right = 0,
		top = function(): number
			return ui.raw(ds.TitleBar.middle() - (ui.theme.get("zeron.size.bar") :: number) / 2, "on the top bar's line")
		end,
		h = "$zeron.size.bar",
		pl = if p.start then motion.tween(ui.computed(p.start), motion.sidebar) else nil,
		pr = p.right,
		pointer_events = "none",
		ui.row { grow = 1, min_w = 0, h_full = true, pointer_events = "auto", bar },
	}
end

return M
