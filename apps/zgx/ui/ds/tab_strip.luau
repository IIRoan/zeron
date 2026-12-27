-- The one strip of tabs, for every level: the chats in the title bar, a chat's panel, a checkout's dock. A level says what its tabs hold
-- (`Props`); the tab itself, its states, dragging, what doesn't fit and what was closed are here. The lists' own rules: ds/tab_model.

local ContextMenu = require("@self/context_menu")
local HoverCard = require("@self/hover_card")
local Icon = require("@self/icon")
local Menu = require("@self/menu")
local SearchField = require("@self/search_field")
local SessionRow = require("@self/session_row")
local control = require("@self/control")
local locale = require("@self/locale")
local model = require("@self/tab_model")
local motion = require("@self/motion")

local M = {}

M.H = 28
local SLOT, PAD, GAP, OVERLAP = 16, 10, model.GAP, 4
-- The hairline after the pinned tabs, with its margins; "4 more" with its glyph.
local PIN_RULE, MORE_W, MENU_W = 9, 92, 340
-- The hairline between the tools' tabs and the rest, with its margins.
local TOOL_RULE = 13
-- The least of a tab that stands alone, the rest in "2 more".
local ALONE = 88

function M.Wash(lit: () -> boolean): Node
	local on = ui.computed(function(): number
		return if lit() then 1 else 0
	end)
	return ui.div {
		absolute = true,
		left = 0,
		top = 0,
		right = 0,
		bottom = 0,
		rounded = "$radius.lg",
		bg = "$hover",
		pointer_events = "none",
		opacity = motion.tween(on, motion.hover()),
	}
end

