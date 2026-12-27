-- The shell in a layout that draws no strip of chat tabs, as the Linux Workbench's.
require("@app/screens/shell/session_tabs").Strip = function(): Node
	return ui.div {}
end
return require("./shell_fixture")
