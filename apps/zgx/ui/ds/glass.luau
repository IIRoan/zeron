-- The one popover surface: menus, pickers, the palette, hover cards, tooltips,
-- toasts and dialogs. Opaque (the name is from when it was frosted): a blur on
-- screen makes zgx redraw the whole window every frame.
export type Kind = "menu" | "island"

local M = {}

function M.style(props: { [any]: any }, kind: Kind?): { [any]: any }
	local island = kind == "island"
	props.rounded = props.rounded or (if island then "$zeron.island.radius" else "$radius.xl")
	props.bg = "$zeron.menu.solid"
	props.border = 1
	props.border_color = "$border.strong"
	props.shadow = if island then "$zeron.island.shadow" else "$zeron.menu.shadow"
	return props
end

export type Props = Merge<ContainerProps, { kind: Kind?, [number]: Child }>

function M.Panel(props: Props): Node
	local kind = props.kind
	local p: Props = table.clone(props)
	p.kind = nil
	M.style(p, kind)
	return ui.column(p)
end

return M
