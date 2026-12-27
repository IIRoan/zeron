-- A dock that says what it does some frames after it was asked for, as one shown again does.
local levels = require("@app/screens/shell/levels")
local shown = ui.state("test_dock_shown", false)
local asked = ui.state("test_dock_asked", 0)
local Dock = ui.component(function(): Node
	ui.on_cleanup(levels.add("dock", {
		shown = function(): boolean
			return shown:get()
		end,
		focus = function()
			asked:set(asked:peek() + 1)
		end,
		close = function() end,
		step = function() end,
		new = function() end,
		reopen = function() end,
	}))
	return ui.div { id = "dock", w = 10, h = 10 }
end)
ui.command {
	id = "take_dock",
	title = "Ask for the dock",
	run = function()
		levels.take("dock")
	end,
}
return ui.column {
	w_full = true,
	h_full = true,
	on_focus = levels.moved,
	on_press = levels.moved,
	ui.div { id = "elsewhere", label = "Elsewhere", role = "button", focusable = true, w = 100, h = 40 },
	ui.show(shown, function(): Node
		return Dock {}
	end),
}
