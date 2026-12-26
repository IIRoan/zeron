local Button = require("@self/button")
local Icon = require("@self/icon")

export type Tone = "neutral" | "success" | "warning" | "danger"
export type Action = { label: string | Message | () -> string, on_click: (() -> ())?, icon: Icon.Name?, primary: boolean? }
export type Props = {
	icon: Icon.Name?,
	art: Node?,
	title: string | Message | () -> string,
	body: (string | Message | () -> string)?,
	-- A raw error worth reading: one mono line, in red.
	detail: (string | Message | () -> string)?,
	tone: Tone?,
	action: Action?,
	secondary: Action?,
	size: ("sm" | "md")?,
	fill: boolean?,
}

-- Nothing here, or nothing yet, or it failed: a 32 tile, a line, a line of
-- help, two buttons at most. The same wherever it shows.
return function(props: Props): Node
	local tone = props.tone or "neutral"
	local tile = props.art
	if not tile and props.icon then
		tile = ui.row {
			w = 32,
			h = 32,
			shrink = 0,
			aria_hidden = true,
			items = "center",
			justify = "center",
			rounded = "$radius.xl",
			bg = if tone == "neutral" then "$hover" else `$zeron.tone.{tone}.wash`,
			border = if tone == "neutral" then 1 else 0,
			border_color = "$border",
			color = if tone == "neutral" then "$text.secondary" else `$zeron.tone.{tone}.ink`,
			Icon { name = props.icon, size = 16 },
		}
	end
	local function button(a: Action, tone: Button.Tone): Node
		return Button {
			tone = if a.primary then "primary" else tone,
			size = "sm",
			on_click = a.on_click,
			if a.icon then Icon { name = a.icon, size = 16 } else nil,
			a.label,
		}
	end
	return ui.column {
		items = "center",
		justify = "center",
		gap = "$space.3",
		w_full = true,
		grow = if props.fill then 1 else nil,
		px = "$space.4",
		py = if props.size == "sm" then "$space.4" else "$space.6",
		tile,
		ui.column {
			items = "center",
			gap = "$space.1",
			max_w = 320,
			ui.text {
				props.title,
				literal = true,
				align = "center",
				text_size = "$font.size.md",
				line_height = "$font.line.md",
				weight = "$font.weight.medium",
				color = "$text.primary",
				wrap = true,
			},
			if props.body
				then ui.text {
					props.body,
					literal = true,
					align = "center",
					text_size = "$font.size.sm",
					line_height = "$font.line.sm",
					color = "$text.tertiary",
					wrap = true,
				}
				else nil,
			if props.detail
				then ui.text {
					props.detail,
					literal = true,
					align = "center",
					selectable = true,
					font = "$font.mono",
					text_size = "$font.size.sm",
					line_height = "$font.line.sm",
					color = "$danger",
					wrap = true,
				}
				else nil,
		},
		if props.action or props.secondary
			then ui.row {
				gap = "$space.2",
				items = "center",
				if props.action then button(props.action, "secondary") else nil,
				if props.secondary then button(props.secondary, "ghost") else nil,
			}
			else nil,
	}
end
