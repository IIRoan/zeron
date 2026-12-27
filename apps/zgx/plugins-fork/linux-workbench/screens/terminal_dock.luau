-- The dock under the page: the checkout's shells and actions, as tabs (ds/tab_strip, as the panel's), and the terminal in front.
local ds = require("@ds")
local locale = require("@ds/locale")
local TabStrip = require("@ds/tab_strip")
local model = require("@ds/tab_model")
local levels = require("@app/screens/shell/levels")
local route = require("@app/screens/shell/route")
local state = require("@app/screens/panel/state")
local Terminal = require("@app/screens/panel/terminal")
local TabDialogs = require("@app/screens/panel/tab_dialogs")
local TabMenu = require("@app/screens/panel/tab_menu")
local TermTab = require("@app/screens/panel/terminal_tab")
local SessionRow = require("@ds/session_row")
local worktrees = require("@app/screens/worktrees/data")
local fork_layout = require("./fork_layout")
local fm = require("../ui/fork_motion")

-- (A dock narrower than this has its tabs and buttons alone.)
local NAMED_FROM = 400

return ui.component(function(_: any): Node
	local dialogs = TabDialogs.new()
	local root = ui.ref()
	local function key(): string
		return fork_layout.dock_key() or "dock:"
	end
	local function tabs(): { any }
		return state.of(key()).tabs
	end
	local function ids(): { string }
		local out = {}
		for _, t in tabs() do
			table.insert(out, t.id)
		end
		return out
	end
	local function find(id: string): any
		for _, t in tabs() do
			if t.id == id then
				return t
			end
		end
		return nil
	end
	local function active(): string?
		return state.of(key()).active
	end
	local function hide()
		fork_layout.set_dock(false)
	end
	local function add()
		fork_layout.open_shell()
		levels.take("dock")
	end
	-- Asks before it ends something running; `last` once it's gone.
	local function close(id: string)
		local k, tab = key(), find(id)
		if not tab then
			return
		end
		local function go()
			local now = state.find(k, id)
			if now then
				Terminal.close(now)
				state.close(k, id)
			end
			if #state.of(k).tabs == 0 and k == key() then
				hide()
			end
		end
		local function still(): boolean
			return state.find(k, id) ~= nil
		end
		Terminal.closing(tab, function(busy: boolean)
			if busy then
				dialogs.ask { tab = id, title = TermTab.title(tab), why = "running", yes = go, still = still }
			else
				go()
			end
		end)
	end
	local function reopen(n: number?)
		if state.reopen(key(), n) then
			levels.take("dock")
		end
	end
	local function show(id: string, keys: boolean?)
		state.activate(key(), id, keys)
		levels.set("dock")
	end

	ui.on_cleanup(levels.add("dock", {
		shown = function(): boolean
			return fork_layout.terminal:get()
		end,
		holds = function(): boolean
			local id = active()
			return id ~= nil and TermTab.focused(id)
		end,
		focus = function()
			local id = active()
			local tab = if id then find(id) else nil
			if id and tab and tab.kind ~= "plugin" then
				state.want_keys(key(), id)
				return
			end
			local el = root:peek()
			if el then
				el:focus()
			end
		end,
		close = function()
			local id = active()
			if id then
				close(id)
			else
				hide()
			end
		end,
		step = function(by: number)
			local to = model.step(ids(), active(), by)
			if to then
				show(to)
			end
		end,
		new = add,
		reopen = function()
			reopen()
		end,
	}))

	-- A service's log: how the service goes, a failure until it's been looked at.
	local seen = ui.use_state({} :: { [string]: boolean })
	local function dot(tab: any): string?
		local chat = state.key(route.session:get(), nil)
		local badge = if chat and tab.kind == "plugin" then state.badges:get()[`{chat}\0{tab.plugin}\0{(tab.data or {}).badge_kind or tab.plugin_kind}`] else nil
		return if badge then badge.dot else nil
	end
	ui.effect(function()
		local front = if fork_layout.terminal:get() then active() else nil
		for _, t in tabs() do
			local failed = t.kind == "plugin" and dot(t) == "failed"
			local was = seen:peek()[t.id] == true
			if failed and t.id == front and not was then
				seen:set_key(t.id, true)
			elseif not failed and was then
				seen:set_key(t.id, nil)
			end
		end
	end)
	local function log_lead(tab: any): Node
		return ui.presence(function(): string
			local now = dot(tab)
			return if now == "failed" and seen:get()[tab.id] then "" else now or ""
		end, function(kind: string): Node
			if kind == "failed" then
				return SessionRow.state("failed")
			elseif kind == "running" then
				return TabStrip.Dot("running")
			end
			return ds.Icon { name = tab.icon or "document", size = 16 }
		end)
	end

	local strip = TabStrip.Bar {
		key = "dock_tab",
		name = "dock-strip",
		label = ui.t("panel.dock.label") :: any,
		scope = key,
		items = ids,
		active = active,
		title = function(id: string): string
			local tab = find(id)
			return if tab then TermTab.title(tab) else ""
		end,
		lead = function(id: string): Node
			local tab = find(id)
			return if tab and tab.kind == "plugin" then log_lead(tab) elseif tab then TermTab.lead(tab) else ui.div {}
		end,
		status = function(id: string): string?
			local kind = TermTab.kind(id)
			return if kind == "running" then nil else kind
		end,
		go = show,
		close = close,
		move = function(id: string, after: string?, before: string?)
			state.place(key(), id, after, before)
		end,
		menu = function(id: string): { any }
			local k, tab = key(), find(id)
			if not tab then
				return {}
			end
			local shell: { any } = {
				{ label = locale.s("panel.tab.rename"), icon = "pen", on_select = function()
					dialogs.rename(TermTab.title(tab), function(title: string)
						state.rename(k, id, title)
					end)
				end },
				{ label = locale.s("panel.tab.to_panel"), icon = "split-columns", on_select = function()
					fork_layout.give_back(id)
				end },
				{ label = locale.s("panel.tab.restart"), icon = "refresh", on_select = function()
					local function again()
						local now = state.find(k, id)
						if now then
							Terminal.close(now)
							state.again(k, id)
							levels.take("dock")
						end
					end
					Terminal.closing(tab, function(busy: boolean)
						if busy then
							dialogs.ask { tab = id, title = TermTab.title(tab), why = "running", yes = again, still = function(): boolean
								return state.find(k, id) ~= nil
							end }
						else
							again()
						end
					end)
				end },
				{ separator = true },
			}
			-- (A log has no shell to start again, nor a place in the panel: Services has its output there.)
			local out = if tab.kind == "plugin" then { shell[1], shell[#shell] } else shell
			local more = TabMenu.entries {
				close = function()
					close(id)
				end,
				close_side = function(side: string?)
					local list = ids()
					local me = table.find(list, id) or 0
					for i, other in list do
						if other ~= id and (side == nil or (side == "left" and i < me) or (side == "right" and i > me)) then
							close(other)
						end
					end
				end,
				reopen = if #(state.closed:peek()[k] or {}) > 0
					then function()
						reopen()
					end
					else nil,
			}
			table.move(more, 1, #more, #out + 1, out)
			return out
		end,
		closed = function(): { any }
			local out = {}
			local stack = state.closed:get()[key()] or {}
			for i = #stack, 1, -1 do
				table.insert(out, { title = TermTab.title(stack[i].tab) })
			end
			return out
		end,
		reopen = reopen,
		tail = ds.IconButton { icon = "plus", label = ui.t("panel.dock.new"), size = "sm", tone = "quiet", w = TabStrip.H, h = TabStrip.H, on_click = add },
	}

	-- Whose dock: the checkout its tabs belong to.
	local function checkout(): string
		local chat = route.session:get()
		if not chat or fork_layout.waiting() then
			return ""
		end
		local project = route.project:get()
		local name = worktrees.checkout_name(worktrees.chat(chat.id))
		if name then
			return name
		end
		local cwd = chat.cwd or (if project then project.path else nil) or ""
		return string.match(cwd, "[^/]+$") or cwd
	end
	local function full(): boolean
		return fork_layout.full:get()
	end
	local function toggle_full()
		fork_layout.full:set(not full())
	end

	return ui.column {
		id = "fork-terminal-dock",
		ref = root,
		w_full = true,
		h_full = true,
		min_h = 0,
		focusable = true,
		focus = { outline = 0 },
		on_focus = function()
			levels.claim("dock")
		end,
		on_press = function()
			levels.claim("dock")
		end,
		ui.row {
			id = "fork-terminal-toolbar",
			w_full = true,
			h = "$zeron.size.bar",
			shrink = 0,
			px = "$space.1",
			gap = "$space.1",
			items = "center",
			border_sides = { 0, 0, 1, 0 },
			border_color = "$border",
			strip,
			ui.text { checkout, literal = true, hidden = function(): boolean
				return (root.width or 0) < NAMED_FROM
			end, shrink = 1000, min_w = 0, max_w = 200, truncate = true, px = "$space.2", text_size = "$font.size.sm", color = "$text.tertiary", tooltip = ds.Tooltip {
				function(): string
					local chat = route.session:get()
					return if chat then chat.cwd or "" else ""
				end,
			} },
			ui.presence(function(): string
				return if full() then "full" else "part"
			end, function(which: string): Node
				local on = which == "full"
				return ds.IconButton {
					icon = if on then "collapse-arrows" else "expand-arrows",
					label = ui.t(if on then "panel.dock.restore" else "panel.dock.maximise"),
					size = "sm",
					tone = "quiet",
					on_click = toggle_full,
				}
			end),
			ds.IconButton { icon = "alt-arrow-down", label = ui.t("panel.dock.hide"), size = "sm", tone = "quiet", on_click = hide },
			ui.presence(function(): string
				local chat = route.session:get()
				if not chat or not fork_layout.terminal:get() then
					return ""
				end
				for _, t in tabs() do
					if t.kind == "plugin" then
						return chat.id
					end
				end
				return ""
			end, function(id: string): Node
				return if id == "" then ui.div {} else ui.div { provide = { session = id }, ui.slot("linux-workbench.dock", {}) }
			end),
			TermTab.Watch {
				tabs = function(): { any }
					return if fork_layout.terminal:get() then tabs() else {}
				end,
				front = function(): string?
					return if fork_layout.terminal:get() then active() else nil
				end,
			},
		},
		ui.presence(function(): string
			local id = active()
			return if id and find(id) then `{key()}\0{id}` elseif fork_layout.waiting() then "waiting" else ""
		end, function(which: string): Node
			local k, id = string.match(which, "^([^%z]*)%z(.*)$")
			if which == "waiting" then
				return ds.EmptyState { title = ui.t("panel.dock.waiting") :: any, body = ui.t("panel.dock.waiting_hint") :: any, size = "sm", fill = true }
			elseif not k then
				return ds.EmptyState { title = ui.t("panel.dock.empty") :: any, size = "sm", fill = true, action = { label = ui.t("panel.dock.new") :: any, on_click = add } }
			end
			local tab = find(id)
			if tab and tab.kind == "plugin" then
				-- (The chat in front reads it: the one it was opened from may be gone, its dock shared.)
				local chat = route.session:peek()
				local now = table.clone(tab)
				now.data = table.clone(tab.data or {})
				now.data.session = if chat then chat.id else now.data.session
				return ui.column { id = "dock-plugin", w_full = true, grow = 1, min_h = 0, require("@app/screens/panel/plugin_body")(now) }
			end
			return Terminal.Terminal { key = k, tab = id, session = route.session, project = route.project }
		end, fm.swap { w_full = true, grow = 1, min_h = 0 }),
		dialogs.node,
	}
end)
