-- The title bar: one bar from the tools rail to the window's right edge.
-- Back and Forward, the open chats, what there is to update, the search
-- field, the columns' toggles, then room for the window's own buttons.
local ds = require("@ds")
local Kbd = require("@ds/kbd")
local locale = require("@ds/locale")
local motion = require("@ds/motion")
local route = require("@app/screens/shell/route")
local fit = require("@app/screens/shell/fit")
local view = require("@app/screens/shell/view")
local keys = require("@app/screens/shell/keys")
local boundary = require("@app/screens/shell/boundary")
local updates = require("@app/screens/shell/updates")
local session_tabs = require("@app/screens/shell/session_tabs")
local RAIL = require("./fork_layout").RAIL

export type Props = {
	collapsed: State<boolean>,
	files: State<boolean>,
	width: () -> number,
}

-- Below this wide the search field is an icon.
local SEARCH_FOLDS = 1200
local BAR = 36

-- A chat's corner card (its side chats and subagents).
local function corner_card(size: number, ink: () -> string): Node
	return ui.div {
		w = size,
		h = size,
		relative = true,
		ui.div { absolute = true, left = 1.5, right = 1.5, top = 2.5, bottom = 2.5, rounded = "$radius.sm", border = "$zeron.glyph.stroke", border_color = ink },
		ui.div { absolute = true, right = 4, top = 5, w = 4, h = 3, bg = ink },
	}
end

-- The window with a column at its right: the panel's, the chat list's.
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

local function details(): Node
	local function lanes(name: string): any
		local l: any = boundary.load("@app/screens/chat/lanes")
		return if l and l[name] then l[name]() else nil
	end
	local function shown(): boolean
		return lanes("shown") == true
	end
	local function badge(): number
		return lanes("badge") or 0
	end
	return ui.show(function(): boolean
		return route.current:get().name == "session" and lanes("on") == true
	end, ui.div {
		relative = true,
		toggle {
			id = "titlebar-session-details",
			label = function(): string
				return locale.s(if lanes("shown") then "shell.title_bar.hide_details" else "shell.title_bar.show_details")
			end,
			tooltip = function(): string
				return locale.s(if lanes("shown") then "shell.title_bar.hide_details" else "shell.title_bar.show_details")
			end,
			lit = shown,
			on_click = function()
				lanes("toggle")
			end,
			corner_card(16, function(): string
				return if shown() then "$text.primary" else "$text.secondary"
			end),
		},
		ui.show(function(): boolean
			return badge() > 0
		end, ui.row {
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
					local n = badge()
					return if n > 99 then "99+" else tostring(n)
				end,
				text_size = "$font.size.xs",
				weight = "$font.weight.medium",
				color = "$background",
				tabular = true,
			},
		}),
	})
end

local function search(width: () -> number): Node
	local function open()
		view.palette:set(true)
	end
	return ui.show(function(): boolean
		return width() >= SEARCH_FOLDS
	end, ui.button {
		id = "titlebar-search",
		label = ui.t("shell.title_bar.search"),
		w = 240,
		h = "$zeron.size.button",
		shrink = 0,
		pl = "$space.2",
		pr = "$space.1",
		gap = "$space.2",
		items = "center",
		justify = "start",
		rounded = "$radius.md",
		border = 1,
		border_color = "$border",
		bg = "#00000000",
		hover = { bg = "$hover", border_color = "$border.strong" },
		active = { bg = "$pressed" },
		color = "$text.tertiary",
		on_click = open,
		ds.Icon { name = "search", size = 16 },
		ui.text { ui.t("shell.title_bar.search"), grow = 1, min_w = 0, truncate = true, text_size = "$font.size.sm", color = "$text.tertiary" },
		ui.presence(function(): string
			return keys.combo("shell.palette")
		end, function(combo: string): Node
			return if combo == "" then ui.div {} else Kbd { keys = combo, tone = "quiet" }
		end),
	}, ds.IconButton {
		id = "titlebar-search",
		icon = "search",
		label = ui.t("shell.title_bar.search"),
		tooltip = tip("shell.title_bar.search", "shell.palette"),
		tooltip_side = "bottom",
		size = "lg",
		on_click = open,
	})
end

return function(props: Props): Node
	-- The window's own buttons (zgx draws them over the bar), on the side the
	-- desktop asks: the room they take at each end.
	local function buttons(side: "left" | "right"): number
		local controls, area = ui.window.controls:get(), ui.window.titlebar_area:get()
		if not controls or not area or (controls.x < area.x) ~= (side == "left") then
			return 0
		end
		return if side == "left" then math.max(controls.x + controls.width - RAIL, 0) else controls.width
	end
	local list_shown = ui.computed(function(): boolean
		return not props.collapsed:get()
	end)
	local panel_shown = ui.computed(function(): boolean
		return props.files:get() and fit.current:get().right and route.current:get().name ~= "settings"
	end)
	return ui.row {
		id = "titlebar",
		w_full = true,
		h = BAR,
		shrink = 0,
		items = "center",
		window_drag = true,
		pl = function(): number
			return ui.raw(buttons("left"), "clear of the window's buttons at the left")
		end,
		step("arrow-left", "common.back", route.can_back, route.back),
		step("arrow-right", "ds.title_bar.forward", route.can_forward, route.forward),
		ui.div {
			id = "titlebar-tabs",
			grow = 1,
			min_w = 0,
			h_full = true,
			mx = "$space.2",
			relative = true,
			-- (The strip stands on ds.TitleBar's line, this bar's is its middle.)
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = function(): number
					return ui.raw(BAR / 2 - ds.TitleBar.middle(), "the strip on this bar's line")
				end,
				h = BAR,
				session_tabs.Strip {},
			},
		},
		ui.row {
			id = "titlebar-actions",
			shrink = 0,
			gap = "$space.1",
			items = "center",
			ui.show(updates.shown, updates.Button { words = true }),
			search(props.width),
			details(),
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
				columns_glyph('<path d="M14.5 4v16"/>', panel_shown),
			}),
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
end
