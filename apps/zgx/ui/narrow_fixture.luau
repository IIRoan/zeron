-- What has to give in little room: a strip of tabs with a name and a button after it, and the effort slider's names.
ui.theme.strict("warn")
local ds = require("@ds")
local TabStrip = require("@ds/tab_strip")
local EffortSlider = require("@ds/effort_slider")
ds.setup()

local width = ui.state("test_narrow_w", 360)
local levels = ui.state("test_narrow_levels", { "Low", "Medium", "High", "Extra high", "Max", "Ultra", "Persistent" })
local TITLES: { [string]: string } = { a = "Source control and more", b = "Terminal 1", c = "Files" }

return ui.column {
	w = function(): number
		return width:get()
	end,
	ui.row {
		id = "head",
		w_full = true,
		h = 40,
		gap = "$space.1",
		items = "center",
		TabStrip.Bar {
			key = "narrow_tab",
			name = "narrow-strip",
			label = "Tabs",
			items = function(): { string }
				return { "a", "b", "c" }
			end,
			active = function(): string?
				return "a"
			end,
			title = function(id: string): string
				return TITLES[id]
			end,
			lead = function(): Node
				return ds.Icon { name = "document", size = 16 }
			end,
			go = function() end,
			close = function() end,
			move = function() end,
			tail = ds.IconButton { id = "add", icon = "plus", label = "Add", size = "sm", w = TabStrip.H, h = TabStrip.H, on_click = function() end },
		},
		ui.text { "a-worktree-with-quite-a-name", id = "owner", literal = true, min_w = 0, max_w = 180, truncate = true },
		ds.IconButton { id = "maximise", icon = "expand-arrows", label = "Maximise", size = "sm", on_click = function() end },
	},
	ui.div {
		w = 288,
		EffortSlider {
			value = ui.state("test_narrow_level", "High" :: string?),
			title = "Reasoning",
			levels = function(): { EffortSlider.Level }
				local out = {}
				for _, l in levels:get() do
					table.insert(out, { value = l, label = l })
				end
				return out
			end,
		},
	},
}
