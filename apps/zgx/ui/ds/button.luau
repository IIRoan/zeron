local control = require("@self/control")

local recipe = ui.variants {
	base = {
		items = "center",
		justify = "center",
		gap = "$space.2",
		font = "$font.sans",
		weight = "$font.weight.medium",
		cursor = "pointer",
		disabled = { opacity = "$zeron.disabled" },
		focus = control.ring,
	},
	variants = {
		tone = {
			primary = {
				bg = "$zeron.primary.bg",
				color = "$zeron.primary.text",
				hover = { bg = "$zeron.primary.hover" },
				active = { bg = "$zeron.primary.active" },
			},
			secondary = {
				bg = "$surface.raised",
				border = 1,
				border_color = "$border.strong",
				color = "$text.primary",
				hover = { bg = "$zeron.secondary.bg" },
				active = { bg = "$zeron.secondary.hover" },
			},
			ghost = {
				bg = "#00000000",
				color = "$text.secondary",
				hover = { bg = "$hover", color = "$text.primary" },
				active = { bg = "$pressed", color = "$text.primary" },
			},
			accent = {
				bg = "$zeron.primary.bg",
				color = "$zeron.primary.text",
				hover = { bg = "$zeron.primary.hover" },
				active = { bg = "$zeron.primary.active" },
			},
			danger = {
				bg = "$zeron.tone.danger.wash",
				color = "$zeron.tone.danger.ink",
				hover = { bg = "$zeron.danger.hover" },
				active = { bg = "$zeron.danger.active" },
			},
		},
		size = {
			xs = { h = "$zeron.size.button_sm", px = "$zeron.space.tight", rounded = "$radius.md", text_size = "$font.size.sm" },
			sm = { h = "$zeron.size.button_sm", px = "$space.2", rounded = "$radius.md", text_size = "$font.size.sm" },
			md = { h = "$zeron.size.button", px = "$space.3", rounded = "$radius.md", text_size = "$font.size.md" },
			lg = { h = 40, px = "$space.5", rounded = "$radius.lg", text_size = "$font.size.lg" },
		},
		shape = { rounded = {}, pill = {} },
		icon = { [true] = {}, [false] = {} },
	},
	compound = {
		{ shape = "pill", rounded = "$radius.full" },
		{ icon = true, size = "xs", w = "$zeron.size.button_sm", px = 0 },
		{ icon = true, size = "sm", w = "$zeron.size.button_sm", px = 0 },
		{ icon = true, size = "md", w = "$zeron.size.button", px = 0 },
		{ icon = true, size = "lg", w = 40, px = 0 },
	},
	defaults = { tone = "primary", size = "md", shape = "rounded", icon = false },
}

export type Tone = "primary" | "secondary" | "ghost" | "accent" | "danger"
export type Size = "xs" | "sm" | "md" | "lg"
export type Shape = "rounded" | "pill"
export type Props = Merge<ContainerProps, {
	tone: Tone?,
	size: Size?,
	shape: Shape?,
	icon: boolean?,
	busy: (State<boolean> | () -> boolean)?,
	-- The shortcut that presses it, shown inside after its label.
	keys: string?,
	[number]: Child,
}>

local INK: { [string]: string } = {
	primary = "$zeron.primary.text",
	secondary = "$text.primary",
	ghost = "$text.secondary",
	accent = "$zeron.primary.text",
	danger = "$zeron.tone.danger.ink",
}
local SPIN: { [string]: number } = { sm = 12, md = 14, lg = 16 }

local status = require("@self/status")
local Tooltip = require("@self/tooltip")
local Kbd = require("@self/kbd")
local icon_button = require("@self/icon_button")

return function(props: Props): Node
	local p = table.clone(props) :: any
	p.variants = recipe { tone = props.tone, size = props.size, shape = props.shape, icon = props.icon }
	p.tone, p.size, p.shape, p.icon, p.busy, p.tooltip_side, p.keys = nil, nil, nil, nil, nil, nil, nil
	if props.tooltip ~= nil then
		p.tooltip = Tooltip.of(props.tooltip)
	end
	if p.tooltip and (props :: any).tooltip_side ~= nil and p.tooltip_placement == nil then
		p.tooltip_placement = icon_button.placement((props :: any).tooltip_side)
	end
	local kids = {}
	for i, child in ipairs(props :: any) do
		kids[i] = child
	end
	if props.keys then
		-- Read out as its label; the key hint is its own words.
		p.label = p.label or kids[1]
		table.insert(kids, Kbd { keys = props.keys, tone = "inherit" })
		p[#kids] = kids[#kids]
	end
	local given = props.busy
	if given == nil then
		return ui.button(p)
	end
	local function busy(): boolean
		return if type(given) == "function" then given() == true else (given :: any):get() == true
	end
	local label: { [any]: any } = {
		items = "center",
		gap = "$space.2",
		opacity = function(): number
			return if busy() then 0 else 1
		end,
	}
	for i, child in kids do
		label[i] = child
		p[i] = nil
	end
	p.relative = true
	p[1] = ui.row(label)
	p[2] = ui.row {
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		bottom = 0,
		items = "center",
		justify = "center",
		pointer_events = "none",
		ui.show(busy, status.Spinner { size = SPIN[props.size or "md"], ink = INK[props.tone or "primary"] }),
	}
	local click = props.on_click
	if click then
		p.on_click = function(...)
			if not busy() then
				click(...)
			end
		end
	end
	return ui.button(p)
end
