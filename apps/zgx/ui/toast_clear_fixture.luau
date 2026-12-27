-- A message over a message box that can stand anywhere in the window, beside a second one.
ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()

local top = ui.state("test_box_top", 440)
local side = ui.state("test_box_left", 60)
ui.command {
	id = "say",
	title = "Say something",
	run = function()
		ds.toast.show { title = "Couldn't open the page", body = "The server didn't answer.", tone = "danger" }
	end,
}

local Box = ui.component(function(): Node
	local ref = ui.ref()
	ds.toast.keep_clear(ref)
	return ui.div {
		id = "box",
		ref = ref,
		absolute = true,
		left = function(): number
			return side:get()
		end,
		top = function(): number
			return top:get()
		end,
		w = 680,
		h = 120,
		bg = "$surface.raised",
	}
end)

return ui.div {
	w_full = true,
	h_full = true,
	relative = true,
	Box {},
	ds.toast.Host {},
}
