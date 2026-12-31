-- A folder past the size whose filter waits for the typing to rest.
ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local FileTree = require("@ds/file_tree")

local lines: { string } = {}
for i = 1, 20500 do
	table.insert(lines, `many/a{i}.txt\t10\t`)
end
table.insert(lines, "zeta.txt\t10\t")

return ui.column {
	w_full = true,
	h_full = true,
	FileTree {
		id = "tree",
		model = FileTree.lines("big", table.concat(lines, "\n")),
		active = ui.state("test_tree_active", nil :: string?) :: any,
		w_full = true,
		grow = 1,
	},
}
