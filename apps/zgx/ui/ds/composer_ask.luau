-- What an agent asks before it goes on: an approval, a question, a plan. The
-- card sits in the transcript, at the step that asked; the strip is its
-- mirror in the composer, with the same keys.
local ask_file = require("@self/ask_file")
local Button = require("@self/button")
local Dropdown = require("@self/dropdown")
local Icon = require("@self/icon")
local IconButton = require("@self/icon_button").IconButton
local FadeText = require("@self/fade_text")
local Kbd = require("@self/kbd")
local Markdown = require("@self/markdown")
local SelectionMenu = require("@self/selection_menu")
local ToolDetail = require("@self/tool_detail")
local control = require("@self/control")
local locale = require("@self/locale")

local M = {}

-- How long an approval stands, and typing rests, before Enter can allow it.
M.ENTER_SETTLES = 700

export type Option = { value: string, label: string, detail: string? }
export type Question = {
	header: string?,
	text: string,
	options: { Option },
	multi: boolean?,
	page: number?,
	pages: number?,
}
export type Approval = {
	title: string,
	command: string?,
	cwd: string?,
	detail: string?,
	plan: string?,
	-- What "always" would cover, in the agent's words. None: it isn't offered.
	scope: string?,
}
export type Ask = {
	request: string,
	-- Whose it is: two chats can ask the same thing, by the same request's name.
	chat: string?,
	kind: string?,
	tool: string?,
	-- The edit it would allow, for its lines.
	change: { chat: string, id: string, execution_key: string? }?,
	approval: Approval?,
	question: Question?,
}

-- An open ask and what can be done about it, for a transcript's card.
export type View = {
	ask: () -> Ask?,
	chosen: State<{ [string]: boolean }>,
	-- Words typed in the composer, which answer a question too.
	typed: () -> boolean,
	on_pick: (value: string) -> (),
	on_submit: () -> (),
	on_back: () -> (),
	on_close: () -> (),
	-- (With the ask drawn: that one is answered, whatever is open by then.)
	on_approve: (scope: "once" | "always", drawn: any?) -> (),
	on_deny: (drawn: any?) -> (),
	-- The chat's access mode, which an approved plan is carried out in.
	access: (() -> string?)?,
	access_auto: (() -> boolean)?,
	on_access: ((mode: string) -> ())?,
	keys: (() -> boolean)?,
	allows: (() -> boolean)?,
	-- Where Esc says no: also with the keys in the transcript.
	escapes: (() -> boolean)?,
}

export type StripProps = {
	question: Question?,
	approval: Approval?,
	picked: () -> number,
	can_answer: () -> boolean,
	on_answer: () -> (),
	on_back: (() -> ())?,
	on_close: (() -> ())?,
	on_approve: ((scope: "once" | "always") -> ())?,
	on_deny: (() -> ())?,
	-- Given the question whether a yes may be said here: all that is asked can be read, in the
	-- strip or in its card. A press that may not brings the card into sight.
	gate: { may: (() -> boolean)? }?,
	on_show: (() -> ())?,
	-- Whether the box has the keys: for Enter and Esc, and for a yes from Enter.
	keys: (() -> boolean)?,
	allows: (() -> boolean)?,
}

-- Whose ask it is, and which.
function M.whose(a: any): string
	return `{a.chat or ""}:{a.request or ""}`
end

-- Whether a line of text says all there is: no line break folded into a space, nothing that hides
-- or turns round what stands beside it.
function M.plain(text: string): boolean
	if string.find(text, "%c") then
		return false
	end
	for _, c in utf8.codes(text) do
		if (c >= 0x200B and c <= 0x200F) or (c >= 0x2028 and c <= 0x202E) or (c >= 0x2060 and c <= 0x206F) or c == 0x061C or c == 0xFEFF then
			return false
		end
	end
	return true
end

-- The cards in sight, by their ask: the row of answers, right under what is asked.
type Shown = { on: boolean, el: Element, unread: () -> boolean }
local cards: { [string]: Shown } = {}

