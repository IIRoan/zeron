require("@ds").setup()
require("./settings_stub")
require("@app/screens/settings/chimes")

return ui.column { w_full = true, h_full = true, relative = true, require("@ds/toast").Host() }
