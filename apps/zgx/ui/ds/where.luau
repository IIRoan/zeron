-- Where a chat works, said and chosen the same way everywhere: device ›
-- project › checkout › branch. `Line` says it (the composer, the page's
-- header, a pane's toolbar); `Picker` is the composer's Work in menu for a new
-- chat, `Fixed` a chat's own, which can't change.
local locale = require("@self/locale")
local Icon = require("@self/icon")
local FadeText = require("@self/fade_text")
local Tile = require("@self/tile")
local Dropdown = require("@self/dropdown")
local IconButton = require("@self/icon_button").IconButton
local Button = require("@self/button")
local TextField = require("@self/text_field")
local Menu = require("@self/menu")
local StatusGlyph = require("@self/status_glyph")
local control = require("@self/control")

local M = {}

export type Device = {
	value: string,
	label: string,
	cloud: boolean?,
	you: boolean?,
	offline: boolean?,
	description: string?,
	disabled: boolean?,
}
export type Fixed = {
	device: string?,
	name: string?,
	worktree: boolean,
	project: string?,
	hue: string?,
	src: string?,
	emoji: string?,
	cloud: boolean?,
	reach: string?,
}
type Choice = Dropdown.Item

export type Project = {
	value: string,
	label: string,
	hue: string?,
	src: string?,
	emoji: string?,
	warn: boolean?,
	disabled: boolean?,
	description: string?,
	plain: boolean?,
}

-- What the Work in menu offers beside the choice itself. Each part is shown
-- only when given: an older engine can't name a worktree before it is made.
export type Work = {
	-- A chat's own device and project: only its checkout is to choose.
	stays: (() -> boolean)?,
	-- Its worktree, when that is gone and no other place was picked yet.
	lost: (() -> { name: string, branch: string? }?)?,
	on_pick: (() -> ())?,
	main: (() -> string?)?,
	main_warning: (() -> string?)?,
	main_branch: (() -> string?)?,
	existing: State<string?>?,
	worktrees: (() -> { Dropdown.Item })?,
	shared: (() -> string?)?,
	name: State<string>?,
	name_error: (() -> string?)?,
	-- What an empty Name falls back to.
	shown_name: (() -> string)?,
	reroll: (() -> ())?,
	from_note: (() -> string?)?,
	on_open: (() -> ())?,
	own_branch: State<string>?,
	branch_error: (() -> string?)?,
	branch_use: (() -> { label: string, run: () -> () }?)?,
	prefix: (() -> string)?,
	renames: (() -> boolean)?,
	folder: (() -> string?)?,
	setup: (() -> string?)?,
	on_setup: (() -> ())?,
}
export type Checkout = { name: string, icon: Icon.Name, state: ("working" | "failed" | "waiting")?, gone: boolean?, new: boolean? }
export type Place = {
	id: string?,
	device: (() -> string?)?,
	project: () -> Project?,
	in_project: () -> boolean,
	checkout: (() -> Checkout?)?,
	branch: () -> string,
	-- What stands for it all while it is folded.
	glyph: () -> Icon.Name?,
	device_glyph: (() -> Icon.Name)?,
	folded: () -> boolean,
	-- What it's laid out in, once known: with too little the device goes first.
	room: (() -> number?)?,
	on_need: ((w: number) -> ())?,
	on_measures: ((name: number, branch: number, device: number) -> ())?,
}

M.NO_PROJECT = "none"
local NO_PROJECT = M.NO_PROJECT
local CHIP_H, CHIP_RADIUS = 24, "$radius.md"
local PROJECT_MIN, PROJECT_MAX, BRANCH_MAX, BRANCH_FLOOR = 44, 140, 180, 36
local DEVICE_MAX, DEVICE_MIN = 120, 36
local CHECKOUT_MIN, CHECKOUT_MAX = 88, 180
local PLACE_CHEVRON = 14
-- A segment's own glyph and its gap.
local GLYPH = 16
local LIFT = "$zeron.space.hair"
-- The line with its button's padding, but for its words; a checkout's glyph and chevron.
local LINE_CHROME, CHECKOUT_CHROME = 104, 34
local LABEL_W = 56

local function worded(t: { [string]: any }, words: { [string]: string }): any
	local out = table.clone(t)
	for field, key in words do
		out[field] = locale.s(key)
	end
	return out
end

local function list_of(given: any): any
	if type(given) == "function" then
		local call: () -> any = given
		return call()
	elseif type(given) == "userdata" then
		local state: State<any> = given
		return state:get()
	end
	return given or {}
end

local function said(f: (() -> string?)?): string?
	local text = if f then f() else nil
	return if text ~= "" then text else nil
end

local function CHECKOUTS(): { Choice }
	return {
	worded({ value = "local", icon = "folder" }, {
		label = "ds.composer.checkout.local",
		description = "ds.composer.checkout.local_hint",
	}),
	worded({ value = "worktree", icon = "worktree" }, {
		label = "ds.composer.checkout.worktree",
		description = "ds.composer.checkout.worktree_hint",
	}),
	}
end

local function REACHES(): { Choice }
	return {
	worded({ value = "devices", icon = "monitor" }, {
		label = "ds.composer.reach.devices",
		description = "ds.composer.reach.devices_hint",
	}),
	worded({ value = "isolated", icon = "shield-check" }, {
		label = "ds.composer.reach.isolated",
		description = "ds.composer.reach.isolated_hint",
	}),
	}
end

local function choice_mark(current: () -> Choice, ink: string?): Node
	return ui.presence(function(): string
		local c = current()
		return if c.hue or c.src or c.emoji then "tile" else "icon"
	end, function(kind: string): Node
		if kind == "tile" then
			return Tile {
				label = function(): string?
					return current().label
				end,
				hue = function(): string?
					return current().hue
				end,
				src = function(): string?
					return current().src
				end,
				emoji = function(): string?
					return current().emoji
				end,
				project = function(): string?
					return (current() :: any).project
				end,
				size = 18,
			}
		end
		return Menu.glyph(function(): Icon.Name
			return current().icon or "monitor"
		end, ink)
	end)
end

local function fixed_row(label: Message, current: () -> Choice): Node
	return ui.menu_item(Menu.look {
		label = label,
		disabled = true,
		cursor = "default",
		hover = {},
		active = {},
		choice_mark(current, "$text.disabled"),
		FadeText {
			function()
				return current().label
			end,
			text_size = "$font.size.md",
			color = "$text.disabled",
			grow = 1,
		},
	})
end

local function submenu(
	corridor: Menu.Corridor,
	label: Message,
	value: State<string?>,
	choices: { Choice } | () -> { Choice },
	fallback: number | () -> number,
	search: string?,
	actions: { Dropdown.Action }?,
	unlisted: ({ Choice } | () -> { Choice })?,
	on_choose: ((v: string) -> ())?,
	on: (() -> boolean)?,
	named: boolean?,
	empty: ((query: string) -> Dropdown.Empty)?
): Node
	local current_state = ui.computed(function(): Choice
		if on and not on() and unlisted then
			return list_of(unlisted)[1]
		end
		local v = value:get()
		local listed = list_of(choices) :: { Choice }
		for _, c in listed do
			if c.value == v then
				return c
			end
		end
		if unlisted then
			for _, c in list_of(unlisted) :: { Choice } do
				if c.value == v then
					return c
				end
			end
		end
		local at: number = if type(fallback) == "function" then fallback() else fallback
		return listed[at] or listed[1] or { value = "", label = "" }
	end)
	local function current(): Choice
		return current_state:get()
	end
	return Dropdown {
		corridor = corridor,
		on_choose = on_choose,
		value = value,
		items = choices,
		actions = actions,
		label = label :: any,
		search = search or false,
		empty = empty,
		width = 260,
		submenu = true,
		placement = { side = "right", align = "start", offset = 7 },
		trigger = function(menu: Dropdown.Menu): Node
			return ui.menu_item(Menu.look {
				label = label,
				bg = function()
					return if menu.open:get() then "$hover" else "#00000000"
				end,
				on_mount = menu.on_mount,
				on_click = menu.on_click,
				on_hover = menu.on_hover,
				on_pointer_move = menu.on_pointer_move,
				if named
					then ui.text { label, w = LABEL_W, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" }
					else choice_mark(current),
				FadeText {
					function()
						return current().label
					end,
					text_size = "$font.size.md",
					color = "$text.primary",
					grow = 1,
				},
				ui.show(function()
					return current().warn == true
				end, ui.div {
					self = "center",
					shrink = 0,
					color = "$warning",
					Icon { name = "wifi-off", size = 12 },
				}),
				if on then Menu.check(on) else nil,
				Menu.chevron(),
			})
		end,
	}
end

function M.on_cloud(device: State<string?>?, devices: any): boolean
	if not device or not devices then
		return false
	end
	local chosen = device:get()
	for _, d in list_of(devices) :: { Device } do
		if d.value == chosen then
			return d.cloud == true
		end
	end
	return false
end

local function note(text: Message | () -> string, ink: string?): Node
	return ui.text {
		text,
		literal = if type(text) == "function" then true else nil,
		w_full = true,
		wrap = true,
		px = "$space.2",
		pb = "$space.1",
		text_size = "$font.size.sm",
		line_height = "$font.line.sm",
		color = ink or "$text.tertiary",
	}
end

-- What sending makes: from where, called what, on which branch. Nothing here
-- exists until then.
local function new_block(corridor: Menu.Corridor, branch: State<string?>, branches: any, w: any, empty: any): Node
	local function line(key: string, ...: Node?): Node
		return ui.row {
			w_full = true,
			min_h = "$zeron.menu.row",
			px = "$space.2",
			gap = "$space.2",
			items = "center",
			ui.text { locale.t(key), w = LABEL_W, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			...,
		}
	end
	local function quiet(text: () -> string?): Node
		return FadeText {
			function(): string
				return text() or ""
			end,
			literal = true,
			grow = 1,
			font = "$font.mono",
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		}
	end
	local lines: { Node } = {
		submenu(corridor, locale.t("ds.where.from"), branch, branches, 1, locale.s("ds.composer.branch.search"), nil, nil, nil, nil, true, empty),
	}
	if w.from_note then
		table.insert(lines, ui.show(function(): boolean
			return said(w.from_note) ~= nil
		end, note(function(): string
			return said(w.from_note) or ""
		end)))
	end
	if w.name then
		-- (Known once an engine has named one; the field may be empty then.)
		local function named(): boolean
			return said(w.folder) ~= nil
		end
		local function shown_name(): string
			local typed = w.name:get()
			return if typed ~= "" or not w.shown_name then typed else w.shown_name()
		end
		table.insert(lines, ui.show(named, ui.column {
			w_full = true,
			gap = "$zeron.list.gap",
			line("ds.where.name", TextField {
				value = w.name,
				name = locale.t("ds.where.name"),
				size = "sm",
				grow = 1,
				placeholder = shown_name,
				error = function(): string?
					return said(w.name_error)
				end,
				trailing = if w.reroll
					then IconButton { icon = "refresh", label = locale.t("ds.where.another_name"), size = "sm", on_click = w.reroll }
					else nil,
			}),
			if w.own_branch
				then line("ds.composer.branch.label", TextField {
					value = w.own_branch,
					name = locale.t("ds.composer.branch.label"),
					size = "sm",
					grow = 1,
					clearable = true,
					placeholder = function(): string
						return (if w.prefix then w.prefix() else "") .. shown_name()
					end,
					error = function(): string?
						return said(w.branch_error)
					end,
				})
				else nil,
			if w.branch_use
				then ui.show(function(): boolean
					return w.branch_use() ~= nil
				end, ui.row {
					w_full = true,
					px = "$space.2",
					justify = "end",
					Button {
						function(): string
							local use = w.branch_use()
							return if use then use.label else ""
						end,
						size = "sm",
						tone = "ghost",
						on_click = function()
							local use = w.branch_use()
							if use then
								use.run()
							end
						end,
					},
				})
				else nil,
			if w.own_branch
				then ui.show(function(): boolean
					return w.own_branch:get() == "" and (w.renames == nil or w.renames())
				end, note(locale.t("ds.where.renamed")))
				else nil,
			line("ds.where.folder", quiet(function(): string?
				return said(w.folder)
			end)),
		}))
	end
	if w.setup then
		table.insert(lines, ui.show(function(): boolean
			return said(w.setup) ~= nil
		end, line("ds.where.setup", quiet(function(): string?
			return said(w.setup)
		end), if w.on_setup
			then ui.button {
				label = locale.t("ds.where.edit_setup"),
				shrink = 0,
				px = "$space.1",
				bg = "#00000000",
				color = "$text.secondary",
				hover = { color = "$text.primary" },
				text_size = "$font.size.sm",
				on_click = w.on_setup,
				locale.t("ds.where.edit"),
			}
			else nil)))
	end
	return ui.column {
		id = "work-in-new",
		w_full = true,
		mt = "$space.1",
		py = "$space.1",
		gap = "$zeron.list.gap",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		table.unpack(lines),
	}
end

local function work_in(
	corridor: Menu.Corridor,
	project: State<string?>?,
	projects: ({ Project } | State<{ Project }> | () -> { Project })?,
	on_new_project: (() -> ())?,
	checkout: State<string?>?,
	device: State<string?>?,
	devices: ({ Device } | State<{ Device }> | () -> { Device })?,
	reach: State<string?>?,
	reach_default: (() -> string?)?,
	branch: State<string?>?,
	branches: any,
	work: Work?,
	empty: any
): Node
	local w: any = work or {}
	local function moves(): boolean
		return w.stays == nil or not w.stays()
	end
	local rows: { Node } = {
		ui.show(moves, Menu.Heading { locale.t("ds.composer.work_in") }),
	}
	if device and devices then
		local choices_state = ui.computed(function(): { Choice }
			local out: { Choice } = {}
			for _, d in list_of(devices) :: { Device } do
				local icon: Icon.Name = if d.cloud then "cloud" else "monitor"
				table.insert(out, {
					value = d.value,
					label = d.label,
					icon = icon,
					tag = if d.you then locale.s("ds.composer.device.you") else nil,
					warn = d.offline,
					description = d.description,
					disabled = d.disabled,
				})
			end
			return out
		end)
		local function choices(): { Choice }
			return choices_state:get()
		end
		table.insert(
			rows,
			ui.show(function(): boolean
				return moves() and #(list_of(devices) :: { Device }) > 0
			end, submenu(corridor, locale.t("ds.composer.device.label"), device, choices, 1, locale.s("ds.composer.device.search")))
		)
	end
	if project and projects then
		local choices_state = ui.computed(function(): { Choice }
			local out: { Choice } = {}
			for _, p in list_of(projects) :: { Project } do
				local icon: Icon.Name? = if p.hue or p.src or p.emoji then nil else "folder"
				table.insert(out, {
					value = p.value,
					label = p.label,
					hue = p.hue,
					src = p.src,
					emoji = p.emoji,
					icon = icon,
					warn = p.warn,
					disabled = p.disabled,
					description = p.description,
				})
			end
			return out
		end)
		local function choices(): { Choice }
			return choices_state:get()
		end
		local p = project
		table.insert(
			rows,
			ui.show(moves, submenu(corridor, locale.t("ds.composer.project.label"), project, choices, 1, locale.s("ds.composer.project.search"), {
				worded({
					icon = "close",
					on_click = function()
						p:set(NO_PROJECT)
					end,
					shown = function(): boolean
						return not M.on_cloud(device, devices)
					end,
				}, { label = "ds.composer.project.none_action" }),
				worded({ icon = "plus", on_click = on_new_project }, { label = "ds.composer.project.new" }),
			}, function(): { Choice }
				return { worded({ value = NO_PROJECT, icon = "folder" }, { label = "ds.composer.project.none" }) }
			end))
		)
	end
	if checkout then
		local kind = checkout
		local function plain(): boolean
			if not project or not projects then
				return false
			end
			local v = project:get()
			for _, pr in list_of(projects) :: { Project } do
				if pr.value == v then
					return pr.plain == true
				end
			end
			return false
		end
		local function choosing(): boolean
			return (project == nil or project:get() ~= NO_PROJECT) and not M.on_cloud(device, devices)
		end
		local function lost(): boolean
			return w.lost ~= nil and w.lost() ~= nil
		end
		local function pick(value: string)
			kind:set(value)
			if w.on_pick then
				w.on_pick()
			end
		end
		local function making(): boolean
			return choosing() and not lost() and not plain() and kind:get() ~= "local" and kind:get() ~= "existing"
		end
		local function choice(value: string, icon: Icon.Name, key: string, meta: () -> string?): Node
			local function on(): boolean
				return (kind:get() == value and not lost()) or (value == "worktree" and making())
			end
			return Menu.Row {
				role = "menuitemradio",
				label = locale.t(key),
				icon = icon,
				checked = on,
				focusable = true,
				focus = control.ring,
				on_mount = function(el: any)
					w.rows = w.rows or {}
					w.rows[value] = el
				end,
				on_click = function()
					pick(value)
				end,
				on_key = function(e: any): boolean?
					if e.key == "Enter" or e.key == " " or e.key == "Space" then
						pick(value)
						return true
					end
					return nil
				end,
				trail = {
					FadeText {
						function(): string
							return meta() or ""
						end,
						literal = true,
						text_size = "$font.size.sm",
						color = "$text.tertiary",
					},
				},
			}
		end
		table.insert(rows, ui.show(function(): boolean
			return choosing() and plain()
		end, note(locale.t("ds.where.needs_git"))))
		local checkouts: { Node } = {
			ui.show(moves, Menu.Rule()),
			Menu.Heading { locale.t("ds.composer.checkout.label") },
			choice("local", "folder", "ds.where.main", function(): string?
				return said(w.main)
			end),
			ui.show(function(): boolean
				return kind:get() == "local" and said(w.main_warning) ~= nil
			end, note(function(): string
				return said(w.main_warning) or ""
			end, "$warning")),
			choice("worktree", "worktree", "ds.where.new", function(): string
				return locale.s("ds.where.new_hint")
			end),
		}
		if w.existing and w.worktrees then
			local listed = w.worktrees
			local existing = w.existing
			table.insert(checkouts, ui.show(function(): boolean
				return #listed() > 0
			end, submenu(corridor, locale.t("ds.where.existing"), existing, listed, 1, locale.s("ds.where.search"), nil, function(): { Choice }
				return { worded({ value = "", icon = "worktree" }, { label = "ds.where.existing" }) }
			end, function()
				pick("existing")
			end, function(): boolean
				return kind:get() == "existing" and not lost()
			end)))
			table.insert(checkouts, ui.show(function(): boolean
				return kind:get() == "existing" and said(w.shared) ~= nil
			end, note(function(): string
				return said(w.shared) or ""
			end, "$warning")))
		end
		table.insert(rows, ui.show(function(): boolean
			return choosing() and not plain()
		end, ui.column { w_full = true, gap = "$zeron.list.gap", table.unpack(checkouts) }))
		if branch and branches then
			table.insert(rows, ui.show(making, new_block(corridor, branch, branches, w, empty)))
		end
	end
	if checkout and branch and branches then
		table.insert(rows, ui.show(function(): boolean
			return M.on_cloud(device, devices) and (project == nil or project:get() ~= NO_PROJECT)
		end, submenu(corridor, locale.t("ds.composer.branch.label"), branch, branches, 1, locale.s("ds.composer.branch.search"), nil, nil, nil, nil, nil, empty)))
	end
	if reach and reach_default then
		table.insert(
			rows,
			ui.show(function(): boolean
				return M.on_cloud(device, devices) and reach_default() ~= nil
			end, submenu(corridor, locale.t("ds.composer.reach.label"), reach, REACHES, function(): number
				return if reach_default() == "isolated" then 2 else 1
			end))
		)
	end
	-- (Arrows go through every row; Enter picks one or opens its choices.)
	return ui.column { w_full = true, gap = "$zeron.list.gap", focus_group = "vertical", table.unpack(rows) }
end

local function fixed_work_in(corridor: Menu.Corridor, fixed: () -> Fixed?, on_reach: ((reach: string) -> ())?): Node
	local f_state = ui.computed(function(): Fixed
		return fixed() or { worktree = false }
	end)
	local function f(): Fixed
		return f_state:get()
	end
	local rows: { Node } = {
		Menu.Heading { locale.t("ds.composer.work_in") },
		ui.show(function(): boolean
			return f().device ~= nil
		end, fixed_row(locale.t("ds.composer.device.label"), function(): Choice
			local it = f()
			return { value = it.device or "", label = it.device or "", icon = if it.cloud then "cloud" else "monitor" }
		end)),
		fixed_row(locale.t("ds.composer.project.label"), function(): Choice
			local it = f()
			if it.project then
				return { value = it.project, label = it.project, hue = it.hue, src = it.src, emoji = it.emoji }
			end
			return worded({ value = NO_PROJECT, icon = "folder" }, { label = "ds.composer.project.none" })
		end),
		ui.show(function(): boolean
			local it = f()
			return it.project ~= nil and not it.cloud
		end, fixed_row(locale.t("ds.composer.checkout.label"), function(): Choice
			return CHECKOUTS()[if f().worktree then 2 else 1]
		end)),
	}
	if on_reach then
		local reach = ui.use_state(nil :: string?)
		ui.effect(function()
			local now = f().reach
			if reach:peek() ~= now then
				reach:set(now)
			end
		end)
		table.insert(
			rows,
			ui.show(function(): boolean
				return f().cloud == true and f().reach ~= nil
			end, submenu(corridor, locale.t("ds.composer.reach.label"), reach, REACHES, 1, nil, nil, nil, on_reach))
		)
	end
	return ui.column { w_full = true, gap = "$zeron.list.gap", table.unpack(rows) }
end

local function chevron(): Node
	return ui.div {
		shrink = 0,
		color = "$text.disabled",
		aria_hidden = true,
		Icon { name = "alt-arrow-right-bold", size = 10 },
	}
end

-- The parts of the line, for a button or a row to hold. It gives way as
-- `folded` says and by its own width: the branch first, the checkout last.
function M.line(p: Place): { Child }
	local ids = p.id or "place"
	local function checkout(): Checkout?
		return if p.checkout and p.in_project() then p.checkout() else nil
	end
	local function has_checkout(): boolean
		return checkout() ~= nil
	end
	local checkout_natural = ui.ref()
	local function has_project(): boolean
		return p.project() ~= nil
	end
	local function name(): string
		local pr = p.project()
		return if pr then pr.label else locale.s("ds.composer.project.none")
	end
	local function unfolded(): boolean
		return not p.folded()
	end
	local natural, branch_natural, device_natural = ui.ref(), ui.ref(), ui.ref()
	local function device_name(): string
		return if p.device then p.device() or "" else ""
	end
	local function has_device(): boolean
		return device_name() ~= ""
	end
	local need = ui.computed(function(): number
		return LINE_CHROME
			+ math.min(device_natural.width or 0, DEVICE_MAX)
			+ math.min(natural.width or 0, PROJECT_MAX)
			+ (if p.in_project() then math.min(branch_natural.width or 0, BRANCH_MAX) else 0)
			+ (if has_checkout() then CHECKOUT_CHROME + math.min(checkout_natural.width or 0, CHECKOUT_MAX) else 0)
	end)
	if p.on_need then
		local on_need = p.on_need
		ui.effect(function()
			on_need(math.ceil(need:get()))
		end)
	end
	local function device_shown(): boolean
		local room = if p.room then p.room() else nil
		return unfolded() and has_device() and (not p.in_project() or room == nil or room >= need:get() - 1)
	end
	local function branch_min(): number
		return math.min(BRANCH_FLOOR, math.ceil(branch_natural.width or BRANCH_FLOOR))
	end
	if p.on_measures then
		local on_measures = p.on_measures
		ui.effect(function()
			local name_w, branch_w = natural.width, branch_natural.width
			if name_w and branch_w then
				on_measures(
					if has_project() or not p.in_project() then name_w + (if has_project() then GLYPH else 0) else 0,
					if p.in_project() then branch_w + GLYPH + (if has_checkout() then (checkout_natural.width or 0) + PLACE_CHEVRON + GLYPH else 0) else 0,
					if has_device() then (device_natural.width or 0) + PLACE_CHEVRON else 0
				)
			end
		end)
	end
	local function lead(): string
		if device_shown() then
			return if p.device_glyph then p.device_glyph() else "monitor"
		elseif unfolded() and p.in_project() then
			return "" -- (Each part has its own.)
		end
		return if p.in_project() then p.glyph() or "folder" else "folder"
	end
	local function glyph(name: () -> string, id: string): Node
		return ui.presence(name, function(kind: string): Node
			return ui.div { class = `place-lead-{kind}`, Icon { name = kind :: Icon.Name, size = 12 } }
		end, { shrink = 0, w = 12, h = 12, items = "center", justify = "center", id = `{ids}-{id}` })
	end
	local function ink(): string
		local c = checkout()
		return if c and c.gone then "$warning" elseif c and c.new then "$zeron.tone.accent.ink" else "$text.secondary"
	end
	return {
		ui.text {
			name,
			literal = true,
			ref = natural,
			absolute = true,
			left = 0,
			top = 0,
			opacity = 0,
			pointer_events = "none",
			aria_hidden = true,
		},
		ui.text {
			p.branch,
			literal = true,
			ref = branch_natural,
			absolute = true,
			left = 0,
			top = 0,
			opacity = 0,
			pointer_events = "none",
			aria_hidden = true,
		},
		ui.text {
			device_name,
			literal = true,
			ref = device_natural,
			absolute = true,
			left = 0,
			top = 0,
			opacity = 0,
			pointer_events = "none",
			aria_hidden = true,
		},
		ui.text {
			function(): string
				local c = checkout()
				return if c then c.name else ""
			end,
			literal = true,
			ref = checkout_natural,
			absolute = true,
			left = 0,
			top = 0,
			opacity = 0,
			pointer_events = "none",
			aria_hidden = true,
		},
		ui.show(function(): boolean
			return lead() ~= ""
		end, glyph(lead, "lead")),
		ui.show(device_shown, ui.row {
			shrink = 1,
			min_w = function(): number
				return PLACE_CHEVRON + math.min(DEVICE_MIN, math.ceil(device_natural.width or DEVICE_MIN))
			end :: any,
			gap = "$space.1",
			items = "center",
			FadeText {
				device_name,
				roll = true,
				id = `{ids}-device`,
				mb = LIFT,
				max_w = DEVICE_MAX,
				shrink = 1,
				fade = 16,
			},
			chevron(),
		}),
		ui.show(function(): boolean
			return unfolded() and (has_project() or not p.in_project())
		end, ui.row {
			shrink = 1,
			min_w = function(): number
				return (if has_project() then GLYPH else 0) + math.min(PROJECT_MIN, math.ceil(natural.width or PROJECT_MIN))
			end :: any,
			gap = "$space.1",
			items = "center",
			ui.show(has_project, Tile {
				size = 12,
				label = name,
				hue = function(): string?
					local pr = p.project()
					return if pr then pr.hue else nil
				end,
				src = function(): string?
					local pr = p.project()
					return if pr then pr.src else nil
				end,
				emoji = function(): string?
					local pr = p.project()
					return if pr then pr.emoji else nil
				end,
				project = function(): string?
					local pr = p.project()
					return if pr then (pr :: any).project else nil
				end,
			}),
			FadeText {
				name,
				roll = true,
				id = `{ids}-project`,
				mb = LIFT,
				min_w = function(): number
					return math.min(PROJECT_MIN, math.ceil(natural.width or PROJECT_MIN))
				end :: any,
				max_w = PROJECT_MAX,
				shrink = 1,
				fade = 16,
			},
		}),
		ui.show(function(): boolean
			return unfolded() and p.in_project()
		end, ui.row {
			shrink = 1000,
			min_w = function(): number
				return (if has_project() then PLACE_CHEVRON else 0)
					+ GLYPH
					+ (if has_checkout() then GLYPH + 2 * PLACE_CHEVRON + math.min(CHECKOUT_MIN, math.ceil(checkout_natural.width or CHECKOUT_MIN)) else 0)
					+ branch_min()
			end :: any,
			overflow = "hidden",
			gap = "$space.1",
			items = "center",
			ui.show(has_project, chevron()),
			ui.show(has_checkout, ui.row {
				shrink = 1,
				min_w = function(): number
					return GLYPH + PLACE_CHEVRON + math.min(CHECKOUT_MIN, math.ceil(checkout_natural.width or CHECKOUT_MIN))
				end :: any,
				gap = "$space.1",
				items = "center",
				ui.div { shrink = 0, color = ink, glyph(function(): string
					local c = checkout()
					return if c then c.icon else "worktree"
				end, "checkout-lead") },
				ui.show(function(): boolean
					local c = checkout()
					return c ~= nil and c.state ~= nil
				end, StatusGlyph {
					kind = function(): any
						local c = checkout()
						return (c and c.state) or "idle"
					end,
				}),
				FadeText {
					function(): string
						local c = checkout()
						return if c then c.name else ""
					end,
					literal = true,
					id = `{ids}-checkout`,
					mb = LIFT,
					max_w = CHECKOUT_MAX,
					shrink = 1,
					fade = 16,
					color = ink,
				},
				chevron(),
			}),
			-- (With no checkout to name, this says a worktree or a folder.)
			glyph(function(): string
				local kind = p.glyph()
				return if has_checkout() or kind == "cloud" then "git-branch" else kind or "folder"
			end, "branch-lead"),
			FadeText {
				p.branch,
				roll = true,
				id = `{ids}-branch`,
				mb = LIFT,
				min_w = branch_min :: any,
				max_w = BRANCH_MAX,
				shrink = 1,
				fade = 16,
			},
		}),
	}
end

-- The line as a button that opens its menu.
local function chip(menu: Dropdown.Menu, label: Message | () -> string, place: Place): Node
	return ui.button {
		label = label :: any,
		h = CHIP_H,
		px = "$zeron.space.tight",
		gap = "$zeron.space.tight",
		items = "center",
		min_w = 0,
		rounded = CHIP_RADIUS,
		text_size = "$font.size.sm",
		weight = "$font.weight.medium",
		bg = function(): string
			return if menu.open:get() then "$hover" else "#00000000"
		end,
		color = "$text.tertiary",
		hover = { bg = "$hover", color = "$text.secondary" },
		active = { bg = "$pressed", color = "$text.secondary" },
		on_click = menu.toggle,
		table.unpack(M.line(place)),
	}
end

local function never(): boolean
	return false
end

type Roomed = { folded: () -> boolean, room: (() -> number?)?, on_need: ((w: number) -> ())?, [any]: any }
-- The menu's button in the room its whole line would take, or what there is of it: that says whether the
-- device's name has a place, whatever the button shows.
local function roomed(make: (props: any) -> Node): (props: any) -> Node
	return function(given: Roomed): Node
		local ref = ui.ref()
		local need = ui.use_state(0)
		local props = table.clone(given)
		props.room = function(): number?
			return if need:get() > 0 then ref.width else nil
		end
		props.on_need = function(w: number)
			need:set(w)
		end
		return ui.row {
			ref = ref,
			w = function(): any
				local w = need:get()
				return if given.folded() or w <= 0 then "auto" else ui.raw(w, "the line's own words")
			end,
			min_w = 0,
			items = "center",
			pointer_events = "none",
			make(props),
		}
	end
end

export type PickerProps = {
	project: State<string?>?,
	projects: any,
	on_new_project: (() -> ())?,
	checkout: State<string?>?,
	device: State<string?>?,
	devices: any,
	reach: State<string?>?,
	reach_default: (() -> string?)?,
	branch: State<string?>,
	branches: any,
	branches_empty: ((query: string) -> Dropdown.Empty)?,
	work: Work?,
	folded: () -> boolean,
	on_measures: ((name: number, branch: number, device: number) -> ())?,
	room: (() -> number?)?,
	on_need: ((w: number) -> ())?,
}
local function picker(props: PickerProps): Node
	local showing = ui.use_state(false)
	local corridor = Menu.corridor()
	local project, checkout, w = props.project, props.checkout, (props.work or {}) :: any
	w = table.clone(w)
	local opened: State<boolean>? = nil
	local on_setup = w.on_setup
	if on_setup then
		w.on_setup = function()
			if opened then
				opened:set(false)
			end
			on_setup()
		end
	end
	local function in_project(): boolean
		return project == nil or project:get() ~= NO_PROJECT
	end
	local chosen_project = ui.computed(function(): Project?
		if project and props.projects and in_project() then
			local v = project:get()
			for _, p in list_of(props.projects) :: { Project } do
				if p.value == v then
					return p
				end
			end
		end
		return nil
	end)
	local chosen_device = ui.computed(function(): string?
		if props.device and props.devices then
			local v = props.device:get()
			for _, d in list_of(props.devices) :: { Device } do
				if d.value == v then
					return d.label
				end
			end
		end
		return nil
	end)
	local base = ui.computed(function(): string
		local v = props.branch:get()
		for _, item in list_of(props.branches) :: { Dropdown.Item } do
			if item.value == v then
				return item.label
			end
		end
		return v or locale.s("ds.composer.branch.no_ref")
	end)
	local function kind(): string
		if not checkout then
			return "branch"
		elseif M.on_cloud(props.device, props.devices) then
			return "cloud"
		end
		local chosen = chosen_project:get()
		if chosen and chosen.plain then
			return "plain"
		end
		return (if checkout then checkout:get() else nil) or "worktree"
	end
	local function joined(): Choice?
		if w.existing and w.worktrees then
			for _, item in w.worktrees() :: { Choice } do
				if item.value == w.existing:get() then
					return item
				end
			end
		end
		return nil
	end
	return Dropdown {
		value = props.branch,
		label = locale.t("ds.composer.branch.label") :: any,
		-- (With no checkout to choose, a branch is all there is to pick.)
		items = if checkout then {} else props.branches,
		search = if checkout then false else locale.s("ds.composer.branch.search"),
		empty = props.branches_empty,
		list_when = if checkout then never else in_project,
		width = if props.work then 360 else 280,
		on_open = function()
			if w.on_open then
				w.on_open()
			end
			-- The choice made is where the keys begin.
			ui.after(80, function()
				local el = w.rows and w.rows[if checkout then checkout:peek() or "worktree" else ""]
				if el and showing:peek() then
					pcall(function()
						el:focus()
					end)
				end
			end)
		end,
		corridor = corridor,
		head = if checkout or project or props.device
			then work_in(corridor, project, props.projects, props.on_new_project, checkout, props.device, props.devices, props.reach, props.reach_default, props.branch, props.branches, w, props.branches_empty)
			else nil,
		showing = showing,
		trigger = function(menu: Dropdown.Menu): Node
			opened = menu.open
			return chip(menu, locale.t("ds.composer.branch.label"), {
				id = "composer-place",
				device = function(): string?
					return chosen_device:get()
				end,
				project = function(): Project?
					return chosen_project:get()
				end,
				in_project = in_project,
				checkout = function(): Checkout?
					local k = kind()
					local lost = if w.lost then w.lost() else nil
					if lost then
						return { name = lost.name, icon = "worktree", gone = true }
					elseif k == "local" then
						return { name = locale.s("ds.where.main"), icon = "folder" }
					elseif k == "existing" then
						local item = joined()
						return { name = if item then item.label else locale.s("ds.where.existing"), icon = "worktree" }
					elseif k == "cloud" or k == "plain" or k == "branch" then
						return nil
					end
					local name = if w.name then w.name:get() else ""
					if name == "" and w.shown_name then
						name = w.shown_name()
					end
					return { name = if name ~= "" then locale.s("ds.where.new_named", { name = name }) else locale.s("ds.where.new"), icon = "worktree", new = true }
				end,
				branch = function(): string
					local k = kind()
					local lost = if w.lost then w.lost() else nil
					if lost then
						return lost.branch or ""
					elseif k == "local" and w.main_branch then
						return w.main_branch() or base:get()
					elseif k == "existing" then
						local item = joined()
						return (item and item.hint) or ""
					elseif k == "worktree" then
						local own = if w.own_branch then w.own_branch:get() else ""
						-- (A branch called after its worktree would only say that name twice.)
						if own == "" then
							return locale.s("ds.where.from_branch", { branch = base:get() })
						end
						return locale.s("ds.where.made_from", { branch = own, base = base:get() })
					end
					return base:get()
				end,
				device_glyph = function(): Icon.Name
					return if kind() == "cloud" then "cloud" else "monitor"
				end,
				glyph = function(): Icon.Name?
					local k = kind()
					return if k == "cloud" then "cloud" elseif k == "local" or k == "plain" then nil else "worktree"
				end,
				folded = props.folded,
				room = props.room,
				on_need = props.on_need,
				on_measures = props.on_measures,
			})
		end,
	}
end

-- A chat's own place, said again in the menu's shape. Only a Cloud chat's
-- reach can still change.
local function fixed_place(props: { fixed: () -> Fixed?, on_reach: ((reach: string) -> ())?, folded: () -> boolean, on_measures: any, room: any, on_need: any }): Node
	local fixed_state = ui.computed(props.fixed)
	local function fixed(): Fixed?
		return fixed_state:get()
	end
	local corridor = Menu.corridor()
	return Dropdown {
		value = ui.use_state(nil :: string?),
		label = locale.t("ds.composer.branch.label") :: any,
		items = {},
		search = false,
		list_when = never,
		width = 280,
		corridor = corridor,
		head = fixed_work_in(corridor, fixed, props.on_reach),
		trigger = function(menu: Dropdown.Menu): Node
			return chip(menu, function(): string
				local f = fixed()
				return locale.s("ds.composer.branch.fixed", { name = if f and f.name then f.name else "" })
			end, {
				id = "composer-place",
				device = function(): string?
					local f = fixed()
					return if f then f.device else nil
				end,
				project = function(): Project?
					local f = fixed()
					if f and f.project then
						return { value = f.project, label = f.project, hue = f.hue, src = f.src, emoji = f.emoji }
					end
					return nil
				end,
				in_project = function(): boolean
					return true
				end,
				branch = function(): string
					local f = fixed()
					return if f and f.name then f.name else locale.s("ds.composer.branch.no_ref")
				end,
				device_glyph = function(): Icon.Name
					local f = fixed()
					return if f and f.cloud then "cloud" else "monitor"
				end,
				glyph = function(): Icon.Name?
					local f = fixed()
					return if f and f.cloud then "cloud" elseif f and f.worktree then "worktree" else nil
				end,
				folded = props.folded,
				room = props.room,
				on_need = props.on_need,
				on_measures = props.on_measures,
			})
		end,
	}
end

M.Picker = roomed(picker) :: (props: PickerProps) -> Node
M.Fixed = roomed(fixed_place) :: (props: { fixed: () -> Fixed?, on_reach: ((reach: string) -> ())?, folded: () -> boolean, on_measures: any }) -> Node

return M
