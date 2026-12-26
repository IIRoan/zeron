-- The ends of an agent's turn: whose it is over it; what it changed, what
-- can be done with it and how it broke off under it.
local Button = require("@self/button")
local Icon = require("@self/icon")
local IconButton = require("@self/icon_button").IconButton
local Mark = require("@self/mark")
local MenuAt = require("@self/menu_at")
local control = require("@self/control")
local locale = require("@self/locale")

local M = {}

export type Agent = { name: string, mark: Mark.Name? }
export type Changed = { files: number, added: number, removed: number }
export type Said = {
	copy: string?,
	at: string?,
	model: string?,
	worked: number?,
	changed: Changed?,
	stopped: boolean?,
	tools: { any }?,
}
-- Each is offered only where it's given.
export type Actions = {
	agent: (() -> Agent?)?,
	hints: (() -> { { keys: string, label: string } })?,
	-- The access mode the chat runs in, said beside the last turn's time.
	access: (() -> string?)?,
	on_review: ((message: string) -> ())?,
	can_review: (() -> boolean)?,
	review_keys: string?,
	-- Sends the prompt before this reply again, as a new turn.
	on_again: ((message: string) -> ())?,
	on_fork: ((message: string, last: boolean) -> ())?,
	-- Whether a fork can end at a reply that isn't the last.
	forks_anywhere: boolean?,
	more: ((message: string) -> { MenuAt.Entry })?,
	on_account: (() -> ())?,
}

-- The agent before a switch further down, or after the last one above.
-- Nil: the chat has none, so it's the chat's own.
local LOOK = 200
function M.before_switch(messages: any, at: number): Agent?
	if not messages:index_of("role", "switch") then
		return nil
	end
	for i = at - 1, math.max(1, at - LOOK), -1 do
		local m = messages:at(i)
		if m and m.role == "switch" then
			return { name = m.to or "", mark = m.to_mark }
		end
	end
	for i = at + 1, math.min(messages:len(), at + LOOK) do
		local m = messages:at(i)
		if m and m.role == "switch" then
			return { name = m.from or "", mark = m.from_mark }
		end
	end
	return nil
end

function M.Head(props: { agent: () -> Agent?, model: () -> string? }): Node
	local agent = ui.computed(props.agent)
	return ui.row {
		class = "turn-head",
		w_full = true,
		h = "$zeron.size.row",
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		selectable = false,
		ui.presence(function(): string?
			local a = agent:get()
			return if a then a.mark or "" else nil
		end, function(mark: string): Node
			return ui.div {
				w = 16,
				h = 16,
				items = "center",
				justify = "center",
				aria_hidden = true,
				if mark ~= "" then Mark { name = mark :: any, size = 16, bare = true } else Icon { name = "bot", size = 16 },
			}
		end, { shrink = 0 }),
		ui.text {
			function(): string
				local a = agent:get()
				return if a then a.name else ""
			end,
			literal = true,
			shrink = 0,
			text_size = "$font.size.md",
			weight = "$font.weight.semibold",
			color = "$text.primary",
		},
		ui.text {
			function(): string
				return props.model() or ""
			end,
			literal = true,
			truncate = true,
			min_w = 0,
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		},
	}
end

local COPIED = ui.state("transcript_copied", {} :: { [string]: boolean })
local undo: { [string]: () -> () } = {}
function M.Copy(props: { key: string, text: () -> string? }): Node
	local key = props.key
	local function copied(): boolean
		return COPIED:get()[key] == true
	end
	return IconButton {
		label = locale.t("ds.transcript.copy_message"),
		size = "sm",
		tone = "quiet",
		on_click = function()
			local text = props.text()
			if not text then
				return
			end
			ui.clipboard.write(text)
			COPIED:set_key(key, true)
			if undo[key] then
				undo[key]()
			end
			undo[key] = ui.after(1400, function()
				undo[key] = nil
				COPIED:set_key(key, nil :: any)
			end)
		end,
		ui.show(copied, function(): Node
			return ui.div { color = "$success", Icon { name = "check", size = 16 } }
		end, function(): Node
			return Icon { name = "copy", size = 16 }
		end),
	}
