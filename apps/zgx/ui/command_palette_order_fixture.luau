ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local CommandPalette = require("@ds/command_palette")

local ran = ui.state("test_palette_ran", "")
local function runs(label: string): () -> ()
	return function()
		ran:set(label)
	end
end

local function items(): { CommandPalette.Item }
	local list: { CommandPalette.Item } = {}
	for i, label in { "Refresh models", "Restart engine", "Reload window", "Open settings" } do
		table.insert(list, { id = `cmd{i}`, label = label, section = "Actions", run = runs(label) })
	end
	for i, label in { "Rebase the branch", "Retry uploads", "Rename project" } do
		table.insert(list, {
			id = `s{i}`,
			label = label,
			section = "Sessions",
			session = { id = `s{i}`, title = label, state = "idle" } :: any,
			run = runs(label),
		})
	end
	return list
end

local open = ui.state("test_palette_open", true)
local root: CommandPalette.Page = { id = "root", title = "Zeron", items = items }

return ui.column {
	w_full = true,
	h_full = true,
	ui.button {
		id = "opener",
		label = "Opener",
		on_key = function(e: any): boolean?
			if e.key == "o" then
				open:set(true)
				return true
			end
			return nil
		end,
	},
	CommandPalette { open = open, root = root, recent = ui.state("test_palette_recent", {} :: { string }) },
}