function M.keys(id: string, list: () -> { string }, go: (id: string) -> (), ref_of: (id: string) -> any): (e: any) -> boolean
	return function(e: any): boolean
		if e.shift or e.ctrl or e.alt or e.meta then
			return false
		end
		local tabs = list()
		local at = table.find(tabs, id)
		if not at or #tabs == 0 then
			return false
		end
		local to = if e.key == "ArrowLeft"
			then math.max(1, at - 1)
			elseif e.key == "ArrowRight" then math.min(#tabs, at + 1)
			elseif e.key == "Home" then 1
			elseif e.key == "End" then #tabs
			else nil
		if not to then
			return false
		end
		local next_id = tabs[to]
		if next_id ~= id then
			go(next_id)
			local r = ref_of(next_id)
			local el = if r then r:peek() else nil
			if el then
				el:focus()
			end
		end
		return true
	end
end

export type Closed = { title: string, detail: string? }
export type Props = {
	key: string,
	-- The strip's own id.
	name: string?,
	label: Label,
	items: () -> { string },
	active: () -> string?,
	title: (id: string) -> string,
	lead: (id: string) -> Node,
	-- How many marks its lead has (a split's two); one if not said.
	marks: ((id: string) -> number)?,
	-- Said after its label: a count, a split's "+1".
	count: ((id: string) -> string?)?,
	-- Its trail's dot: "unsaved", "failed", "running" or "waiting".
	dot: ((id: string) -> string?)?,
	-- Its status, for what doesn't fit ("4 more" wears the most urgent).
	status: ((id: string) -> string?)?,
	detail: ((id: string) -> string)?,
	pinned: ((id: string) -> boolean)?,
	-- A tool's tab (the file tree, Source control), known by its icon: its name shows while it's open.
	tool: ((id: string) -> boolean)?,
	preview: ((id: string) -> boolean)?,
	card: ((id: string) -> Node)?,
	menu: ((id: string) -> { any })?,
	go: (id: string, keys: boolean?) -> (),
	close: (id: string) -> (),
	closable: ((id: string) -> boolean)?,
	-- The mouse's side buttons over a tab, which takes them from what is under it.
	aux: ((e: any) -> any)?,
	keep: ((id: string) -> ())?,
	move: (id: string, after: string?, before: string?) -> (),
	payload: ((id: string) -> { [string]: any }?)?,
	on_away: ((away: boolean) -> ())?,
	-- Things dropped on a tab: a chat joins its split.
	join: {
		takes: (payload: any) -> boolean,
		can: (payload: any, id: string) -> boolean,
		drop: (payload: any, id: string) -> (),
		spring: (payload: any, id: string) -> boolean,
	}?,
	-- And on the strip beside them: a tab of its own.
	adopt: { takes: (payload: any) -> boolean, drop: (payload: any) -> () }?,
	extra: ((id: string) -> { [string]: any })?,
	closed: (() -> { Closed })?,
	-- Opens the nth of `closed`.
	reopen: ((n: number) -> ())?,
	-- After the tabs: the "+".
	tail: Node?,
	tail_w: number?,
	-- What the tabs belong to: they don't rise as this changes.
	scope: (() -> string)?,
}

type Phase = "idle" | "lifted" | "away" | "settling"

local DOTS: { [string]: string } = {
	unsaved = "$text.secondary",
	failed = "$zeron.status.failed",
	running = "$zeron.status.done",
	waiting = "$zeron.status.approval",
}
function M.Dot(kind: string): Node
	return ui.div {
		role = "img",
		label = locale.s(`ds.tab_strip.dot.{kind}`),
		w = 6,
		h = 6,
		shrink = 0,
		rounded = "$radius.full",
		bg = DOTS[kind] or DOTS.unsaved,
	}
end

local function rank(kind: string?): number
	return if kind then SessionRow.URGENCY[kind] or 99 else 100
end

local function dash(key: string, what: string): string
	return `{(string.gsub(key, "_", "-"))}-{what}`
end

-- The ×. The tab takes its click (`on_press`): a click or a pressed look of its own would keep the press, and a tab held by it wouldn't drag.
local function cross(): Node
	return ui.row {
		role = "button",
		label = locale.t("ds.tab_strip.close"),
		w = SLOT,
		h = SLOT,
		items = "center",
		justify = "center",
		rounded = "$radius.sm",
		color = "$text.tertiary",
		cursor = "pointer",
		hover = { bg = "$hover", color = "$text.primary" },
		Icon { name = "close", size = 12 },
	}
end

local function lead_alone(props: Props, id: string): boolean
	return props.tool ~= nil and props.tool(id) and props.active() ~= id
end

-- What a tab shows of itself: its lead (or, under the pointer, the × in its place: `closes`), its label, what's said after it.
local function face(props: Props, id: string, lit: (() -> boolean)?, closes: (() -> boolean)?): { Node }
	local function count(): string?
		return if props.count then props.count(id) else nil
	end
	local function closing(): boolean
		return closes ~= nil and closes()
	end
	local function pinned(): boolean
		return props.pinned ~= nil and props.pinned(id)
	end
	return {
		ui.row {
			shrink = 0,
			h = SLOT,
			items = "center",
			justify = "center",
			min_w = SLOT,
			relative = true,
			ui.row {
				items = "center",
				opacity = function(): number
					if closing() then
						return 0
					end
					-- (A state's glyph is never dimmed.)
					local quiet = lit ~= nil and not lit() and not (props.status ~= nil and props.status(id) ~= nil)
					return if quiet then 0.75 else 1
				end,
				props.lead(id),
			},
			ui.show(closing, function(): Node
				return ui.row {
					absolute = true,
					left = 0,
					right = 0,
					top = 0,
					bottom = 0,
					items = "center",
					justify = "center",
					cross(),
				}
			end),
		},
		ui.show(
			function(): boolean
				return not pinned() and not (lead_alone(props, id) and count() == nil)
			end,
			ui.row {
				grow = 1,
				min_w = 0,
				gap = "$space.2",
				items = "center",
				ui.text {
					function(): string
						return props.title(id)
					end,
					literal = true,
					min_w = 0,
					truncate = true,
					text_size = "$font.size.sm",
					hidden = function(): boolean
						return lead_alone(props, id)
					end,
					weight = function(): string
						return if lit == nil or lit() then "$font.weight.medium" else "$font.weight.regular"
					end,
				},
				ui.show(function(): boolean
					return count() ~= nil
				end, ui.text {
					function(): string
						return count() or ""
					end,
					literal = true,
					shrink = 0,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
					tabular = true,
					color = function(): string
						return if lit and lit() then "$text.secondary" else "$text.tertiary"
					end,
				}),
			}
		),
	}
end

-- The list behind "4 more": what isn't shown, what is, what was closed.
local function more_menu(props: Props, open: State<boolean>, anchor: any, hidden: () -> { string }, shown: () -> { string }, go: (string) -> ()): Node
	return ui.popover(Menu.panel {
		open = open,
		anchor = anchor,
		label = locale.t("ds.tab_strip.more_label"),
		placement = { side = "bottom", align = "end", offset = 6 },
		w = MENU_W,
		build = function()
			local query = ui.use_state("")
			local at = ui.use_state(1)
			type Row = { id: string?, n: number?, title: string, detail: string, heading: string? }
			-- (All a row shows: one that changes is made again.)
			local function row_key(r: Row): string
				return `{r.id or ""}\0{r.n or 0}\0{r.heading or ""}\0{r.title}\0{r.detail}`
			end
			local rows = ui.computed(function(): { Row }
				local q = string.lower(query:get())
				local out: { Row } = {}
				local function section(heading: string, list: { Row })
					local first = true
					for _, r in list do
						if q == "" or string.find(string.lower(`{r.title} {r.detail}`), q, 1, true) then
							r.heading = if first then heading else nil
							first = false
							table.insert(out, r)
						end
					end
				end
				local function tabs(list: { string }): { Row }
					local made: { Row } = {}
					for _, id in list do
						table.insert(made, { id = id, title = props.title(id), detail = if props.detail then props.detail(id) else "" })
					end
					return made
				end
				section("ds.tab_strip.hidden", tabs(hidden()))
				section("ds.tab_strip.shown", tabs(shown()))
				local closed: { Row } = {}
				for n, c in if props.closed then props.closed() else {} do
					table.insert(closed, { n = n, title = c.title, detail = c.detail or "" })
				end
				section("ds.tab_strip.closed", closed)
				return out
			end)
			ui.effect(function()
				query:get()
				at:set(1)
			end)
			local function choose(r: Row?)
				if not r then
					return
				end
				open:set(false)
				if r.id then
					go(r.id)
				elseif r.n and props.reopen then
					props.reopen(r.n)
				end
			end
			return ui.column {
				id = dash(props.key, "more-menu"),
				w_full = true,
				ui.div {
					w_full = true,
					p = "$space.1",
					SearchField {
						value = query,
						size = "sm",
						w_full = true,
						autofocus = true,
						placeholder = locale.t("ds.tab_strip.filter"),
						name = locale.t("ds.tab_strip.filter"),
						on_key = function(e: any): boolean?
							local n = #rows:peek()
							if e.key == "ArrowDown" or e.key == "ArrowUp" then
								if n > 0 then
									at:set((at:peek() - 1 + (if e.key == "ArrowDown" then 1 else -1)) % n + 1)
								end
								return true
							elseif e.key == "Enter" then
								choose(rows:peek()[at:peek()])
								return true
							end
							return nil
						end,
					},
				},
				Menu.Rule(),
				ui.scroll {
					w_full = true,
					max_h = 420,
					overscroll = "contain",
					ui.column {
						w_full = true,
						p = "$space.1",
						ui.each(rows, function(now: Row): Node
							local id = now.id
							return ui.column {
								w_full = true,
								if now.heading then Menu.Heading { locale.s(now.heading) } else nil,
								Menu.Row {
									class = "tab-more-row",
									label = now.title,
									lead = if id
										then ui.row { min_w = SLOT, h = SLOT, shrink = 0, items = "center", justify = "center", props.lead(id) }
										else ui.div { w = SLOT, h = SLOT, shrink = 0, color = "$text.tertiary", Icon { name = "history", size = 16 } },
									lit = function(): boolean
										local r = rows:get()[at:get()]
										return r ~= nil and row_key(r) == row_key(now)
									end,
									on_click = function()
										choose(now)
									end,
									trail = {
										ui.text { now.detail, literal = true, shrink = 0, max_w = 120, truncate = true, text_size = "$font.size.sm", color = "$text.tertiary" },
									},
								},
							}
						end, {
							key = row_key,
							w_full = true,
						}),
						ui.show(function(): boolean
							return #rows:get() == 0
						end, ui.text { locale.t("ds.tab_strip.none"), p = "$space.2", text_size = "$font.size.sm", color = "$text.tertiary" }),
					},
				},
			}
		end,
	})
end

M.Bar = ui.component(function(props: Props): Node
	local held = ui.use_state(nil :: string?)
	local phase = ui.use_state("idle" :: Phase)
	-- Where the tab carried stands among those shown.
	local at = ui.use_state(1)
	local from_at = 1
	local grab, pointer = 0, 0
	local dropped = false
	local settle: any = nil
	local frame, ghost = ui.ref(), ui.ref()
	local held_w = 0
	local mounted = ui.use_state(0)
	local refs: { [string]: any } = {}
	local tail_w = if props.tail then (props.tail_w or M.H) + GAP else 0

	local function is_pinned(id: string): boolean
		return props.pinned ~= nil and props.pinned(id)
	end
	local function measured(id: string): number
		mounted:get()
		local r = refs[id]
		return if r then r.width or 0 else 0
	end
	-- How wide a tab's own words make it, once it was laid out with them: it's only ever narrower for want of room.
	local widest = ui.use_state({} :: { [string]: number })
	local function words_of(id: string): string
		return `{id}\0{props.title(id)}\0{if props.count then props.count(id) or "" else ""}`
	end
	local function natural(id: string): number
		return widest:get()[words_of(id)] or 0
	end
	local function pinned_w(id: string): number
		local n = if props.marks then props.marks(id) else 1
		return model.PINNED + (n - 1) * (SLOT - OVERLAP)
	end

	-- What fits: the strip never scrolls. Kept between fits: what it showed, and the tabs used last.
	local was_shown: { string } = {}
	local recent: { string } = {}
	local fitted = ui.computed(function(): { shown: { string }, hidden: { string } }
		local list, seen = {}, {} :: { [string]: boolean }
		local rule = 0
		for _, id in props.items() do
			if not seen[id] then
				seen[id] = true
				table.insert(list, id)
				if is_pinned(id) then
					rule = PIN_RULE
				end
			end
		end
		local active = props.active()
		if active then
			recent = model.touch(recent, active)
		end
		local shown, hidden = model.fit {
			list = list,
			active = active,
			least = function(id: string): number
				if is_pinned(id) then
					return pinned_w(id)
				elseif id == active then
					-- (Its own words', not what it's narrowed to while it stands alone.)
					local own = natural(id)
					local w = if own > 0 then own else measured(id)
					return if w > 0 then math.min(w, model.MOST) else model.MOST
				end
				local w = if lead_alone(props, id) then measured(id) else natural(id)
				return if w > 0 then math.min(w, model.LEAST) else model.LEAST
			end,
			room = if (frame.width or 0) > 0 then math.max((frame.width or 0) - tail_w - rule, 1) else 0,
			more = MORE_W,
			shown = was_shown,
			recent = recent,
		}
		was_shown = shown
		return { shown = shown, hidden = hidden }
	end)

	-- What it can't do without: the tab in front at its least, the rest in "2 more", and what stands at its
	-- end. What shares the row gives way to it, not under it.
	local function least_w(): number
		local now = fitted:get()
		local active = props.active()
		local n = #now.shown + #now.hidden
		return (if active and not is_pinned(active) then math.min(natural(active), ALONE) elseif active then pinned_w(active) else 0)
			+ (if n > 1 then MORE_W + GAP else 0)
			+ tail_w
	end

	local order = ui.computed(function(): { string }
		local list = fitted:get().shown
		local id = held:get()
		if not id or not table.find(list, id) then
			return list
		end
		local out: { string } = {}
		for _, k in list do
			if k ~= id then
				table.insert(out, k)
			end
		end
		table.insert(out, math.clamp(at:get(), 1, #out + 1), id)
		return out
	end)
	local function last_pinned(): string?
		local last: string? = nil
		for _, id in order:get() do
			if is_pinned(id) then
				last = id
			end
		end
		return last
	end

	-- The last of the tools the strip begins with, before the rest.
	local last_tool = ui.computed(function(): string?
		local last: string? = nil
		for _, id in order:get() do
			if not (props.tool ~= nil and props.tool(id)) then
				return last
			end
			last = id
		end
		return nil
	end)

	local function width(id: string): number
		return if id == held:peek() then held_w else measured(id)
	end
	local function left_in(list: { string }, id: string): number
		local x = 0
		for i, k in list do
			if k == id then
				return x
			end
			x += width(k) + GAP
			if is_pinned(k) and not (list[i + 1] and is_pinned(list[i + 1])) then
				x += PIN_RULE
			elseif k == last_tool:peek() then
				x += TOOL_RULE
			end
		end
		return x
	end

	local function place()
		local id = held:peek()
		if not id or phase:peek() ~= "lifted" then
			return
		end
		local x = math.clamp(pointer - grab, 0, math.max(0, (frame.width or 0) - held_w))
		anime.utils.set(ghost, { x = x })
		local to = x + held_w
		local before, left, past = 0, 0, false
		-- (Pinned and unpinned tabs move among their own.)
		local own, first, last = is_pinned(id), 1, 0
		local list = order:peek()
		local n = 0
		for i, k in list do
			local kw = width(k)
			if k == id then
				past = true
			else
				n += 1
				local middle = left + kw / 2
				if (past and to > middle) or (not past and x >= middle) then
					before += 1
				end
				if is_pinned(k) then
					first = if own then first else n + 1
					last = if own then n else last
				end
			end
			left += kw + GAP + (if is_pinned(k) and not (list[i + 1] and is_pinned(list[i + 1])) then PIN_RULE else 0)
		end
		local want = math.clamp(before + 1, first, if own then last + 1 else n + 1)
		if at:peek() ~= want then
			at:set(want)
		end
	end
	local function set_phase(to: Phase)
		local was = phase:peek()
		if was == to then
			return
		end
		phase:set(to)
		if props.on_away and (was == "away") ~= (to == "away") then
			props.on_away(to == "away")
		end
	end
	local function present(id: string): boolean
		return table.find(fitted:peek().shown, id) ~= nil
	end
	local function finish()
		settle = nil
		held:set(nil)
		set_phase("idle")
	end
	local function settle_in()
		local id = held:peek()
		if not id then
			return finish()
		end
		set_phase("settling")
		if motion.reduced_now() then
			return finish()
		end
		settle = anime.animate(ghost, {
			x = left_in(order:peek(), id),
			ease = motion.tab_ease(),
			onComplete = finish,
		})
	end
	local function begin(id: string)
		if settle then
			settle:cancel()
			settle = nil
		end
		local list = fitted:peek().shown
		from_at = table.find(list, id) or 1
		dropped = false
		held_w = measured(id)
		local x = left_in(list, id)
		pointer = x + grab
		anime.utils.set(ghost, { x = x })
		at:set(from_at)
		held:set(id)
		set_phase("lifted")
	end
	local function ended(accepted: boolean)
		local id = held:peek()
		if dropped or not id then
			return
		end
		if (phase:peek() == "away" and accepted) or not present(id) then
			return finish()
		end
		at:set(from_at)
		set_phase("lifted")
		settle_in()
	end
	local function carried(payload: any): boolean
		local id = held:peek()
		return id ~= nil and type(payload) == "table" and payload[props.key] == id
	end
	local function track(e: any)
		local el = frame:peek()
		local r = if el then ui.window_rect(el) else nil
		if r then
			pointer = e.x - r.x
		end
	end

	-- The tab under the pointer as it's carried.
	local function lifted(id: string, shadow: string): Node
		return ui.row {
			w = held_w,
			h = M.H,
			px = PAD,
			gap = "$space.2",
			items = "center",
			rounded = "$radius.md",
			bg = "$surface.overlay",
			border = 1,
			border_color = "$border.strong",
			shadow = shadow,
			color = "$text.primary",
			rotate = if motion.reduced_now() then 0 else -1,
			table.unpack(face(props, id)),
		}
	end

	local scope = if props.scope then props.scope() else ""
	local settled = false
	ui.after(0, function()
		settled = true
	end)

	local function go(id: string)
		props.go(id)
	end

	local function tab(id: string): Node
		local hovered = ui.use_state(false)
		-- (An icon pressed to open its tool is no × under the same pointer: it comes as the pointer comes back.)
		local came_open = ui.use_state(false)
		local on_cross = false
		local over = ui.use_state(false)
		local ref = ui.ref()
		refs[id] = ref
		ui.on_cleanup(function()
			if refs[id] == ref then
				refs[id] = nil
			end
		end)
		local function active(): boolean
			return props.active() == id
		end
		local function pinned(): boolean
			return is_pinned(id)
		end
		local function closable(): boolean
			return props.closable == nil or props.closable(id)
		end
		local function lifted_now(): boolean
			return held:get() == id
		end
		local function closing(): boolean
			return hovered:get() and came_open:get() and closable() and not pinned() and not lead_alone(props, id) and not lifted_now()
		end
		local tooltip: any
		if props.card then
			tooltip = HoverCard.Card { w = MENU_W, p = 0, props.card(id) }
		else
			tooltip = HoverCard.Tip {
				px = "$space.2",
				py = "$space.1",
				max_w = 320,
				ui.text {
					function(): string
						return props.title(id)
					end,
					literal = true,
					wrap = true,
					text_size = "$font.size.xs",
				},
			}
		end
		local box: { [any]: any } = {
			id = dash(props.key, id),
			ref = ref,
			on_mount = function(el: any)
				mounted:set(mounted:peek() + 1)
				local now = if props.scope then props.scope() else ""
				if settled and now == scope and not motion.reduced_now() then
					anime.animate(el, { y = { 6, 0 }, duration = 220, ease = "out(3)" })
				end
				scope = now
			end,
			role = "tab",
			label = function(): string
				return props.title(id)
			end,
			selected = active,
			w_full = true,
			h = M.H,
			px = function(): number
				return if pinned() then ui.raw((model.PINNED - SLOT) / 2, "its lead in the middle") else ui.raw(PAD, "a tab hugs its words")
			end,
			gap = "$space.2",
			items = "center",
			rounded = "$radius.md",
			cursor = "pointer",
			relative = true,
			color = function(): string
				if active() or hovered:get() then
					return "$text.primary"
				end
				return if props.preview ~= nil and props.preview(id) then "$text.tertiary" else "$text.secondary"
			end,
			tooltip = tooltip,
			tooltip_placement = { side = "bottom", align = "start", offset = 6 },
			on_resize = function(size: { w: number, h: number })
				local as = words_of(id)
				if not lead_alone(props, id) and size.w > (widest:peek()[as] or 0) then
					widest:set_key(as, size.w)
				end
			end,
			on_hover = function(inside: boolean)
				came_open:set(inside and not lead_alone(props, id))
				hovered:set(inside)
			end,
			on_click = function()
				if on_cross then
					props.close(id)
				else
					go(id)
				end
			end,
			on_double_click = if props.keep
				then function()
					(props.keep :: any)(id)
				end
				else nil,
			on_aux_click = function(e: any)
				if e.button ~= "middle" then
					if props.aux then
						props.aux(e)
					end
				elseif closable() then
					props.close(id)
				end
			end,
			focus = control.ring,
			on_key = M.keys(id, function(): { string }
				return order:peek()
			end, function(other: string)
				props.go(other, false)
			end, function(other: string): any
				return refs[other]
			end),
			on_press = function(e: any)
				grab = e.local_x
				on_cross = closing() and e.local_x >= PAD and e.local_x < PAD + SLOT and math.abs(e.local_y - M.H / 2) <= SLOT / 2
			end,
			on_drag = function(): any
				local payload: { [string]: any } = (if props.payload then props.payload(id) else nil) or {}
				payload[props.key] = id
				begin(id)
				return payload
			end,
			on_drag_end = function(_payload: any, accepted: boolean)
				ended(accepted)
			end,
			drag_preview = function(): Node
				return ui.div {
					absolute = true,
					opacity = function(): number
						return if phase:get() == "away" then 1 else 0
					end,
					lifted(id, "$shadow.md"),
				}
			end,
			-- (Its slot, while it's carried: a gap where it stood, the bar where it would land.)
			ui.show(lifted_now, ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				rounded = "$radius.md",
				bg = "$surface.sunken",
				border = 1,
				border_color = "$border",
				ui.div {
					absolute = true,
					left = -3,
					top = 4,
					bottom = 4,
					w = 2,
					rounded = "$radius.full",
					bg = "$accent",
					opacity = function(): number
						return if phase:get() == "lifted" and at:get() ~= from_at then 1 else 0
					end,
				},
			}),
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				rounded = "$radius.md",
				bg = "$zeron.selected.flat.bg",
				pointer_events = "none",
				opacity = motion.tween(ui.computed(function(): number
					return if active() and not lifted_now() then 1 else 0
				end), motion.hover()),
			},
			M.Wash(function(): boolean
				return hovered:get() and not active() and not lifted_now()
			end),
			ui.show(function(): boolean
				return over:get()
			end, ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				rounded = "$radius.md",
				bg = "$zeron.inset.drop",
				border = 1,
				border_color = "$zeron.inset.drop_edge",
				pointer_events = "none",
			}),
			ui.row {
				grow = 1,
				min_w = 0,
				h_full = true,
				gap = "$space.2",
				items = "center",
				justify = function(): string
					return if pinned() then "center" else "start"
				end,
				opacity = function(): number
					return if lifted_now() then 0 else 1
				end,
				table.unpack(face(props, id, active, closing)),
			},
			ui.show(function(): boolean
				return not pinned() and props.dot ~= nil and props.dot(id) ~= nil
			end, ui.row {
				w = SLOT,
				h = SLOT,
				shrink = 0,
				items = "center",
				justify = "center",
				opacity = function(): number
					return if lifted_now() then 0 else 1
				end,
				ui.presence(function(): string
					return (if props.dot then props.dot(id) else nil) or ""
				end, function(which: string): Node
					return if which == "" then ui.div {} else M.Dot(which)
				end, { shrink = 0 }),
			}),
		}
		for k, v in if props.extra then props.extra(id) else {} do
			box[k] = v
		end
		local join = props.join
		if join then
			box.drop_when = join.takes
			box.on_drag_over = function(payload: any)
				local can = join.can(payload, id)
				if over:peek() ~= can then
					over:set(can)
				end
			end
			box.on_drag_leave = function()
				over:set(false)
			end
			box.on_drop = function(payload: any)
				over:set(false)
				join.drop(payload, id)
			end
			box.on_drag_spring = function(payload: any): boolean
				return over:peek() and join.spring(payload, id)
			end
		end
		return ContextMenu {
			label = locale.t("ds.tab_strip.actions"),
			ring = "$radius.md",
			shrink = function(): number
				local alone = active() and #fitted:get().shown == 1
				return if (active() and not alone) or pinned() or lead_alone(props, id) then 0 else 1
			end,
			w = function(): any
				return if pinned() then ui.raw(pinned_w(id), "its lead alone") else "auto"
			end,
			min_w = function(): number
				return if pinned() or lead_alone(props, id) then 0 else math.min(natural(id), if active() and #fitted:get().shown == 1 then ALONE else model.LEAST)
			end,
			max_w = model.MOST,
			mr = function(): any
				return ui.raw(if last_pinned() == id then PIN_RULE elseif last_tool:get() == id then TOOL_RULE else 0, "the hairline after it, with its margins")
			end,
			items = function(): { any }
				return if props.menu then props.menu(id) else {}
			end,
			ui.row(box),
			ui.show(function(): boolean
				return last_pinned() == id or last_tool:get() == id
			end, ui.div {
				absolute = true,
				right = function(): any
					return ui.raw(-((if last_pinned() == id then PIN_RULE else TOOL_RULE) + GAP) / 2, "between these tabs and the rest")
				end,
				top = 6,
				h = 16,
				w = 1,
				bg = "$border",
				pointer_events = "none",
			}),
		}
	end

	local adopting = ui.use_state(false)
	local more_open = ui.use_state(false)
	local function hidden(): { string }
		return model.by_urgency(fitted:get().hidden, function(id: string): number
			return rank(if props.status then props.status(id) else nil)
		end)
	end
	local trigger = ui.button {
		id = dash(props.key, "more"),
		h = M.H,
		shrink = 0,
		pl = "$space.2",
		pr = "$space.1",
		gap = "$space.1",
		items = "center",
		rounded = "$radius.md",
		cursor = "pointer",
		bg = function(): string
			return if more_open:get() then "$zeron.selected.flat.bg" else "#00000000"
		end,
		color = "$text.secondary",
		hover = { bg = "$hover", color = "$text.primary" },
		focus = control.ring,
		label = locale.t("ds.tab_strip.more_label"),
		on_click = function()
			more_open:set(not more_open:peek())
		end,
		ui.presence(function(): string
			local first = hidden()[1]
			return (if first and props.status then props.status(first) else nil) or ""
		end, function(kind: string): Node
			return if kind == "" then ui.div {} else SessionRow.state(kind :: any)
		end),
		ui.text {
			function(): string
				return locale.s("ds.tab_strip.more", { n = #fitted:get().hidden })
			end,
			text_size = "$font.size.xs",
			weight = "$font.weight.medium",
			tabular = true,
		},
		Icon { name = "alt-arrow-down", size = 12 },
	}
	local more = ui.show(
		function(): boolean
			return #fitted:get().hidden > 0
		end,
		more_menu(props, more_open, trigger, hidden, function(): { string }
			return fitted:get().shown
		end, go)
	)

	return ui.row {
		id = props.name,
		role = "tablist",
		label = props.label,
		relative = true,
		grow = 1,
		min_w = function(): any
			return ui.raw(least_w(), "its least tabs")
		end,
		h_full = true,
		items = "center",
		window_drag = true,
		drop_when = function(payload: any): boolean
			return carried(payload) or (props.adopt ~= nil and props.adopt.takes(payload))
		end,
		on_drag_over = function(payload: any, e: any)
			if not carried(payload) then
				adopting:set(true)
				return
			end
			track(e)
			if phase:peek() == "away" then
				set_phase("lifted")
			end
			place()
		end,
		on_drag_leave = function()
			adopting:set(false)
			if phase:peek() == "lifted" then
				set_phase("away")
			end
		end,
		on_drop = function(payload: any, e: any)
			adopting:set(false)
			if props.adopt and not carried(payload) then
				props.adopt.drop(payload)
				return
			end
			local id = held:peek()
			if not id or not carried(payload) then
				return
			end
			dropped = true
			if not present(id) then
				return finish()
			end
			track(e)
			set_phase("lifted")
			place()
			local list = order:peek()
			local i = table.find(list, id) or 1
			settle_in()
			if at:peek() ~= from_at then
				props.move(id, list[i - 1], list[i + 1])
			end
		end,
		ui.row {
			ref = frame,
			relative = true,
			grow = 1,
			min_w = 0,
			h = M.H,
			items = "center",
			gap = ui.raw(GAP, "as the fit counts it (ds/tab_model)"),
			ui.each(order, tab, {
				key = function(id: string): string
					return id
				end,
				-- (The tabs are the strip's own items: they shrink against its width.)
				display = "contents",
				animate = motion.tab_slide(),
			}),
			ui.show(adopting, ui.div { w = 2, h = 20, shrink = 0, rounded = "$radius.full", bg = "$accent", pointer_events = "none" }),
			more,
			props.tail,
			ui.div {
				id = dash(props.key, "lifted"),
				ref = ghost,
				absolute = true,
				left = 0,
				top = 0,
				pointer_events = "none",
				opacity = function(): number
					local now = phase:get()
					return if held:get() and (now == "lifted" or now == "settling") then 1 else 0
				end,
				ui.presence(function(): string
					return held:get() or ""
				end, function(id: string): Node
					return if id == "" then ui.div {} else lifted(id, "$shadow.md")
				end),
			},
		},
	}
end)

return M
