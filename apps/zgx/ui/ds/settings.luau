local locale = require("@self/locale")
local Links = require("@ds/links")
local Icon = require("@self/icon")
local Tile = require("@self/tile")
local control = require("@self/control")
local SectionTitle = require("@self/section_title")
local Hint = require("@self/hint")
local FadeText = require("@self/fade_text")
local PrivateText = require("@self/private_text")
local Tabs = require("@self/tabs")
local SearchField = require("@self/search_field")
local EmptyState = require("@self/empty_state")
local Button = require("@self/button")
local skeleton = require("@self/skeleton")
local Tooltip = require("@self/tooltip")

local M = {}

local MIN_TEXT = 180
local ROW = "$zeron.settings.row"

-- Where a row's words start: 8 in the row, 4 in the card, past its 1 edge.
M.TEXT_INSET = 13
-- The room between a card's edge and its rows, and between two rows.
local PAD = "$space.1"

function M.inset(pad: number?): any
	return ui.raw(M.TEXT_INSET - (pad or 0), "a row's words' inset, past the card's 1 edge")
end

export type PageProps = {
	title: control.Live<string> | Message,
	description: (control.Live<string> | Message)?,
	trail: Node?,
	trail_top: boolean?,
	aside: Node?,
	aside_w: number?,
	aside_top: control.Live<boolean>?,
	[number]: Child,
}

local ASIDE = 180

function M.Page(props: PageProps): Node
	local children: { any } = {}
	for _, c in ipairs(props :: any) do
		table.insert(children, c)
	end
	local function top(): boolean
		return control.value(props.aside_top) == true
	end
	local groups = ui.column {
		grow = 1,
		min_w = 0,
		w_full = if props.aside then top else true,
		gap = "$space.5",
		table.unpack(children),
	}
	local body: Node
	if props.aside then
		body = ui.div {
			w_full = true,
			gap = "$space.5",
			direction = function(): Direction
				return if top() then "column_reverse" else "row"
			end,
			items = function(): Align
				return if top() then "stretch" else "start"
			end,
			groups,
			ui.column {
				shrink = 0,
				w = function(): number | string
					return if top() then "100%" else (props.aside_w or ASIDE)
				end,
				items = function(): Align
					return if top() then "center" else "stretch"
				end,
				props.aside,
			},
		}
	else
		body = groups
	end
	return ui.column {
		w_full = true,
		max_w = ui.theme.get("zeron.settings.measure") :: number?,
		gap = "$space.5",
		ui.row {
			px = M.inset(),
			gap = "$space.3",
			items = "start",
			flex_wrap = true,
			ui.column {
				grow = 1,
				basis = 0,
				min_w = MIN_TEXT,
				gap = "$space.1",
				ui.row {
					min_h = "$zeron.size.button",
					items = "center",
					ui.text { props.title, literal = true, heading = 1, text_size = "$font.size.lg", line_height = "$font.line.lg", weight = "$font.weight.semibold", color = "$text.primary" },
				},
				if props.description
					then ui.text { props.description, literal = true, text_size = "$font.size.md", line_height = "$font.line.md", color = "$text.secondary", wrap = true }
					else nil,
			},
			if props.trail
				then ui.row { min_h = "$zeron.size.button", items = "center", props.trail }
				else nil,
		},
		body,
	}
end

export type SectionProps = {
	title: (string | Message)?,
	description: (string | Message)?,
	trail: Node?,
	[number]: Child,
}

function M.Section(props: SectionProps): Node
	local children: { any } = {}
	for _, c in ipairs(props :: any) do
		table.insert(children, c)
	end
	local head: Node? = nil
	if props.title or props.description then
		head = ui.column {
			px = M.inset(),
			pb = if props.description then "$space.2" else nil,
			if props.title
				then ui.row { min_h = "$zeron.size.row", items = "center", SectionTitle { props.title, trail = props.trail, heading = 2 } }
				else nil,
			if props.description then Hint { props.description } else nil,
		}
	end
	return ui.column {
		w_full = true,
		gap = "$zeron.space.hair",
		role = "group",
		label = props.title,
		head,
		table.unpack(children),
	}
end

-- A card: raised, rows inside it 4 from its edges and from each other.
local function card(props: { [any]: any }): { [any]: any }
	props.w_full = true
	props.rounded = "$radius.xl"
	props.bg = "$zeron.settings.card"
	props.border = 1
	props.border_color = "$border"
	props.p = PAD
	props.gap = PAD
	return props
