local Icon = require("@self/icon")
local FadeText = require("@self/fade_text")
local Mark = require("@self/mark")
local control = require("@self/control")
local locale = require("@self/locale")
local motion = require("@self/motion")
local status = require("@self/status")
local tree_line = require("@self/tree_line")

local M = {}

export type Standing = "working" | "connecting" | "waiting" | "input" | "approval" | "failed" | "stopped" | "done" | "gone"
export type Row = {
	id: string,
	title: string,
	agent: Mark.Name?,
	state: Standing,
	detail: string?,
	wordless: boolean?,
	chat: string?,
	-- Running since then (seconds), or how long it took.
	since: number?,
	took: number?,
}
export type Props = {
	key: string,
	hook: string?,
	class: string?,
	said: () -> string,
	note: (() -> string?)?,
	rows: () -> { Row },
	on_open: ((chat: string, title: string) -> ())?,
}

local T = tree_line.TREE
local ROW, HEADER, GLYPH = T.row, T.header, T.glyph
local FOLDED = ui.state("delegation_folded", {} :: { [string]: boolean })
local FOLD = 200
local ENTER: any = { opacity = { 0, 1 }, y = { -6, 0 }, duration = 360, ease = "outExpo" }

local WORDS: { [string]: { key: string, ink: string } } = {
	approval = { key = "ds.transcript.delegated.needs_approval", ink = "$zeron.status.approval" },
	input = { key = "ds.transcript.delegated.asks", ink = "$zeron.status.input" },
	failed = { key = "ds.transcript.delegated.failed", ink = "$zeron.status.failed" },
	stopped = { key = "ds.transcript.delegated.stopped", ink = "$text.tertiary" },
}

local function marked(r: Row): string
	local s = r.state
	if s == "working" or s == "waiting" or s == "connecting" then
		return "working"
	elseif s == "input" or s == "approval" or s == "failed" then
		return s
	elseif s == "stopped" then
		return "stopped"
	end
	return if r.agent or s ~= "done" then `by:{r.agent or ""}` else "done"
end

-- What a subagent does now, in the words of the steps themselves: the host says it in English.
local DOING: { [string]: string } = {
	Running = "ds.activity.going.exec",
	Using = "ds.activity.going.used",
	Reading = "ds.activity.going.read",
	Editing = "ds.activity.going.edit",
	Writing = "ds.activity.going.write",
	Searching = "ds.activity.going.search",
	Listing = "ds.activity.going.glob",
	Fetching = "ds.activity.going.web",
}
function M.doing(said: string?): string?
	local verb, rest = string.match(said or "", "^(%a+) (.+)$")
	local key = if verb then DOING[verb] else nil
	return if key then `{locale.s(key)} {rest}` else said
end

