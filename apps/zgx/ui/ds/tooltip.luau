local HoverCard = require("@self/hover_card")
local control = require("@self/control")
local Kbd = require("@self/kbd")

export type Props = { keys: string?, [number]: string | Message | State<string> | () -> string }

local M = {}

local function build(props: Props): Node
	local text = props[1]
	return HoverCard.Tip {
		min_h = "$zeron.size.row",
		px = "$space.2",
		py = "$space.1",
		max_w = 320,
		justify = "center",
		ui.row {
			gap = "$space.2",
			items = "center",
			ui.text {
				if type(text) == "function"
					then function(): string
						return control.text(text) or ""
					end
					else text,
				literal = true,
				min_w = 0,
				text_size = "$font.size.sm",
				line_height = "$font.line.sm",
				weight = "$font.weight.medium",
				color = "$text.primary",
				wrap = true,
			},
			if props.keys then Kbd { keys = props.keys, tone = "quiet" } else nil,
		},
	}
end

function M.of(v: any): (string | Node)?
	if v == nil or v == false then
		return nil
	end
	-- (Words too: zgx's own chip for a plain string is GNOME's, near black in
	-- a light theme as well.)
	if type(v) == "string" then
		return if v == "" then nil else build({ v })
	end
	if typeof(v) == "NodeUd" then
		return v
	end
	if control.is_message(v) then
		return build({ (v :: Message):get() })
	end
	if type(v) == "function" or control.is_readable(v) then
		return build({ v })
	end
	return build({ tostring(v) })
end

type Tooltip = typeof(M) & ((props: Props) -> Node)
local Tooltip: Tooltip = setmetatable(M, {
	__call = function(_, props: Props): Node
		return build(props)
	end,
}) :: any

return Tooltip