end

-- What the steps' own counts add up to, for a host that doesn't say.
local function counted(tools: { any }?): Changed?
	local files: { [string]: boolean } = {}
	local out = { files = 0, added = 0, removed = 0 }
	local function count(path: string, added: number?, removed: number?)
		if not files[path] then
			files[path] = true
			out.files += 1
		end
		out.added += added or 0
		out.removed += removed or 0
	end
	for _, t in tools or {} do
		if not t.failed and (t.kind == "edit" or t.kind == "write") and t.added ~= nil then
			if t.stats and #t.stats > 0 then
				for _, s in t.stats do
					count(s.path, s.added, s.removed)
				end
			else
				count(t.target or t.id, t.added, t.removed)
			end
		end
	end
	return if out.files > 0 then out else nil
end

local function dot(): Node
	return ui.text { "·", literal = true, shrink = 0, color = "$text.tertiary", aria_hidden = true }
end

local function Summary(props: { message: string, changed: () -> Changed?, now: () -> Said, actions: Actions }): Node
	local actions = props.actions
	local function c(): Changed
		return props.changed() or { files = 0, added = 0, removed = 0 }
	end
	local function reviews(): boolean
		return actions.on_review ~= nil and (actions.can_review == nil or actions.can_review())
	end
	local function meta(text: () -> string?): Node
		return ui.show(function(): boolean
			return text() ~= nil
		end, function(): Node
			return ui.row {
				gap = "$space.2",
				items = "center",
				min_w = 0,
				dot(),
				ui.text { function(): string
					return text() or ""
				end, literal = true, truncate = true, min_w = 0, color = "$text.secondary" },
			}
		end)
	end
	return ui.row {
		class = "turn-summary",
		w_full = true,
		h = 40,
		mt = "$space.1",
		pl = "$space.3",
		pr = "$space.1",
		gap = "$space.2",
		items = "center",
		rounded = "$radius.xl",
		border = 1,
		border_color = "$border",
		bg = "$surface.raised",
		hover = { bg = "$surface.overlay" },
		text_size = "$font.size.sm",
		selectable = false,
		role = "group",
		label = function(): string
			return locale.s("ds.turn.changed", { n = c().files, added = c().added, removed = c().removed })
		end,
		ui.div { shrink = 0, color = "$success", Icon { name = "file-diff", size = 16 } },
		ui.text {
			function(): string
				return locale.s("ds.turn.files", { n = c().files })
			end,
			shrink = 0,
			weight = "$font.weight.medium",
			color = "$text.primary",
		},
		ui.text { function(): string
			return `+{c().added}`
		end, shrink = 0, tabular = true, font = "$font.mono", color = "$zeron.diff.added" },
		ui.text { function(): string
			return `−{c().removed}`
		end, shrink = 0, tabular = true, font = "$font.mono", color = "$zeron.diff.removed" },
		meta(function(): string?
			local s = props.now().worked
			return if s then locale.elapsed(s) else nil
		end),
		meta(function(): string?
			return props.now().model
		end),
		ui.div { grow = 1 },
		ui.show(reviews, function(): Node
			return Button {
				locale.t("ds.turn.review"),
				tone = "secondary",
				keys = actions.review_keys,
				on_click = function()
					(actions.on_review :: (string) -> ())(props.message)
				end,
			}
		end),
	}
end

