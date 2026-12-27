-- A split's side, its head: a grip to carry it by, whose chat it is, its menu, and its way out. (A chat alone has the page's own header.)

local ds = require("@ds")
local MenuAt = require("@ds/menu_at")
local Tooltip = require("@ds/tooltip")
local locale = require("@ds/locale")
local boundary = require("@app/screens/shell/boundary")
local look = require("@app/screens/shell/project_look")
local sessions = require("@account/sessions")
local splits = require("@app/screens/shell/split")

-- A bar's height (`zeron.size.bar`), for the page: it sets the chat under it.
local H = 40

-- `preview`: the side in small, under the pointer as it's carried.
local Header = ui.component(function(props: { chat: string, focused: () -> boolean, preview: () -> Node }): Node
	local id = props.chat
	local held = ui.use_state(false)
	local more = ui.ref()
	local function chat(): any
		local now = sessions.now:get()
		for _, list in { now.chats, now.archived or {} } do
			for _, c in list do
				if c.id == id then
					return c
				end
			end
		end
		return nil
	end
	local function project(): any
		local c = chat()
		for _, p in if c then sessions.projects:get() else {} do
			if p.id == c.project then
				return p
			end
		end
		return nil
	end
	local function of(field: string): () -> string?
		return function(): string?
			local p = project()
			return if p then (look.of(p) :: any)[field] else nil
		end
	end
	local function name(): string
		local p = project()
		return if p then p.name else ""
	end
	return ui.row {
		id = `split-head-{id}`,
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		h = H,
		pl = "$space.2",
		pr = "$space.1",
		gap = "$space.2",
		items = "center",
		border_sides = { 0, 0, 1, 0 },
		border_color = "$border",
		ui.row {
			class = "pane-grip",
			w = 24,
			h = 16,
			shrink = 0,
			items = "center",
			justify = "center",
			rounded = "$radius.sm",
			color = "$text.tertiary",
			hover = { bg = "$hover", color = "$text.secondary" },
			tooltip = Tooltip.of(locale.s("shell.split.grip")),
			cursor = function(): string
				return if held:get() then "grabbing" else "grab"
			end,
			on_drag = function(): any
				held:set(true)
				splits.dragging:set(true)
				return { split_pane = id, session = id }
			end,
			drag_preview = props.preview,
			drag_preview_anchor = { 0.5, 0 },
			drag_preview_offset = { 0, 18 },
			on_drag_end = function()
				held:set(false)
				splits.dragging:set(false)
			end,
			ds.Icon { name = "grip-horizontal", size = 16 },
		},
		ui.text {
			function(): string
				local c = chat()
				return if c then c.title else ""
			end,
			literal = true,
			min_w = 0,
			truncate = true,
			text_size = "$font.size.lg",
			line_height = 20,
			weight = "$font.weight.semibold",
			color = function(): string
				return if props.focused() then "$text.primary" else "$text.secondary"
			end,
		},
		ui.show(function(): boolean
			return project() ~= nil
		end, ui.row {
			-- (Down to its tile before the title loses a letter.)
			shrink = 1e4,
			min_w = 16,
			gap = "$zeron.space.tight",
			items = "center",
			color = "$text.secondary",
			ds.Tile { size = 16, label = name, hue = of("hue"), src = of("src"), emoji = of("emoji") },
			ui.text { name, literal = true, min_w = 0, max_w = 120, truncate = true, text_size = "$font.size.sm" },
		}),
		ui.div { grow = 1 },
		ui.div {
			ref = more,
			shrink = 0,
			ds.IconButton {
				icon = "more-horizontal",
				label = ui.t("shell.split.more"),
				tone = "quiet",
				on_click = function()
					local sidebar: any = boundary.load("@app/screens/shell/sidebar")
					local el = more:peek()
					if sidebar and sidebar.session_menu and el then
						local w = (ui.theme.get("zeron.menu.width") :: number?) or 232
						MenuAt.show({ x = (el.x or 0) + (el.width or 0) - w, y = (el.y or 0) + (el.height or 0) + 2 } :: any, sidebar.session_menu(id))
					end
				end,
			},
		},
		ds.IconButton {
			icon = "close",
			label = ui.t("shell.split.close"),
			tone = "quiet",
			on_click = function()
				splits.close(id)
			end,
		},
	}
end)

return { H = H, Header = Header }