-- Whether what is asked can be read in its card, above `below` (the box floats over the transcript's end).
function M.card_in_sight(a: any, below: Element?): boolean
	local c = cards[M.whose(a)]
	if not c or not c.on or not c.el.y or not c.el.height or not below or not below.y then
		return false
	end
	return c.el.y + c.el.height <= below.y + 1
end

-- Brings an ask's card into sight: the end of the transcript, and the card itself if it stands higher.
function M.show_card(a: any, latest: (() -> ())?, below: Element?)
	if latest then
		latest()
	end
	ui.after(60, function()
		local c = cards[M.whose(a)]
		if c and not M.card_in_sight(a, below) then
			c.el:scroll_into_view { block = "center" }
		end
	end)
end

function M.title(a: Approval): string
	return if a.plan then locale.s("ds.composer_ask.plan_ready") else a.title
end

-- How a message is sent, which is also how a yes is said: "enter", or "mod_enter" where Enter breaks the line.
M.sends_with = nil :: State<string>?
function M.enter_key(): string
	return if M.sends_with and M.sends_with:peek() == "mod_enter" then "cmd+enter" else "enter"
end

-- A key, said only while pressing it would do that. (A press on the button that holds it mustn't take the keys from the box:
-- the cap would go, and the button move from under the pointer before the click lands.)
local function cap(named: string, works: (() -> boolean)?, tone: any): Node
	local keys = if named == "enter" then M.enter_key() else named
	return if works then ui.show(works, Kbd { keys = keys, tone = tone }) else Kbd { keys = keys, tone = tone }
end

-- A key and what it does, quiet enough for a strip or a line of text.
function M.KeyButton(props: { keys: string, works: (() -> boolean)?, label: any, on_click: () -> (), disabled: (() -> boolean)? }): Node
	return ui.button {
		focus_on_press = false,
		h = "$zeron.size.button_sm",
		px = "$space.1",
		gap = "$space.1",
		shrink = 0,
		items = "center",
		rounded = "$radius.sm",
		bg = "#00000000",
		color = "$text.secondary",
		text_size = "$font.size.sm",
		cursor = "pointer",
		selectable = false,
		disabled = props.disabled,
		label = props.label,
		hover = { bg = "$hover", color = "$text.primary" },
		active = { bg = "$pressed", color = "$text.primary" },
		focus = control.ring,
		on_click = props.on_click,
		cap(props.keys, props.works, "quiet"),
		ui.text { props.label },
	}
end

local function dot(size: number): Node
	return ui.div { w = size, h = size, shrink = 0, rounded = "$radius.full", bg = "$zeron.status.approval", aria_hidden = true }
end

local function last_page(q: Question): boolean
	return not q.pages or (q.page or 1) >= q.pages
end

function M.Strip(props: StripProps): Node
	local strip = ui.ref()
	local row: { [any]: any } = {
		ref = strip,
		w_full = true,
		mb = "$space.1",
		h = "$zeron.size.row",
		pl = "$space.2",
		pr = "$space.1",
		gap = "$space.2",
		items = "center",
		overflow = "hidden",
		rounded = "$radius.md",
		bg = "$zeron.ask.wash",
		role = "group",
		selectable = false,
		dot(6),
	}
	local function say(text: string)
		row.label = text
		table.insert(row, ui.text {
			text,
			literal = true,
			shrink = 0,
			text_size = "$font.size.sm",
			weight = "$font.weight.medium",
			color = "$text.primary",
		})
	end
	local q, a = props.question, props.approval
	if q then
		say(q.header or locale.s("ds.composer_ask.question"))
		table.insert(row, FadeText {
			function(): string
				local n = props.picked()
				local parts = {}
				if q.pages and q.pages > 1 then
					table.insert(parts, locale.s("ds.composer_ask.page", { page = q.page or 1, pages = q.pages }))
				end
				if n > 0 then
					table.insert(parts, locale.s("ds.composer_ask.picked", { n = n }))
				end
				return if #parts > 0 then table.concat(parts, " · ") else (string.gsub(q.text, "%s+", " "))
			end,
			literal = true,
			grow = 1,
			basis = 0,
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		})
		table.insert(row, M.KeyButton {
			keys = "enter",
			works = props.keys,
			label = locale.t(if last_page(q) then "ds.composer.submit" else "ds.composer.next"),
			disabled = function(): boolean
				return not props.can_answer()
			end,
			on_click = props.on_answer,
		})
		local back = (q.page or 1) > 1
		table.insert(row, M.KeyButton {
			keys = "escape",
			works = props.keys,
			label = locale.t(if back then "ds.composer.back" else "common.close"),
			on_click = function()
				local go = if back then props.on_back else props.on_close
				if go then
					go()
				end
			end,
		})
	elseif a then
		say(M.title(a))
		local name, folder = ask_file(a)
		local fits: { now: (() -> boolean)? } = {}
		local whole = a.plan == nil and (a.command == nil or a.detail == nil) and M.plain(a.command or a.detail or "")
		local settles = 0
		local function may(): boolean
			if ui.now() < settles then
				return false
			elseif whole and fits.now and fits.now() then
				return true
			end
			settles = ui.now() + M.ENTER_SETTLES
			if M.card_in_sight(a, strip:peek()) then
				return not cards[M.whose(a)].unread()
			end
			M.show_card(a, props.on_show, strip:peek())
			return false
		end
		if props.gate then
			props.gate.may = may
		end
		if name then
			table.insert(row, ui.text { name, literal = true, truncate = true, min_w = 0, shrink = 1, font = "$font.mono", text_size = "$font.size.sm", color = "$text.primary" })
		end
		table.insert(row, FadeText {
			if name then folder or "" else (string.gsub(a.command or a.detail or "", "%s+", " ")),
			literal = true,
			fits = fits,
			grow = 1,
			basis = 0,
			font = if a.command or name then "$font.mono" else nil,
			text_size = "$font.size.sm",
			color = "$text.secondary",
		})
		table.insert(row, M.KeyButton {
			keys = "enter",
			works = props.allows,
			label = locale.t(if a.plan then "ds.composer_ask.approve" else "ds.composer.allow"),
			on_click = function()
				if props.on_approve and may() then
					props.on_approve("once")
				end
			end,
		})
		table.insert(row, M.KeyButton {
			keys = "escape",
			works = props.allows,
			label = locale.t(if a.plan then "ds.composer_ask.keep_planning" else "ds.composer.deny"),
			on_click = function()
				if props.on_deny then
					props.on_deny()
				end
			end,
		})
	end
	return ui.row(row)
end

local function needs_you(): Node
	return ui.row {
		h = 20,
		px = "$zeron.space.tight",
		gap = "$space.1",
		shrink = 0,
		items = "center",
		rounded = "$radius.sm",
		bg = "$zeron.ask.wash",
		color = "$zeron.status.approval",
		text_size = "$font.size.sm",
		weight = "$font.weight.medium",
		dot(6),
		ui.text { locale.t("ds.composer_ask.needs_you") },
	}
end

local function head(icon: Icon.Name, title: string, ...: Node?): Node
	local row: { [any]: any } = {
		w_full = true,
		min_h = "$zeron.size.row",
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		ui.div { shrink = 0, color = "$zeron.status.approval", Icon { name = icon, size = 16 } },
		ui.text {
			title,
			literal = true,
			shrink = 0,
			max_w = "60%",
			truncate = true,
			text_size = "$font.size.md",
			line_height = "$font.line.md",
			weight = "$font.weight.semibold",
			color = "$text.primary",
		},
		needs_you(),
	}
	for _, node in { ... } do
		table.insert(row, node)
	end
	return ui.row(row)
end

local function well(inside: Node, tall: number): Node
	return ui.div {
		w_full = true,
		px = "$space.2",
		ui.div {
			w_full = true,
			min_h = 32,
			max_h = ui.raw(tall, "then it scrolls"),
			overflow = "hidden",
			rounded = "$radius.md",
			border = 1,
			border_color = "$border",
			bg = "$surface.sunken",
			inside,
		},
	}
end

local function words(text: string, ink: string?): Node
	return ui.text {
		text,
		literal = true,
		wrap = true,
		w_full = true,
		px = "$space.2",
		text_size = "$font.size.md",
		line_height = "$font.line.md",
		color = ink or "$text.primary",
	}
end

local function hint(key: string): Node
	return ui.text {
		locale.t(key),
		wrap = true,
		px = "$space.2",
		text_size = "$font.size.sm",
		line_height = "$font.line.sm",
		color = "$text.tertiary",
	}
end

local function actions(...: Node?): Node
	local row: { [any]: any } = { w_full = true, px = "$space.2", pt = "$space.1", gap = "$space.2", items = "center", flex_wrap = true }
	for _, node in { ... } do
		table.insert(row, node)
	end
	return ui.row(row)
end

-- The access modes to pick from. Auto only where the agent has it, or it is chosen.
function M.access_items(auto: boolean, chosen: string?): { Dropdown.Item }
	local function item(value: string, icon: Icon.Name): Dropdown.Item
		return { value = value, icon = icon, label = locale.s(`ds.composer.access.{value}`) }
	end
	local items = { item("supervised", "access-supervised"), item("edits", "access-edits") }
	if auto or chosen == "auto" then
		local it = item("auto", "shield-check")
		if not auto then
			it.disabled, it.label = true, locale.s("ds.composer.access.auto_unavailable")
		end
		table.insert(items, it)
	end
	table.insert(items, item("full", "access-full"))
	return items
end

local AccessAfter = ui.component(function(props: { view: View }): Node
	local view = props.view
	local mode = ui.use_state((view.access :: () -> string?)())
	ui.effect(function()
		mode:set((view.access :: () -> string?)())
	end)
	return Dropdown {
		value = mode,
		items = function(): { Dropdown.Item }
			return M.access_items(view.access_auto ~= nil and view.access_auto(), mode:get())
		end,
		on_choose = function(value: string)
			if view.on_access then
				view.on_access(value)
			end
		end,
		tone = "chip",
		search = false,
		width = 220,
		label = locale.t("ds.composer_ask.then_access") :: any,
		trail = Icon { name = "alt-arrow-down", size = 12 },
		placement = { side = "top", align = "end", offset = 6 },
	}
end)

local PLAN_TALL, COMMAND_TALL, DIFF_TALL = 248, 200, 340
-- A plan longer than the engine keeps (16 KB) ends there, in "…".
local PLAN_KEPT = 16 * 1024 - 8

local function approval_card(a: Approval, view: View, tool: (() -> any)?): { Node }
	-- A command taller than its well isn't read before its end was in sight: the first yes goes there.
	local command, at, ended = ui.ref(), ui.use_state(0), 0
	local function unread(): boolean
		local below = (command.height or 0) - COMMAND_TALL
		if below > 1 and at:peek() < below - 8 and ended == 0 then
			at:set(below)
			ended = ui.now() + M.ENTER_SETTLES
			return true
		end
		return ui.now() < ended
	end
	local t = if tool then tool() else nil
	local asked = view.ask()
	local wanted = if asked and asked.change then table.clone(asked.change) :: any else nil
	if wanted then
		wanted.waiting = true
	end
	local fetched = ToolDetail.change_of(function(): any
		return wanted
	end)
	local given = if t and type(t.diff) == "table" then t.diff else nil
	local function diff(): any
		return given or fetched()
	end
	-- Its lines say what is asked better than the sentence does; until they come, and where they don't, it stands.
	local function changed_path(): string
		local d = diff()
		local path = if d and type(d.path) == "string" then d.path else ""
		return string.match(path, "([^/\\]+[/\\][^/\\]+[/\\][^/\\]+)$") or path
	end
	local short = a.detail ~= nil and #a.detail <= 64
	local out: { Node } = {
		head(
			if a.plan then "map-arrow-right" elseif given or wanted then "pen" elseif a.command then "terminal" else "shield-check",
			M.title(a),
			ui.div { grow = 1 },
			if a.detail and a.command and short
				then ui.text { a.detail, literal = true, truncate = true, min_w = 0, shrink = 1, text_size = "$font.size.sm", color = "$text.tertiary" }
				else nil,
			ui.show(function(): boolean
				return not a.command and changed_path() ~= ""
			end, function(): Node
				return ui.text { changed_path, literal = true, truncate = true, min_w = 0, shrink = 1, font = "$font.mono", text_size = "$font.size.sm", color = "$text.tertiary" }
			end)
		),
	}
	if a.plan then
		table.insert(out, well(ui.scroll {
			w_full = true,
			max_h = ui.raw(PLAN_TALL, "then it scrolls"),
			overscroll = "contain",
			ui.div { w_full = true, px = "$space.3", py = "$space.2", Markdown { text = a.plan, small = true } },
		}, PLAN_TALL))
		if #a.plan >= PLAN_KEPT and string.sub(a.plan, -#"…") == "…" then
			table.insert(out, words(locale.s("ds.composer_ask.plan_cut"), "$warning"))
		end
	else
		if a.detail and not (a.command and short) then
			table.insert(out, ui.show(function(): boolean
				return diff() == nil
			end, words(a.detail, "$text.secondary")))
		end
		if a.command then
			table.insert(out, well(ui.scroll {
				w_full = true,
				max_h = ui.raw(COMMAND_TALL, "then it scrolls"),
				overscroll = "contain",
				offset = at,
				fade = { 12, 24 },
				fade_overflow = true,
				SelectionMenu {
					w_full = true,
					ui.row {
						ref = command,
						w_full = true,
						px = "$space.3",
						py = "$zeron.space.tight",
						gap = "$space.2",
						items = "start",
						ui.text {
							"$",
							literal = true,
							shrink = 0,
							selectable = false,
							font = "$font.mono",
							text_size = "$font.size.sm",
							line_height = "$font.line.md",
							color = "$text.tertiary",
						},
						ToolDetail.highlighted_node(a.command, "shell", { wrap = true, line_height = "$font.line.md", color = "$text.primary" }),
					},
				},
			}, COMMAND_TALL))
		end
		table.insert(out, ui.show(function(): boolean
			return diff() ~= nil
		end, function(): Node
			return well(ui.scroll {
				class = "ask-diff",
				w_full = true,
				max_h = ui.raw(DIFF_TALL, "then it scrolls"),
				overscroll = "contain",
				ToolDetail.diff_view(diff(), true, true),
			}, DIFF_TALL)
		end))
	end
	local key = if asked then M.whose(asked) else ""
	local row: any = actions(
		Button {
			ui.text { locale.t(if a.plan then "ds.composer_ask.approve_plan" else "ds.composer.allow") },
			cap("enter", view.allows, "inherit"),
			label = locale.t(if a.plan then "ds.composer_ask.approve_plan" else "ds.composer.allow"),
			focus_on_press = false,
			on_click = function()
				if not unread() then
					view.on_approve("once", asked)
				end
			end,
		},
		Button {
			ui.text { locale.t(if a.plan then "ds.composer_ask.keep_planning" else "ds.composer.deny") },
			cap("escape", view.escapes or view.allows, "inherit"),
			label = locale.t(if a.plan then "ds.composer_ask.keep_planning" else "ds.composer.deny"),
			tone = "secondary",
			focus_on_press = false,
			on_click = function()
				view.on_deny(asked)
			end,
		},
		if a.scope then ui.div { grow = 1 } else nil,
		if a.scope
			then Button {
				locale.t("ds.composer_ask.always_allow", { scope = a.scope }),
				tone = "ghost",
				on_click = function()
					if not unread() then
						view.on_approve("always", asked)
					end
				end,
			}
			else nil,
		if a.plan and view.access then ui.div { grow = 1 } else nil,
		if a.plan and view.access
			then ui.row {
				gap = "$space.1",
				items = "center",
				ui.text { locale.t("ds.composer_ask.then"), text_size = "$font.size.sm", color = "$text.tertiary" },
				AccessAfter { view = view },
			}
			else nil
	)
	local mine: Shown? = nil
	table.insert(out, ui.div {
		w_full = true,
		on_visible = function(on: boolean, el: Element)
			mine = { on = on, el = el, unread = unread }
			cards[key] = mine :: any
		end,
		row,
	})
	ui.on_cleanup(function()
		if cards[key] == mine then
			cards[key] = nil :: any
		end
	end)
	table.insert(out, hint(if a.plan then "ds.composer_ask.instead_plan" else "ds.composer_ask.instead"))
	return out
end

local function option(q: Question, i: number, o: Option, view: View): Node
	local function on(): boolean
		return view.chosen:get()[o.value] == true
	end
	local function pick()
		view.on_pick(o.value)
	end
	return ui.row {
		w_full = true,
		min_h = "$zeron.size.row",
		pl = "$space.1",
		pr = "$space.2",
		py = ui.raw(3, "a 28 row with a 20 key in it"),
		gap = "$space.2",
		items = "center",
		rounded = "$radius.md",
		role = if q.multi then "checkbox" else "radio",
		checked = on,
		label = o.label,
		focusable = true,
		cursor = "pointer",
		bg = "$surface.sunken",
		border = 1,
		border_color = function(): string
			return if on() then "$accent" else "$border"
		end,
		hover = { bg = "$hover" },
		active = { bg = "$pressed" },
		focus = control.ring,
		on_click = pick,
		on_key = function(e)
			if e.key == " " or e.key == "Space" then
				pick()
				return true
			end
			return false
		end,
		if i <= 9
			then ui.div {
				w = 20,
				h = 20,
				shrink = 0,
				items = "center",
				justify = "center",
				rounded = "$radius.sm",
				bg = function(): string
					return if on() then "$zeron.accent.fill" else "$hover"
				end,
				ui.text {
					tostring(i),
					text_size = "$font.size.xs",
					weight = "$font.weight.medium",
					tabular = true,
					color = function(): string
						return if on() then "$zeron.accent.mark" else "$text.secondary"
					end,
				},
			}
			else ui.div { w = 20, shrink = 0 },
		if q.multi
			then ui.div {
				w = 16,
				h = 16,
				shrink = 0,
				items = "center",
				justify = "center",
				rounded = "$radius.sm",
				border = 1,
				border_color = function(): string
					return if on() then "$zeron.accent.fill" else "$border.strong"
				end,
				bg = function(): string
					return if on() then "$zeron.accent.fill" else "#00000000"
				end,
				color = "$zeron.accent.mark",
				ui.show(on, Icon { name = "check", size = 12 }),
			}
			else nil,
		ui.text {
			o.label,
			literal = true,
			wrap = true,
			grow = 1,
			min_w = 0,
			text_size = "$font.size.md",
			line_height = "$font.line.md",
			color = "$text.primary",
		},
		if o.detail
			then ui.text { o.detail, literal = true, truncate = true, shrink = 1, min_w = 0, text_size = "$font.size.sm", color = "$text.tertiary" }
			else nil,
		if q.multi then nil else ui.show(on, ui.div { shrink = 0, color = "$accent", Icon { name = "check", size = 16 } }),
	}
end

local function question_card(q: Question, view: View): { Node }
	local function answerable(): boolean
		return next(view.chosen:get()) ~= nil or view.typed()
	end
	local rows: { [any]: any } = {
		w_full = true,
		px = "$space.1",
		gap = "$space.1",
		role = if q.multi then "group" else "radiogroup",
		label = q.text,
	}
	for i, o in q.options do
		table.insert(rows, option(q, i, o, view))
	end
	local back = (q.page or 1) > 1
	return {
		head(
			"chat-round-line",
			q.header or locale.s("ds.composer_ask.question"),
			ui.div { grow = 1 },
			if q.pages and q.pages > 1
				then ui.text {
					locale.t("ds.composer_ask.page", { page = q.page or 1, pages = q.pages }),
					shrink = 0,
					tabular = true,
					text_size = "$font.size.sm",
					color = "$text.tertiary",
				}
				else nil,
			IconButton {
				icon = "close",
				size = "sm",
				tone = "quiet",
				label = locale.t("ds.composer_ask.close"),
				on_click = view.on_close,
			}
		),
		words(q.text),
		ui.column(rows),
		hint(if q.multi then "ds.composer_ask.own_words_multi" else "ds.composer_ask.own_words"),
		actions(
			ui.div { grow = 1 },
			if back then Button { ui.text { locale.t("ds.composer.back") }, cap("escape", view.keys, "inherit"), label = locale.t("ds.composer.back"), tone = "ghost", focus_on_press = false, on_click = view.on_back } else nil,
			Button {
				ui.text { locale.t(if last_page(q) then "ds.composer.submit" else "ds.composer.next") },
				cap("enter", view.keys, "inherit"),
				label = locale.t(if last_page(q) then "ds.composer.submit" else "ds.composer.next"),
				focus_on_press = false,
				disabled = function(): boolean
					return not answerable()
				end,
				on_click = view.on_submit,
			}
		),
	}
end

-- What an ask is, for a view that rebuilds only when it changes.
function M.key(a: Ask?): string?
	if not a then
		return nil
	end
	return `{M.whose(a)}:{if a.question then a.question.page or 1 else 0}`
end

M.Card = ui.component(function(props: { view: View, tool: (() -> any)? }): Node
	local view = props.view
	return ui.presence(function(): string?
		return M.key(view.ask())
	end, function(_key: string): Node
		local a = view.ask()
		if not a then
			return ui.div {}
		end
		local box: { [any]: any } = {
			class = "ask-card",
			w_full = true,
			relative = true,
			overflow = "hidden",
			py = "$space.1",
			gap = "$space.1",
			rounded = "$radius.xl",
			border = 1,
			border_color = "$zeron.ask.edge",
			bg = "$surface.raised",
			role = "group",
			label = if a.approval then M.title(a.approval) else (a.question :: Question).text,
			ui.div { absolute = true, left = 0, right = 0, top = 0, bottom = 0, pointer_events = "none", bg = "$zeron.ask.wash" },
		}
		for _, node in if a.approval then approval_card(a.approval, view, props.tool) else question_card(a.question :: Question, view) do
			table.insert(box, node)
		end
		return ui.column(box)
	end, {
		w_full = true,
		enter = { opacity = { 0, 1 }, duration = 160, ease = "outCubic" },
	})
end)

return M