local function stopped_line(message: string, actions: Actions, last: (() -> boolean)?): Node
	return ui.row {
		w_full = true,
		h = "$zeron.size.row",
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		selectable = false,
		ui.div { w = 16, h = 16, shrink = 0, items = "center", justify = "center", color = "$text.tertiary", Icon { name = "stop", size = 14 } },
		ui.text { locale.t("ds.turn.stopped"), grow = 1, text_size = "$font.size.md", color = "$text.secondary" },
		if actions.on_again
			then ui.show(last or function(): boolean
				return false
			end, function(): Node
				return Button {
					tone = "ghost",
					size = "sm",
					label = locale.t("ds.turn.again"),
					on_click = function()
						(actions.on_again :: (string) -> ())(message)
					end,
					Icon { name = "restart", size = 14 },
					ui.text { locale.t("ds.turn.again") },
				}
			end)
			else nil,
	}
end

export type FootProps = {
	message: string,
	now: () -> Said,
	actions: Actions?,
	last: (() -> boolean)?,
	hovered: () -> boolean,
}

M.Foot = ui.component(function(props: FootProps): Node
	local id, now = props.message, props.now
	local actions: Actions = props.actions or {}
	local function last(): boolean
		return props.last ~= nil and props.last()
	end
	local changed = ui.computed(function(): Changed?
		local n = now()
		return n.changed or counted(n.tools)
	end)
	-- An older turn's actions are built under the pointer, or as the keys
	-- reach the line they stand on.
	local focused = ui.use_state(0)
	local function shown(): boolean
		return last() or props.hovered() or focused:get() > 0
	end
	local function on_focus()
		focused:set(focused:peek() + 1)
	end
	local function on_blur()
		ui.after(0, function()
			focused:set(math.max(0, focused:peek() - 1))
		end)
	end
	local function held(b: { [any]: any }): Node
		b.size, b.tone = "sm", "quiet"
		b.on_focus, b.on_blur = on_focus, on_blur
		return IconButton(b :: any)
	end
	local function acts(): Node
		local row: { [any]: any } = {
			class = "message-actions",
			w_full = true,
			h_full = true,
			px = "$space.1",
			gap = "$zeron.space.hair",
			items = "center",
			ui.show(function(): boolean
				return now().copy ~= nil
			end, M.Copy {
				key = id,
				text = function(): string?
					return now().copy
				end,
			}),
		}
		if actions.on_again then
			table.insert(row, ui.show(last, function(): Node
				return held {
					icon = "restart",
					label = locale.t("ds.turn.again"),
					on_click = function()
						(actions.on_again :: (string) -> ())(id)
					end,
				}
			end))
		end
		if actions.on_fork then
			table.insert(row, ui.show(function(): boolean
				return last() or actions.forks_anywhere == true
			end, function(): Node
				return held {
					icon = "git-branch",
					label = locale.t("ds.turn.fork"),
					on_click = function()
						(actions.on_fork :: (string, boolean) -> ())(id, last())
					end,
				}
			end))
		end
		if actions.more then
			local dots = ui.ref()
			table.insert(row, held {
				ref = dots,
				icon = "more-horizontal",
				label = locale.t("common.more"),
				on_click = function()
					local el = dots:peek()
					if el and el.x and el.y then
						MenuAt.show({ x = el.x, y = el.y + (el.height or 24) + 4 } :: any, (actions.more :: (string) -> { any })(id))
					end
				end,
			})
		end
		table.insert(row, ui.row { hook = "chat.message.actions", gap = "$zeron.space.hair", items = "center" })
		table.insert(row, ui.text {
			function(): string
				local n = now()
				local parts = {}
				if n.at then
					table.insert(parts, n.at)
				end
				if not changed:get() then
					if n.worked then
						table.insert(parts, locale.elapsed(n.worked))
					end
					if n.model then
						table.insert(parts, n.model)
					end
				end
				local mode = if last() and actions.access then actions.access() else nil
				if mode then
					table.insert(parts, mode)
				end
				return table.concat(parts, " · ")
			end,
			literal = true,
			truncate = true,
			min_w = 0,
			px = "$space.2",
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		})
		return ui.row(row)
	end
	return ui.column {
		w_full = true,
		ui.show(function(): boolean
			return now().stopped == true
		end, function(): Node
			return stopped_line(id, actions, last)
		end),
		ui.show(function(): boolean
			return changed:get() ~= nil
		end, function(): Node
			return Summary {
				message = id,
				changed = function(): Changed?
					return changed:get()
				end,
				now = now,
				actions = actions,
			}
		end),
		ui.row {
			w_full = true,
			h = "$zeron.size.row",
			rounded = "$radius.md",
			selectable = false,
			role = "toolbar",
			label = locale.t("ds.turn.actions"),
			focusable = function(): boolean
				return not shown()
			end,
			focus = control.ring,
			on_focus = on_focus,
			on_blur = on_blur,
			ui.show(shown, acts),
		},
	}
end)

