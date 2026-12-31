-- Still bars on the real row's grid. They wait before they show, so a fast
-- load never flashes them, and nothing shimmers.
local motion = require("@self/motion")

local M = {}
M.WAIT = 300

export type Props = { w: any?, h: number?, w_full: boolean?, grow: number?, rounded: string? }

function M.Bar(props: Props): Node
	return ui.div {
		w = props.w,
		w_full = props.w_full,
		grow = props.grow,
		h = props.h or 8,
		shrink = 0,
		rounded = props.rounded or "$radius.sm",
		bg = "$pressed",
		aria_hidden = true,
		opacity = 0,
		on_mount = function(el: Element)
			ui.after(M.WAIT, function()
				anime.animate(el, motion.params { opacity = 1, duration = 160, ease = "out(3)" })
			end)
		end,
	}
end

function M.Row(props: { lead: number?, title: number?, line: number?, trail: number? }): Node
	return ui.row {
		w_full = true,
		h = "$zeron.size.row",
		px = "$space.2",
		gap = "$space.2",
		items = "center",
		if props.lead ~= 0 then M.Bar { w = 16, h = 16 } else nil,
		M.Bar { w = props.title or 140 },
		if props.line and props.line ~= 0 then M.Bar { w = props.line / 2 } else nil,
		ui.div { grow = 1 },
		if props.trail then M.Bar { w = math.min(props.trail, 48) } else nil,
	}
end

return M
