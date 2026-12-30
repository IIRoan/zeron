local ds = require("@ds")
local host = require("@app/screens/settings/host")

return function(shell: Node, address: string): Node
	local rejected = ui.shared("direct.rejected", false)
	return ui.column {
		w_full = true,
		h_full = true,
		shell,
		ui.show(rejected, function(): Node
			return ui.row {
				absolute = true,
				left = 0,
				right = 0,
				bottom = 0,
				justify = "center",
				items = "center",
				bg = "$background",
				py = "$space.3",
				gap = "$space.3",
				ds.Text { `Linux at {address} rejected this pairing.` },
				ds.Button { "Pair again", on_click = function() host.invoke("direct.pair_again") end },
			}
		end),
	}
end
