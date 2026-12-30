local ds = require("@ds")
ds.setup()
local calls = ui.state("requests", 0)
require("@app/screens/settings/host").invoke = function(name: string)
	assert(name == "direct.pair_again")
	calls:add(1)
end
return require("@app/screens/direct_recovery")(ui.column { w_full = true, h_full = true }, "192.0.2.1:27816")
