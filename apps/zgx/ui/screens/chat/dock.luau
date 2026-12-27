--!strict

local prefs = require("@app/screens/settings/prefs")

local M = {}

M.GAP = 12
M.FOOTER = 28
M.REST = 100
M.TITLE_H = 38
M.LIFT = 48
function M.hero_offset(): number
	return M.TITLE_H / 2 - M.LIFT
end
M.SIDE = 24
M.SIDES = ui.raw(M.SIDE, "the composer's room from the page's edges")

function M.head(): number
	return (ui.theme.get("zeron.files.head") :: number?) or 40
end

-- `foot`: the line under the composer's box, as tall as it is now (FOOTER unless it's told).
function M.page_pad(foot: (() -> number)?): any
	if foot then
		return function(): any
			return ui.raw(foot() + M.GAP, "the docked composer's footer line and its gap to the foot")
		end
	end
	return ui.raw(M.FOOTER + M.GAP, "the docked composer's footer line and its gap to the foot")
end

function M.room(height: () -> number, target: (() -> number)?, foot: (() -> number)?): { foot: () -> number, foot_target: (() -> number)? }
	local function line(): number
		return if foot then foot() else M.FOOTER
	end
	return {
		foot = function(): number
			return height() - line()
		end,
		foot_target = if target
			then function(): number
				return target() - line()
			end
			else nil,
	}
end

export type DockProps = { height: State<number>, composer: Node, id: string? }

function M.Dock(props: DockProps): Node
	return ui.overlay {
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		bottom = 0,
		pointer_events = "none",
		ui.row {
			absolute = true,
			pointer_events = "none",
			left = 0,
			right = 0,
			bottom = M.GAP,
			px = M.SIDES,
			justify = "center",
			ui.div {
				id = props.id,
				w_full = true,
				pointer_events = "auto",
				max_w = function(): number
					return prefs.conversation_width:get()
				end,
				on_resize = function(size: { w: number, h: number })
					if math.abs(props.height:peek() - size.h) >= 0.5 then
						props.height:set(size.h)
					end
				end,
				props.composer,
			},
		},
	}
end

return M
