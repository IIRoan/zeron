-- A dialog whose content comes a moment after it opens, as every dialog's does
-- in a busy window: nothing in it can take the focus as it is shown.
ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local open = ui.state("open", false)
local there = ui.state("there", false)
local said = ui.state("said", "")
local ticked = ui.state("ticked", false)
ui.effect(function()
	if open:get() then
		ui.after(20, function()
			there:set(true)
		end)
	end
end)
return ui.div {
	w_full = true,
	h_full = true,
	bg = "$zeron.sheet",
	ds.Dialog {
		open = open,
		title = "Merge?",
		cancel = false,
		dismissable = false,
		confirm = {
			label = "Merge",
			disabled = function(): boolean
				return not there:get()
			end,
			on_click = function()
				said:set("merged")
			end,
		},
		ui.show(there, function(): Node
			return ds.Checkbox { value = ticked, label = "Push" }
		end),
	},
}
