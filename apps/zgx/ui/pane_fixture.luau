ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local Pane = ds.Pane
local mode = ui.state("pane_mode", "rows")
local builds = ui.state("pane_builds", 0)
local pressed = ui.state("pane_pressed", "")

local tab = Pane.tab {
	toolbar = function(tab: any)
		return { Pane.Meta { `{tab.title} toolbar` }, Pane.Space(), ds.Button { "Start all", size = "sm", tone = "secondary" } }
	end,
	state = function()
		local m = mode:get()
		if m == "empty" then
			return { icon = "folder", title = "No files here", text = "Open a chat in a project.", actions = { { label = "Set up", on_click = function() pressed:set("set up") end } } }
		elseif m == "error" then
			return { kind = "error", title = "Can't reach these files", detail = "ERR_REFUSED" }
		elseif m == "loading" then
			return { kind = "loading", title = "Loading rows" }
		end
		return nil
	end,
	body = function()
		builds:set(builds:peek() + 1)
		return Pane.List { ui.row { id = "pane-row", h = "$zeron.size.row", px = "$space.2", items = "center", ui.text { "a row" } } }
	end,
}

return ui.column {
	w_full = true,
	h_full = true,
	bg = "$zeron.sheet",
	ui.row {
		ui.text { pressed },
		ds.Button { "Empty", on_click = function() mode:set("empty") end },
		ds.Button { "Error", on_click = function() mode:set("error") end },
		ds.Button { "Loading", on_click = function() mode:set("loading") end },
		ds.Button { "Rows", on_click = function() mode:set("rows") end },
	},
	ds.Kbd { keys = "cmd+shift+g" },
	ui.div { id = "pane-room", w = 400, h = 300, tab({ title = "Services" }) },
}
