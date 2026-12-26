local Button = require("@self/button")
local IconButton = require("@self/icon_button").IconButton
local Icon = require("@self/icon")
local StatusGlyph = require("@self/status_glyph")
local FadeText = require("@self/fade_text")
local locale = require("@self/locale")

local M = {}

export type Tone = "neutral" | "info" | "success" | "warning" | "danger"
export type Action = { label: string | Message, on_click: (() -> ())?, primary: boolean? }
export type Props = {
	tone: Tone?,
	title: string | Message | () -> string,
	body: (string | Message | () -> string)?,
	icon: Icon.Name?,
	action: Action?,
	actions: { Action }?,
	on_dismiss: (() -> ())?,
	edge: boolean?,
}

local function actions(props: Props, size: "sm" | "md"): { Node }
	local list = props.actions or (if props.action then { props.action } else {})
	local out: { Node } = {}
	for i, a in list do
		local lead = a.primary or (i == 1 and not list[2])
		table.insert(out, Button {
			a.label,
			size = "sm",
			tone = if lead then "secondary" else "ghost",
			on_click = a.on_click,
		})
	end
	if props.on_dismiss then
		table.insert(out, IconButton { icon = "close", label = locale.t("common.dismiss"), size = if size == "sm" then "sm" else "md", tone = "quiet", on_click = props.on_dismiss })
	end
	return out
end

local function glyph(props: Props): Node
	local tone: Tone = props.tone or "info"
	if not props.icon and (tone == "success" or tone == "warning" or tone == "danger") then
		return StatusGlyph { kind = if tone == "success" then "done" elseif tone == "warning" then "waiting" else "failed" }
	end
	return ui.div {
		shrink = 0,
		color = if tone == "neutral" then "$text.secondary" else `$zeron.tone.{tone}.ink`,
		Icon { name = props.icon or "info-circle", size = 16 },
	}
end

local function frame(row: { [any]: any }, tone: Tone, edge: boolean): Node
	row.role = if tone == "danger" or tone == "warning" then "alert" else "status"
	row.w_full = true
	row.bg = `$zeron.tone.{tone}.wash`
	row.border_color = `$zeron.tone.{tone}.edge`
	if edge then
		row.border_sides = { 0, 0, 1, 0 }
	else
		row.rounded = "$radius.md"
		row.border = 1
	end
	return ui.row(row)
end

function M.Callout(props: Props): Node
	local tone: Tone = props.tone or "info"
	local acts = actions(props, "md")
	local has_body = props.body ~= nil
	local text = ui.column {
		grow = 1,
		min_w = 0,
		gap = "$zeron.space.hair",
		ui.text {
			props.title,
			literal = true,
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
				text_size = "$font.size.md",
				line_height = "$font.line.md",
				color = "$text.secondary",
				wrap = true,
			}
			else nil,
	}
	local dismiss = nil
	if props.on_dismiss then
		dismiss = table.remove(acts)
	end
	return frame({
		gap = "$space.2",
		items = if has_body then "start" else "center",
		pl = "$space.3",
		pr = if dismiss then "$space.2" else "$space.3",
		py = "$space.2",
		ui.div { pt = if has_body then ui.raw(2, "centres the 16 glyph on a 20 line") else 0, glyph(props) },
		ui.column {
			grow = 1,
			min_w = 0,
			gap = "$space.2",
			if has_body
				then text
				else ui.row { gap = "$space.3", items = "center", text, table.unpack(acts) },
			if has_body and #acts > 0 then ui.row { gap = "$space.2", items = "center", table.unpack(acts) } else nil,
		},
		if dismiss
			then ui.div {
				mt = ui.raw(-2, "centres the 24 × on the title's line"),
				dismiss,
			}
			else nil,
	}, tone, props.edge == true)
end

function M.Banner(props: Props): Node
	local tone: Tone = props.tone or "info"
	return frame({
		-- A row in a list, or a bar under a pane's toolbar.
		min_h = if props.edge or props.action or props.actions then "$zeron.size.bar" else "$zeron.size.row",
		pl = "$space.2",
		pr = "$zeron.space.tight",
		gap = "$space.2",
		items = "center",
		glyph(props),
		ui.row {
			grow = 1,
			min_w = 0,
			gap = "$space.2",
			items = "center",
			ui.text { props.title, literal = true, shrink = 0, text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.primary" },
			if props.body
				then FadeText { props.body, grow = 1, text_size = "$font.size.sm", color = "$text.secondary" }
				else nil,
		},
		table.unpack(actions(props, "sm")),
	}, tone, props.edge == true)
end

return M