local function clock(secs: number): string
	local s = math.max(0, math.floor(secs))
	return if s >= 3600 then string.format("%d:%02d:%02d", s // 3600, s // 60 % 60, s % 60) else string.format("%d:%02d", s // 60, s % 60)
end

local function mark(now: () -> Row): Node
	return ui.div {
		relative = true,
		w = GLYPH,
		h = GLYPH,
		shrink = 0,
		ui.presence(function(): string
			return marked(now())
		end, function(kind: string): Node
			local inside: Node
			if kind == "stopped" then
				inside = ui.div { color = "$text.tertiary", Icon { name = "close-circle", size = GLYPH } }
			elseif string.sub(kind, 1, 3) == "by:" then
				local name = string.sub(kind, 4)
				inside = ui.div {
					color = "$text.secondary",
					if name ~= "" then Mark { name = name :: any, size = GLYPH, bare = true } else Icon { name = "side-chat", size = GLYPH },
				}
			else
				inside = status.StatusIcon { kind = kind :: any, size = GLYPH }
			end
			return ui.div { absolute = true, left = 0, top = 0, w = GLYPH, h = GLYPH, items = "center", justify = "center", inside }
		end, {
			enter = motion.transition { opacity = { 0, 1 }, scale = { 0.7, 1 }, duration = motion.BASE, ease = "outCubic" },
			exit = motion.transition { opacity = 0, scale = 0.7, duration = motion.FADE, ease = "outCubic" },
		}),
	}
end

local function row(now: () -> Row, on_open: ((chat: string, title: string) -> ())?, seconds: () -> number): Node
	local r = now()
	local opens = r.chat ~= nil and on_open ~= nil
	local inside: { [any]: any } = {
		w_full = true,
		min_w = 0,
		h = ROW,
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		rounded = "$radius.md",
		bg = "#00000000",
		overflow = "hidden",
		selectable = false,
		mark(now),
		FadeText {
			function(): string
				return now().title
			end,
			literal = true,
			shrink = 1,
			min_w = 48,
			text_size = "$font.size.md",
			color = function(): string
				local s = now().state
				return if s == "stopped" or s == "gone" then "$text.secondary" else "$text.primary"
			end,
		},
		ui.show(
			function(): boolean
				return WORDS[now().state] ~= nil and not now().wordless
			end,
			ui.text {
				function(): string
					local word = WORDS[now().state]
					return if word then locale.s(word.key) else ""
				end,
				shrink = 0,
				text_size = "$font.size.sm",
				color = function(): string
					local word = WORDS[now().state]
					return if word then word.ink else "$text.tertiary"
				end,
			}
		),
		ui.show(
			function(): boolean
				return now().detail ~= nil
			end,
			FadeText {
				function(): string
					return now().detail or ""
				end,
				literal = true,
				grow = 1,
				basis = 0,
				min_w = ui.raw(64, "a word or two of it, beside the longest name"),
				font = "$font.mono",
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			},
			ui.div { grow = 1 }
		),
		ui.show(
			function(): boolean
				return now().since ~= nil or now().took ~= nil
			end,
			ui.text {
				function(): string
					local r = now()
					return if r.since then clock(seconds() - r.since) else locale.elapsed(r.took or 0)
				end,
				class = "delegated-time",
				shrink = 0,
				tabular = true,
				font = "$font.mono",
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			}
		),
	}
	if opens then
		inside.label = function(): string
			return locale.s("ds.transcript.delegated.open_chat", { title = now().title })
		end
		inside.hover = { bg = "$hover" }
		inside.active = { bg = "$pressed" }
		inside.focus = control.ring
		inside.cursor = "pointer"
		inside.on_click = function()
			local n = now()
			if n.chat and on_open then
				on_open(n.chat, n.title)
			end
		end
	end
	return if opens then ui.button(inside) else ui.row(inside)
end

M.Delegation = ui.component(function(props: Props): Node
	local key = props.key
	local rows = ui.computed(props.rows)
	local count = ui.computed(function(): number
		return #rows:get()
	end)
	local open = ui.computed(function(): boolean
		return FOLDED:get()[key] ~= true
	end)
	local mounted = ui.use_state(open:peek())
	local folding: (() -> ())? = nil
	ui.effect(function()
		local on = open:get()
		if folding then
			folding()
			folding = nil
		end
		if on then
			mounted:set(true)
		elseif mounted:peek() then
			folding = ui.after(FOLD, function()
				folding = nil
				mounted:set(false)
			end)
		end
	end)
	-- One clock for the rows still going, stopped while none is or they are out of sight.
	local seconds = ui.use_state(ui.now() / 1000)
	local seen = ui.use_state(true)
	ui.effect(function()
		local going = false
		for _, r in rows:get() do
			going = going or r.since ~= nil
		end
		if not going or not seen:get() or not open:get() then
			return nil
		end
		seconds:set(ui.now() / 1000)
		return ui.every(1000, function()
			seconds:set(ui.now() / 1000)
		end)
	end)
	local function line(): string
		local note = if props.note then props.note() else nil
		return if note then `{props.said()} · {note}` else props.said()
	end
	return ui.column {
		hook = props.hook,
		class = props.class,
		on_visible = function(visible: boolean)
			seen:set(visible)
		end,
		w_full = true,
		p = ui.raw(3, "four from the outer edge, its hairline counted"),
		rounded = "$radius.xl",
		border = 1,
		border_color = "$border",
		bg = "$surface.raised",
		ui.button {
			label = line,
			expanded = open,
			selectable = false,
			h = HEADER,
			px = "$space.2",
			gap = "$space.2",
			w_full = true,
			items = "center",
			rounded = "$radius.md",
			bg = "#00000000",
			color = "$text.primary",
			hover = { bg = "$hover" },
			active = { bg = "$pressed" },
			focus = control.ring,
			cursor = "pointer",
			on_click = function()
				local all = table.clone(FOLDED:peek())
				all[key] = if open:peek() then true else nil
				FOLDED:set(all)
			end,
			on_press = function() end,
			on_release = function() end,
			Icon { name = "side-chat", size = GLYPH, color = "$text.tertiary" },
			FadeText { line, roll = true, glide = false, grow = 1, text_size = "$font.size.md" },
			ui.div { shrink = 0, color = "$text.tertiary", Icon { name = function(): Icon.Name
				return if open:get() then "alt-arrow-down" else "alt-arrow-right"
			end, size = 14 } },
		},
		ui.column {
			w_full = true,
			overflow = "hidden",
			layout = "height",
			layout_clip = true,
			layout_duration = FOLD,
			layout_ease = "outQuart",
			max_h = function(): number
				return if open:get() then 1e6 else 0
			end,
			ui.show(
				mounted,
				ui.column {
					w_full = true,
					ui.each(rows, function(r: Row, i: number): Node
						local function now(): Row
							return rows:get()[i] or r
						end
						return row(now, props.on_open, function(): number
							return seconds:get()
						end)
					end, {
						key = function(r: Row): string
							return `{r.id}:{r.chat or ""}`
						end,
						enter = motion.transition(ENTER),
					}),
				}
			),
		},
	}
end)

return M