end
M.card = card

-- Rows used to be parted by a hairline; the gap does it now. (Kept for
-- plugins that still ask for one inside a card of their own.)
function M.Rule(): Node
	return ui.div { hidden = true }
end

function M.Later(on: () -> boolean, row: Node): Node
	return ui.show(on, row)
end

export type GroupProps = { [number]: Child }

function M.Group(props: GroupProps): Node
	return ui.column(card { table.unpack(props :: any) })
end

M.CatalogRow = ui.component(function(props: { row: Node, over: State<boolean>? }): Node
	local over = props.over or ui.use_state(false)
	return ui.column {
		class = "catalog-row",
		w_full = true,
		rounded = "$radius.md",
		bg = function(): string
			return if over:get() then "$hover" else "#00000000"
		end,
		on_hover = function(inside: boolean)
			over:set(inside)
		end,
		props.row,
	}
end)
local CatalogRow = M.CatalogRow

export type EachOptions = { key: (item: any) -> any, wash: boolean? }

function M.Each(list: State<{ any }>, row: (item: any, i: number, now: State<any>) -> Node, opts: EachOptions): Node
	return ui.show(
		function(): boolean
			return #list:get() > 0
		end,
		ui.column(card {
			ui.each(list, function(item: any, i: number, now: State<any>): Node
				return if opts.wash then CatalogRow { row = row(item, i, now) } else row(item, i, now)
			end, {
				key = opts.key,
				w_full = true,
				gap = PAD,
			}),
		})
	)
end

export type EachListOptions = {
	key: (item: any) -> any,
	height: (item: any) -> number,
	text: ((item: any) -> string)?,
}

