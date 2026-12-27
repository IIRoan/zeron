-- The window's controls, over the chat list: the panel's toggle, Back, Forward
-- and the page's menu, then the list's own toggle and room for the window's
-- buttons. Only without the list (closed, or in settings) do they take a bar of
-- their own over the sheet. (The chats are the list's: no tabs for them here.)
local ds = require("@ds")
local locale = require("@ds/locale")
local route = require("@app/screens/shell/route")
local fit = require("@app/screens/shell/fit")
local view = require("@app/screens/shell/view")
local keys = require("@app/screens/shell/keys")
local updates = require("@app/screens/shell/updates")
local fork_layout = require("./fork_layout")
local details = require("./rail").details
local page_header = require("./page_header")

export type Props = {
	collapsed: State<boolean>,
	files: State<boolean>,
}

-- The window with a column: the panel's at its left, the chat list's at its right.
local function columns_glyph(column: string, lit: State<boolean>): Node
	return ui.svg {
		src = `code:<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.25" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="2"/>{column}</svg>`,
		w = 16,
		h = 16,
		aria_hidden = true,
		tint = function(): string
			return if lit:get() then "$text.primary" else "$text.secondary"
		end,
	}
end

local function tip(key: string, id: string): () -> string
	return function(): string
		local combo = keys.combo(id)
		local name = locale.s(key)
		return if combo == "" then name else `{name}  {ui.shortcut_text(combo)}`
	end
end

-- A toggle, lit as the thing it shows is there.
local function toggle(props: { [any]: any }): Node
	local lit = props.lit
	props.lit = nil
	props.size = "lg"
	props.tooltip_side = "bottom"
	props.selected = lit
	props.color = function(): string
		return if lit() then "$text.primary" else "$text.secondary"
	end
	props.bg = function(): string
		return if lit() then "$selection.item" else "#00000000"
	end
	return ds.IconButton(props)
end

local function step(icon: string, label: string, able: State<boolean> | () -> boolean, go: () -> ()): Node
	return ds.IconButton {
		icon = icon,
		label = ui.t(label),
		tooltip_side = "bottom",
		tone = "bar",
		disabled = function(): boolean
			return not (if type(able) == "function" then able() else able:get())
		end,
		on_click = go,
	}
end

-- The open chat's side chats and subagents, with how many are at work.
local function session_details(): Node
	local function name(): string
		return locale.s(if details.shown:get() then "shell.title_bar.hide_details" else "shell.title_bar.show_details")
	end
	return ui.show(function(): boolean
		return route.current:get().name == "session" and details.any()
	end, function(): Node
		return ui.div {
			relative = true,
			shrink = 0,
			toggle {
				id = "titlebar-session-details",
				label = name,
				tooltip = name,
				lit = function(): boolean
					return details.shown:get()
				end,
				on_click = details.toggle,
				columns_glyph('<path d="M13 8.5h4.5v3.5H13z"/>', details.shown),
			},
			ui.show(function(): boolean
				return details.count() > 0
			end, ui.row {
				id = "titlebar-session-count",
				absolute = true,
				right = -2,
				top = -2,
				h = 14,
				min_w = 14,
				px = "$zeron.space.hair",
				items = "center",
				justify = "center",
				rounded = "$radius.full",
				bg = "$zeron.status.working",
				pointer_events = "none",
				ui.text {
					function(): string
						local n = details.count()
						return if n > 99 then "99+" else tostring(n)
					end,
					text_size = "$font.size.xs",
					weight = "$font.weight.medium",
					color = "$background",
					tabular = true,
				},
			}),
		}
	end)
end

return function(props: Props): Node
	-- The window's own buttons (zgx draws them over the bar), on the side the
	-- desktop asks: the room they take at each end.
	local function buttons(side: "left" | "right"): number
		local controls, area = ui.window.controls:get(), ui.window.titlebar_area:get()
		if not controls or not area or (controls.x < area.x) ~= (side == "left") then
			return 0
		end
		return if side == "left" then math.max(controls.x + controls.width - fork_layout.RAIL, 0) else controls.width
	end
	local list_shown = ui.computed(function(): boolean
		return not props.collapsed:get()
	end)
	local panel_shown = ui.computed(function(): boolean
		return props.files:get() and fit.current:get().right and route.current:get().name ~= "settings"
	end)
	local function barred(): boolean
		return fork_layout.bar() > 0
	end
	local controls = ui.row {
		id = "titlebar",
		absolute = true,
		right = 0,
		top = 0,
		h = fork_layout.BAR,
		items = "center",
		window_drag = true,
		pointer_events = "auto",
		-- (With the list there, its foot says it.)
		ui.show(function(): boolean
			return barred() and updates.shown()
		end, ui.row { shrink = 0, items = "center", mr = "$space.2", updates.Button { words = true } }),
		ui.row {
			id = "titlebar-actions",
			shrink = 0,
			gap = "$space.1",
			items = "center",
			-- (As wide as the chat list under it, which its controls stand over.)
			min_w = function(): number
				return view.sidebar_shown:get() - (if buttons("right") > 0 then buttons("right") + 9 else 8)
			end,
			ui.show(function(): boolean
				local name = route.chat:get().name
				return name == "session" or name == "plugin" or name == "home"
			end, toggle {
				id = "titlebar-panel",
				label = ui.t("shell.title_bar.panel"),
				tooltip = tip("shell.title_bar.panel", "shell.toggle_files"),
				lit = function(): boolean
					return panel_shown:get()
				end,
				on_click = function()
					if route.current:peek().name == "settings" then
						route.leave_settings()
					end
					fit.toggle_panel()
				end,
				columns_glyph('<path d="M9.5 4v16"/>', panel_shown),
			}),
			step("arrow-left", "common.back", route.can_back, route.back),
			step("arrow-right", "ds.title_bar.forward", route.can_forward, route.forward),
			page_header.More(),
			ui.div { grow = 1 },
			session_details(),
			toggle {
				id = "titlebar-list",
				label = ui.t("ds.title_bar.toggle_sidebar"),
				tooltip = tip("shell.title_bar.list", "shell.toggle_sidebar"),
				lit = function(): boolean
					return list_shown:get()
				end,
				on_click = fit.toggle_sidebar,
				columns_glyph('<path d="M15 4v16M17.5 8.5h.5M17.5 12h.5"/>', list_shown),
			},
		},
		ui.show(function(): boolean
			return buttons("right") > 0
		end, ui.row {
			shrink = 0,
			h_full = true,
			items = "center",
			pl = "$space.2",
			ui.div { w = 1, h = 16, bg = "$border" },
			ui.div { w = function(): number
				return ui.raw(buttons("right"), "the window's own buttons")
			end },
		}, ui.div { w = 8, shrink = 0 }),
	}
	return ui.div {
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		h = fork_layout.BAR,
		pointer_events = "none",
		ui.show(barred, ui.div { id = "titlebar-drag", w_full = true, h_full = true, pointer_events = "auto", window_drag = true }),
		controls,
	}
end
