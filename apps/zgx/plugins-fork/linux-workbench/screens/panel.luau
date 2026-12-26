-- The Linux fork's panel: Zeron's own, flush in the sheet, its actions run in the dock under the page, its terminals in this plugin's
-- "Terminal font size".
local original = require("@app-original/screens/panel")
-- (The dock, as the module loads: a later require of it can fail once the engine has snapshotted the plugin again.)
local fork_layout = require("./fork_layout")

original.open_dock = function(_session: any)
	fork_layout.show_dock()
end
original.run_in_dock = fork_layout.run
original.to_dock = fork_layout.take_in

-- Each terminal starts in the size chosen (its session's `font_size`, which zgx's reset goes back to), and those open follow a change.
-- Their font is the theme's code font.
do
	local api = (require :: any)("@app/screens/panel/terminal_api")
	local settings = ui.shared("plugin.linux-workbench.settings", {} :: any)
	local function size(values: any): number
		return tonumber((values or {}).terminal_font_size) or 13
	end
	-- (zgx's own, kept across a reload of this module.)
	local term = api.fork_term or api.term
	api.fork_term = term
	-- The sessions started here, let go as nothing else holds them.
	local started = setmetatable({}, { __mode = "v" }) :: { [string]: any }
	api.term = function(key: string, options: any?): any
		if options and options.font_size == nil then
			options = table.clone(options)
			options.font_size = size(settings:peek())
		end
		local t = term(key, options)
		if options then
			started[key] = t
		end
		return t
	end
	ui.effect(function()
		local points = size(settings:get())
		for _, t in started do
			-- (Set outright: down to zgx's least, 6, then up by the rest.)
			pcall(function()
				t:binding("decrease_font_size:100")
				t:binding(`increase_font_size:{points - 6}`)
			end)
		end
	end)
end

-- (No card: the sheet's own colour and edges.)
local Panel = original.Panel
original.Panel = function(props: any): Node
	return ui.column {
		w_full = true,
		h_full = true,
		min_h = 0,
		theme = {
			["zeron.inset.edge"] = ui.raw("#00000000", "no card: no edge"),
			["zeron.inset.radius"] = 0,
		},
		Panel(props),
	}
end

return original