function M.EachList(list: State<{ any }>, row: (item: any, i: State<number>, now: State<any>) -> Node, opts: EachListOptions): Node
	local text = opts.text
	local unique = ui.computed(function(): { any }
		local raw = list:get()
		if type(raw) ~= "table" then
			return {}
		end
		local n_raw = #raw
		if n_raw == 0 then
			return raw
		end
		if n_raw == 1 then
			local first = raw[1]
			if first ~= nil and opts.key(first) ~= nil then
				return raw
			end
		end
		local seen: { [any]: boolean } = {}
		local dirty = false
		for i = 1, n_raw do
			local item = raw[i]
			if item == nil then
				dirty = true
				break
			end
			local k = opts.key(item)
			if k == nil or seen[k] then
				dirty = true
				break
			end
			seen[k] = true
		end
		if not dirty then
			return raw
		end
		table.clear(seen)
		local out: { any } = {}
		for i = 1, n_raw do
			local item = raw[i]
			if item ~= nil then
				local k = opts.key(item)
				if k ~= nil and not seen[k] then
					seen[k] = true
					table.insert(out, item)
				end
			end
		end
		return out
	end)
	return ui.show(
		function(): boolean
			return #unique:get() > 0
		end,
		ui.column(card {
			ui.list {
				data = unique,
				key = opts.key,
				heights = function(): { number }
					local out: { number } = {}
					local list_now = unique:get()
					for i, item in list_now do
						out[i] = opts.height(item) + (if i < #list_now then 4 else 0)
					end
					return out
				end,
				row_text = if text
					then function(i: number): string
						local item = unique:peek()[i]
						return if item ~= nil then text(item) else ""
					end
					else nil,
				w_full = true,
				virtualize = "ancestor",
				row = function(item: any, i: State<number>, now: State<any>): Node
					if item == nil then
						return ui.div {}
					end
					return ui.column {
						w_full = true,
						row(item, i, now),
					}
				end,
			},
		})
	)
end

-- A row's height, for a list that asks before it is drawn.
function M.truncated_row_h(_lead: number?): number
	return (ui.theme.get("zeron.settings.row") :: number?) or 28
end

export type RowProps = {
	label: string | Message | () -> string,
	description: (string | Message | () -> string)?,
	icon: Icon.Name?,
	lead: Node?,
	badge: Node?,
	control: Node?,
	stacked: boolean?,
	on_click: (() -> ())?,
	href: (string | () -> string)?,
	value: (string | Message | () -> string)?,
	disabled: Props_disabled,
	danger: boolean?,
	truncate: boolean?,
	private_label: boolean?,
	private_description: boolean?,
	byline: (string | Message | () -> string)?,
	detail: (string | Message | () -> string?)?,
	detail_action: Node?,
	-- Only means something while the row above is on: a step in.
	nested: boolean?,
	-- Something is happening to it: its row in that tone's wash.
	tone: ("accent" | "warning" | "danger")?,
}

-- What a row says beside its name, on the one line there is. A sentence that
-- doesn't fit would read as half of one, so then a mark holds it instead.
local Meta = ui.component(function(props: { text: any, private: boolean? }): Node
	local clip, words = ui.ref(), ui.ref()
	local style: { [any]: any } = {
		props.text,
		literal = true,
		ref = words,
		shrink = 0,
		text_size = "$font.size.sm",
		line_height = "$font.line.sm",
		color = "$text.tertiary",
	}
	-- What changes as things go (a problem, a state) stays readable from its
	-- start; what only explains steps aside.
	if type(props.text) == "function" then
		return ui.row {
			grow = 1,
			basis = 0,
			min_w = 0,
			items = "center",
			justify = "end",
			ui.row {
				shrink = 1,
				min_w = 0,
				tooltip = if props.private then nil else Tooltip.of(props.text),
				(if props.private then PrivateText else FadeText) {
					props.text,
					truncate = if props.private then true else nil,
					shrink = 1,
					min_w = 0,
					text_size = "$font.size.sm",
					line_height = "$font.line.sm",
					color = "$text.tertiary",
				},
			},
		}
	end
	local function over(): boolean
		return (words.width or 0) > (clip.width or 0) + 0.5
	end
	return ui.row {
		grow = 1,
		basis = 0,
		min_w = 16,
		items = "center",
		justify = "end",
		ui.row {
			ref = clip,
			grow = 1,
			basis = 0,
			min_w = 0,
			overflow = "hidden",
			justify = "end",
			fade_x = { 0, 0 },
			opacity = function(): number
				return if over() then 0 else 1
			end,
			if props.private then PrivateText(style) else ui.text(style),
		},
		-- (A hidden address isn't said by its note either.)
		if props.private then nil else ui.show(over, ui.div {
			shrink = 0,
			w = 16,
			h = 16,
			color = "$text.tertiary",
			cursor = "default",
			focusable = true,
			role = "img",
			label = props.text,
			rounded = "$radius.sm",
			focus = control.ring,
			tooltip = Tooltip.of(props.text),
			tooltip_delay = 200,
			Icon { name = "info-circle", size = 16 },
		}),
	}
end)

function M.Row(props: RowProps): Node
	local ink = if props.danger then "$zeron.tone.danger.ink" else "$text.primary"
	local label: Node
	if props.private_label then
		label = PrivateText { props.label, truncate = props.truncate, text_size = "$font.size.md", line_height = "$font.line.md", color = ink }
	elseif props.truncate then
		label = FadeText { props.label, shrink = 1, min_w = 0, text_size = "$font.size.md", line_height = "$font.line.md", color = ink }
	else
		label = ui.text { props.label, literal = true, shrink = 1, min_w = 0, text_size = "$font.size.md", line_height = "$font.line.md", color = ink, wrap = true }
	end
	local lead: Node? = props.lead
	if not lead and props.icon then
		lead = ui.row { w = 20, h = 20, shrink = 0, items = "center", justify = "center", color = "$text.secondary", Icon { name = props.icon, size = 16 } }
	end
	local trail: Node? = props.control
	if props.on_click then
		trail = ui.row {
			gap = "$space.1",
			items = "center",
			shrink = 0,
			color = "$text.tertiary",
			if props.value then ui.text { props.value, literal = true, text_size = "$font.size.sm", color = "$text.tertiary" } else nil,
			Icon { name = "alt-arrow-right", size = 16 },
		}
	end
	local function disabled(): boolean
		return control.value(props.disabled) == true
	end
	-- With nothing at its end, a row is there for its words: they get their room.
	local explains = props.description ~= nil and trail == nil
	local line = ui.row {
		w_full = true,
		min_h = ROW,
		gap = "$space.2",
		items = "center",
		lead,
		label,
		props.badge,
		if props.byline
			then FadeText { props.byline, shrink = 1, min_w = 0, text_size = "$font.size.sm", line_height = "$font.line.sm", color = "$text.tertiary" }
			else nil,
		if props.description and not explains
			then Meta { text = props.description, private = props.private_description }
			else ui.div { grow = 1 },
		if trail and not props.stacked
			then ui.row { shrink = 0, max_w = ui.theme.get("zeron.settings.control") :: number?, items = "center", justify = "end", trail }
			else nil,
	}
	local row: { [any]: any } = {
		w_full = true,
		pl = if props.nested then "$space.5" else "$space.2",
		pr = "$space.2",
		rounded = "$radius.md",
		bg = if props.tone then `$zeron.tone.{props.tone}.wash` else nil,
		disabled = props.disabled,
		opacity = if props.disabled
			then function(): any
				return if disabled() then "$zeron.disabled" else nil
			end
			else nil,
		line,
	}
	if explains then
		local style = { props.description, text_size = "$font.size.sm", line_height = "$font.line.sm", color = "$text.tertiary" } :: any
		if props.private_description then
			style.truncate = true
			table.insert(row, ui.row { w_full = true, pb = "$zeron.space.tight", PrivateText(style) })
		else
			style.literal, style.wrap, style.pb = true, true, "$zeron.space.tight"
			table.insert(row, ui.text(style))
		end
	end
	if props.stacked and trail then
		table.insert(row, ui.div { w_full = true, pb = "$space.2", trail })
	end
	if props.detail then
		-- What is happening to it now (it failed, it is downloading): under
		-- the line, and only while there is something to say.
		table.insert(row, ui.show(function(): boolean
			local d = control.text(props.detail)
			return d ~= nil and d ~= ""
		end, ui.row {
			w_full = true,
			pb = "$zeron.space.tight",
			gap = "$space.3",
			items = "start",
			ui.text {
				function(): string
					return control.text(props.detail) or ""
				end,
				literal = true,
				grow = 1,
				min_w = 0,
				text_size = "$font.size.sm",
				line_height = "$font.line.sm",
				color = "$text.tertiary",
				wrap = true,
			},
			props.detail_action,
		}))
	end
	if props.on_click then
		row.role = "button"
		row.label = props.label
		row.focusable = function(): boolean
			return not disabled()
		end
		row.cursor = "pointer"
		row.on_click = props.on_click
		local href = props.href
		if href then
			row.context_menu = Links.outside_menu(function(): string?
				return if type(href) == "function" then href() else href
			end, props.on_click)
		end
		row.hover = { bg = "$hover" }
		row.active = { bg = "$pressed" }
		row.focus = control.ring
	end
	return ui.column(row)
end

export type NavItem = { value: any?, label: (string | Message)?, icon: Icon.Name?, tile: { label: string, hue: string?, svg: string? }?, heading: (string | Message)?, class: string? }
export type NavProps = {
	value: State<any>,
	items: { NavItem } | State<{ NavItem }> | () -> { NavItem },
	on_choose: ((value: any) -> ())?,
	w: number?,
	width: State<number>?,
	min_w: number?,
	max_w: number?,
	top: number?,
	card: boolean?,
	lead: { NavItem }?,
	head: Node?,
	hide_rows: (() -> boolean)?,
	foot: Node?,
	account: Node?,
}

function M.Nav(props: NavProps): Node
	local function row(item: NavItem, lead_row: boolean): Node
		if item.heading then
			return ui.row {
				h = "$zeron.menu.heading",
				px = "$space.2",
				items = "center",
				ui.text { item.heading, literal = true, text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.tertiary" },
			}
		else
			local function on(): boolean
				return props.value:get() == item.value
			end
			return ui.row {
				class = item.class,
				role = if lead_row then "button" else "tab",
				label = item.label,
				selected = if lead_row then nil else on,
				focusable = true,
				cursor = "pointer",
				w_full = true,
				h = "$zeron.menu.row",
				px = "$space.2",
				gap = "$space.2",
				items = "center",
				rounded = "$radius.md",
				bg = function()
					return if on() then "$zeron.selected.flat.bg" else "#00000000"
				end,
				color = function()
					return if on() then "$text.primary" else "$text.secondary"
				end,
				hover = { color = "$text.primary" },
				focus = control.ring,
				on_click = function()
					if props.on_choose then
						props.on_choose(item.value)
					else
						props.value:set(item.value)
					end
				end,
				if item.tile
					then Tile {
						label = item.tile.label,
						hue = if item.tile.svg then nil else item.tile.hue,
						size = 16,
						inside = if item.tile.svg
							then ui.svg { code = item.tile.svg, w = 10, h = 10, shrink = 0, tint = "$text.primary", aria_hidden = true }
							else nil,
					}
					elseif item.icon then ui.div { shrink = 0, y = -0.5, Icon { name = item.icon, size = 16 } }
					else nil,
				ui.text { item.label or "", literal = true, text_size = "$font.size.md" },
			}
		end
	end
	local leads: { Node } = {}
	for _, item in props.lead or {} do
		table.insert(leads, row(item, true))
	end
	local rows: { Node } = {}
	local items = props.items
	if type(items) == "table" and getmetatable(items :: any) == nil then
		for _, item in items :: { NavItem } do
			table.insert(rows, row(item, false))
		end
	else
		local list = if type(items) == "function"
			then ui.computed(function(): { NavItem }
				local raw = (items :: () -> { NavItem })()
				local out: { NavItem } = {}
				for i, item in raw do
					if type(item) == "table" and (control.is_message(item.label) or control.is_message(item.heading)) then
						local copy = table.clone(item)
						if control.is_message(copy.label) then
							copy.label = control.text(copy.label)
						end
						if control.is_message(copy.heading) then
							copy.heading = control.text(copy.heading)
						end
						out[i] = copy
					else
						out[i] = item
					end
				end
				return out
			end)
			else items
		table.insert(
			rows,
			ui.each(list :: any, function(item: NavItem): Node
				return row(item, false)
			end, {
				key = function(item: NavItem): any
					return item.value or `heading:{item.heading}`
				end,
				w_full = true,
				gap = "$zeron.list.gap",
			})
		)
	end
	local function pages(): Node
		return ui.column {
			w_full = true,
			gap = "$zeron.list.gap",
			role = "tablist",
			label = locale.t("ds.settings.nav.pages"),
			focus_group = "vertical",
			table.unpack(rows),
		}
	end
	local function scrolled(): Node
		return ui.scroll {
			w_full = true,
			grow = 1,
			min_h = 0,
			fade = { 12, 12 },
			fade_overflow = true,
			pages(),
		}
	end
	local width = props.width
	local lo, hi = props.min_w or 0, props.max_w or math.huge
	local edge_over = ui.state("settings_nav_edge_over", false)
	local dragging = ui.state("settings_nav_dragging", false)
	local resizing, from_x, from_w = false, 0, 0
	return ui.column {
		w = if width
			then function(): number
				local w = math.clamp(width:get(), lo, hi)
				return if props.card then ui.raw(math.max(w - 2, 0), "inside the settings card's 1-point edge") else w
			end
			else props.w or 200,
		h_full = true,
		min_h = 0,
		shrink = 0,
		relative = true,
		px = "$space.2",
		pb = "$space.2",
		pt = if props.top then ui.raw(props.top + (ui.theme.get("space.2") :: number), "the title bar's strip over the rows, then the list's own inset") else "$space.2",
		gap = "$zeron.list.gap",
		ui.div {
			absolute = true,
			right = 0,
			top = 0,
			bottom = 0,
			w = 1,
			pointer_events = "none",
			bg = function(): string
				if edge_over:get() or dragging:get() then
					return "$border.strong"
				end
				return if props.card then "#00000000" else "$border.subtle"
			end,
		},
		if #leads > 0 then ui.column { w_full = true, gap = "$zeron.list.gap", table.unpack(leads) } else nil,
		props.head,
		if props.hide_rows
			then ui.show(function(): boolean
				return not (props.hide_rows :: () -> boolean)()
			end, scrolled(), ui.div { grow = 1, min_h = 0 })
			else scrolled(),
		props.foot,
		if props.account then ui.div { w_full = true, shrink = 0, pt = "$space.1", props.account } else nil,
		if width
			then ui.div {
				absolute = true,
				right = 0,
				top = 0,
				bottom = 0,
				w = 6,
				cursor = "col_resize",
				label = locale.t("ds.settings.nav.resize"),
				on_hover = function(inside: boolean)
					edge_over:set(inside)
				end,
				on_press = function(e)
					from_x, from_w = e.x, math.clamp(width:peek(), lo, hi)
					resizing = true
					dragging:set(true)
				end,
				on_pointer_move = function(e)
					if resizing then
						width:set(math.clamp(from_w + e.x - from_x, lo, hi))
					end
				end,
				on_release = function()
					resizing = false
					dragging:set(false)
				end,
			}
			else nil,
	}
end


export type CatalogProps = {
	title: string | Message,
	description: (string | Message)?,
	trail: Node?,
	trail_top: boolean?,
	search: { value: State<string>, placeholder: string | Message },
	tabs: { value: State<string>, label: string | Message, options: { any } },
	new: { label: string | Message, on_click: () -> () }?,
	import: { label: string | Message, on_click: () -> () }?,
	notice: (() -> Node)?,
	notice_when: (() -> boolean)?,
	status: () -> string,
	states: { [string]: () -> Node }?,
	found: State<{ any }>,
	row: (item: any, i: number, now: State<any>) -> Node,
	key: (item: any) -> any,
	none: (tab: string) -> Node,
	hint: { id: string?, text: string | Message }?,
	overlays: { Node }?,
}

local function trail(props: CatalogProps): Node?
	local new = if props.new
		then Button {
			tone = "secondary",
			size = "sm",
			on_click = props.new.on_click,
			props.new.label,
		}
		else nil
	local import = props.import
	if not import then
		return new
	end
	return ui.row {
		gap = "$space.2",
		items = "center",
		Button { tone = "ghost", size = "sm", on_click = import.on_click, import.label },
		new,
	}
end

function M.Catalog(props: CatalogProps): Node
	local query, tab = props.search.value, props.tabs.value
	local function said(node: Node): Node
		return ui.column { w_full = true, node }
	end
	local function nomatch(): Node
		return said(EmptyState {
			icon = "search",
			title = locale.t("ds.settings.catalog.nothing_matches", { query = query }),
			body = locale.t("ds.settings.catalog.try_another"),
			size = "sm",
			action = {
				label = locale.t("ds.settings.catalog.clear_search"),
				on_click = function()
					query:set("")
				end,
			},
		})
	end
	local function rows(): Node
		return ui.each(props.found, function(item: any, i: number, now: State<any>): Node
			return CatalogRow { row = props.row(item, i, now) }
		end, { key = props.key, w_full = true, gap = PAD })
	end
	local function inside(key: string): Node
		if key == "loading" then
			return ui.column {
				w_full = true,
				gap = PAD,
				skeleton.Row { trail = 40 },
				skeleton.Row { title = 96, line = 280, trail = 40 },
				skeleton.Row { title = 120, line = 200, trail = 40 },
			}
		end
		local which = string.match(key, "^list:(%a+)") or "installed"
		if string.match(key, ":nomatch$") then
			return nomatch()
		elseif string.match(key, ":none$") then
			return said(props.none(which))
		end
		return rows()
	end
	local function body_card(): Node
		return ui.column(card {
			id = "catalog-card",
			SearchField {
				value = query,
				placeholder = props.search.placeholder,
				name = props.search.placeholder,
				w_full = true,
			},
			ui.presence(function(): string
				local s = props.status()
				if #props.found:get() > 0 then
					return `list:{tab:get()}`
				elseif s ~= "ready" then
					return "loading"
				end
				return if query:get() ~= "" then `list:{tab:get()}:nomatch` else `list:{tab:get()}:none`
			end, inside, { w_full = true, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 }, mode = "wait" }),
		})
	end
	local function body(key: string): Node
		local own = props.states and props.states[key]
		if own then
			return own()
		end
		return body_card()
	end
	local column: { any } = {
		w_full = true,
		gap = "$space.4",
		ui.row {
			w_full = true,
			items = "end",
			gap = "$space.2",
			Tabs {
				value = tab,
				label = props.tabs.label,
				rule = true,
				options = props.tabs.options,
				trail = trail(props),
			},
		},
		if props.notice and props.notice_when
			then ui.show(props.notice_when, ui.column { w_full = true, (props.notice :: () -> Node)() })
			elseif props.notice then props.notice()
			else nil,
		ui.presence(function(): string
			local s = props.status()
			return if props.states and props.states[s] then s else "card"
		end, body, { w_full = true, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 }, mode = "wait" }),
	}
	if props.hint then
		table.insert(column, ui.text {
			id = props.hint.id,
			props.hint.text,
			px = M.inset(),
			w_full = true,
			wrap = true,
			text_size = "$font.size.sm",
			line_height = "$font.line.sm",
			color = "$text.tertiary",
		})
	end
	local page: { any } = {
		title = props.title,
		description = props.description,
		trail = props.trail,
		trail_top = props.trail_top,
		ui.column(column),
	}
	for _, overlay in props.overlays or {} do
		table.insert(page, overlay)
	end
	return M.Page(page :: any)
end

return M