-- An agent's own words for "you've run out", and when it's over.
local LIMITS = { "usage limit", "limit reached", "hit your limit", "out of extra usage", "quota exceeded" }
function M.limit(text: string): (boolean, string?)
	local low = string.lower(text)
	local hit = false
	for _, words in LIMITS do
		if string.find(low, words, 1, true) then
			hit = true
			break
		end
	end
	if not hit then
		return false, nil
	end
	local epoch = string.match(text, "|(%d%d%d%d%d%d%d%d%d%d)")
	if epoch then
		return true, os.date("%H:%M", tonumber(epoch) :: number)
	end
	local at = string.match(low, "resets?%s+a?t?%s*([^%.\n]+)") or string.match(low, "try again at%s+([^%.\n]+)")
	return true, if at then (string.gsub(at, "%s+$", "")) else nil
end

function M.Error(props: { text: () -> string, message: string, actions: Actions?, last: (() -> boolean)? }): Node
	local actions: Actions = props.actions or {}
	local function limited(): boolean
		return (M.limit(props.text()))
	end
	local function button(label: string, icon: string?, run: () -> ()): Node
		return ui.show(props.last or function(): boolean
			return true
		end, function(): Node
			return Button {
				tone = "secondary",
				size = "sm",
				label = locale.t(label),
				on_click = run,
				if icon then Icon { name = icon :: any, size = 14 } else nil,
				ui.text { locale.t(label) },
			}
		end)
	end
	return ui.row {
		class = "turn-error",
		w_full = true,
		min_h = "$zeron.size.row",
		py = "$space.1",
		pl = "$space.2",
		pr = "$space.1",
		gap = "$space.2",
		items = "start",
		rounded = "$radius.md",
		bg = "$zeron.tone.danger.wash",
		role = "status",
		ui.div { h = 20, shrink = 0, items = "center", justify = "center", color = "$danger", Icon { name = "close", size = 16 } },
		ui.column {
			grow = 1,
			min_w = 0,
			gap = "$zeron.space.hair",
			ui.row {
				gap = "$space.2",
				items = "center",
				ui.text {
					function(): string
						return locale.s(if limited() then "ds.turn.limit" else "ds.turn.failed")
					end,
					text_size = "$font.size.md",
					line_height = "$font.line.md",
					color = "$text.primary",
				},
				ui.show(function(): boolean
					local _, at = M.limit(props.text())
					return at ~= nil
				end, ui.text {
					function(): string
						local _, at = M.limit(props.text())
						return locale.s("ds.turn.resets", { at = at or "" })
					end,
					text_size = "$font.size.sm",
					color = "$text.tertiary",
				}),
			},
			ui.text {
				props.text,
				literal = true,
				wrap = true,
				font = "$font.mono",
				text_size = "$font.size.sm",
				line_height = "$font.line.sm",
				color = "$text.tertiary",
			},
		},
		ui.show(limited, function(): Node
			return if actions.on_account then button("ds.turn.other_account", nil, actions.on_account) else ui.div {}
		end, function(): Node
			return if actions.on_again
				then button("ds.turn.again", "restart", function()
					(actions.on_again :: (string) -> ())(props.message)
				end)
				else ui.div {}
		end),
	}
end

return M
