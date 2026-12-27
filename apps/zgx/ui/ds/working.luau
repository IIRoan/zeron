-- The one line at a turn's foot that says it's going, and for how long. It is
-- the only text that changes every second.
local StatusGlyph = require("@self/status_glyph")
local Kbd = require("@self/kbd")
local locale = require("@self/locale")

export type Hint = { keys: string, label: string }
export type Props = {
	since: number | () -> number,
	sending: (() -> boolean)?,
	-- It waits for an answer rather than the agent working.
	waiting: (() -> boolean)?,
	-- The keys that act on the turn now, at the line's end.
	hints: (() -> { Hint })?,
}

local function clock(secs: number): string
	local s = math.max(0, math.floor(secs))
	return if s >= 3600
		then string.format("%d:%02d:%02d", s // 3600, s // 60 % 60, s % 60)
		else string.format("%d:%02d", s // 60, s % 60)
end

return ui.component(function(props: Props): Node
	local now = ui.use_state(ui.now() / 1000)
	local shown = true
	ui.every(1000, function()
		if shown then
			now:set(ui.now() / 1000)
		end
	end)
	local function since(): number
		local given: any = props.since
		return if type(given) == "function" then given() else given
	end
	local function sending(): boolean
		return props.sending ~= nil and props.sending()
	end
	local function waiting(): boolean
		return props.waiting ~= nil and props.waiting()
	end
	local hints = ui.computed(function(): { Hint }
		return if props.hints and not sending() then props.hints() else {}
	end)
	return ui.row {
		w_full = true,
		h = "$zeron.size.line",
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		selectable = false,
		label = locale.t("ds.working.label"),
		on_visible = function(visible: boolean)
			local was = shown
			shown = visible
			if visible and not was then
				now:set(ui.now() / 1000)
			end
		end,
		StatusGlyph {
			kind = function(): StatusGlyph.Kind
				return if waiting() then "waiting" else "working"
			end,
		},
		ui.text {
			function(): string
				return locale.s(if sending() then "ds.working.sending" elseif waiting() then "ds.working.waiting" else "ds.working.label")
			end,
			shrink = 0,
			text_size = "$font.size.md",
			color = function(): string
				return if waiting() then "$zeron.status.approval" else "$text.secondary"
			end,
		},
		ui.text {
			function(): string
				return if sending() then "" else clock(now:get() - since())
			end,
			tabular = true,
			font = "$font.mono",
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		},
		ui.div { grow = 1 },
		ui.presence(function(): string?
			local said = {}
			for _, h in hints:get() do
				table.insert(said, `{h.keys}:{h.label}`)
			end
			return if #said > 0 then table.concat(said, "|") else nil
		end, function(): Node
			local row: { [any]: any } = { gap = "$space.2", items = "center" }
			for _, h in hints:peek() do
				table.insert(row, ui.row {
					gap = "$space.1",
					items = "center",
					Kbd { keys = h.keys, tone = "quiet" },
					ui.text { h.label, literal = true, text_size = "$font.size.sm", color = "$text.tertiary" },
				})
			end
			return ui.row(row)
		end, { shrink = 0 }),
	}
end)
