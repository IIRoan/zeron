local Icon = require("@self/icon")
local Tooltip = require("@self/tooltip")
local control = require("@self/control")

local recipe = ui.variants {
	base = {
		shrink = 0,
		items = "center",
		justify = "center",
		p = 0,
		rounded = "$zeron.icon_button.radius",
		focus = control.ring,
		bg = "#00000000",
		cursor = "pointer",
		hover = { bg = "$hover", color = "$text.primary" },
		active = { bg = "$pressed", color = "$text.primary" },
		disabled = { bg = "#00000000", color = "$text.disabled", cursor = "default" },
	},
	variants = {
		size = {
			sm = { w = "$zeron.icon_button.sm", h = "$zeron.icon_button.sm" },
			md = { w = "$zeron.icon_button.md", h = "$zeron.icon_button.md" },
			lg = { w = "$zeron.icon_button.lg", h = "$zeron.icon_button.lg" },
		},
		tone = {
			normal = { color = "$text.secondary" },
			quiet = { color = "$text.tertiary" },
			danger = {
				color = "$text.tertiary",
				hover = { bg = "$zeron.menu.danger", color = "$danger" },
				active = { bg = "$zeron.menu.danger", color = "$danger" },
			},
			bar = {
				color = "$zeron.bar.ink",
				hover = { bg = "$zeron.bar.hover", color = "$zeron.bar.ink" },
				active = { bg = "$zeron.bar.pressed", color = "$zeron.bar.ink" },
			},
		},
		lit = { [true] = {}, [false] = {} },
	},
	compound = {
		{ lit = true, bg = "$zeron.selected.flat.bg", color = "$text.primary" },
		{ lit = true, tone = "bar", bg = "$zeron.selected.flat.bg", color = "$text.primary" },
	},
	defaults = { size = "md", tone = "normal", lit = false },
}

local GLYPH = { sm = "$zeron.icon_button.glyph.sm", md = "$zeron.icon_button.glyph.md", lg = "$zeron.icon_button.glyph.lg" }

export type Size = "sm" | "md" | "lg"
export type Tone = "normal" | "quiet" | "danger" | "bar"
export type Side = "top" | "bottom" | "left" | "right"
export type Props = Merge<ContainerProps, {
	icon: (Icon.Name | () -> Icon.Name)?,
	label: Label,
	size: Size?,
	tone: Tone?,
	lit: (boolean | State<boolean> | () -> boolean)?,
	tooltip: (string | Message | Node | (() -> string) | false)?,
	tooltip_side: Side?,
	-- Its shortcut, said in the tooltip.
	keys: string?,
	[number]: Child,
}>

local function glyph_size(size: Size): number
	return (ui.theme.get(string.sub(GLYPH[size], 2)) :: number?) or 16
end

local M = {}

function M.placement(side: Side?): { [string]: any }?
	if side == nil or side == "top" then
		return nil
	end
	return { side = side, align = "center", offset = 6 }
end

function M.glyph_size(size: Size?): number
	return glyph_size(size or "md")
end

function M.IconButton(props: Props): Node
	local p = table.clone(props) :: any
	local size: Size = props.size or "md"
	p.variants = recipe { size = size, tone = props.tone, lit = (props.lit or false) :: any }
	p.size, p.tone, p.lit, p.icon, p.tooltip_side, p.keys = nil, nil, nil, nil, nil, nil
	if props.tooltip == false then
		p.tooltip = nil
	elseif props.tooltip == nil then
		local label: any = props.label
		p.tooltip = if type(label) == "string" then label elseif control.is_message(label) then label:get() else nil
	elseif control.is_message(props.tooltip) then
		p.tooltip = (props.tooltip :: any):get()
	end
	if type(p.tooltip) == "string" and p.tooltip ~= "" then
		p.tooltip = Tooltip { p.tooltip, keys = props.keys }
	else
		p.tooltip = Tooltip.of(p.tooltip)
	end
	if p.tooltip then
		p.tooltip_placement = props.tooltip_placement or M.placement(props.tooltip_side)
	end
	local icon = props.icon
	if icon ~= nil and p[1] == nil then
		local name: Icon.Name | () -> Icon.Name = icon
		p[1] = Icon { name = name, size = glyph_size(size) }
	end
	return ui.button(p)
end

-- One that says why it's off: a disabled button takes no pointer, so its
-- tooltip never showed (and what it stood on lost its hover). The words are
-- on a box around it, which has the pointer while the button lets it by.
function M.Explained(props: Props): Node
	local p = table.clone(props) :: any
	local off = props.disabled :: any
	local function is_off(): boolean
		return if type(off) == "function" then off() == true else off == true
	end
	p.tooltip = false
	p.pointer_events = function(): any
		return if is_off() then "none" else "auto"
	end
	return ui.div {
		shrink = 0,
		tooltip = Tooltip.of(props.tooltip),
		tooltip_placement = props.tooltip_placement or M.placement(props.tooltip_side),
		M.IconButton(p),
	}
end

return M
