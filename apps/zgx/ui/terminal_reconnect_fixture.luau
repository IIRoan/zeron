-- Hold terminal replies until a test switches chats or closes the tab.
local panel = require("@app/panel_fixture")
local tabs = require("@app/screens/panel/terminal_tab")
local state = require("@app/screens/panel/state")
local title = ui.state("test_terminal_title", "")
ui.command { id = "test.read_title", title = "Read the terminal tab title", run = function()
	local term = table.clone(tabs.term("tab1"))
	term.title = ui.state("test_console_title", ""):peek()
	tabs.attached("tab1", term)
	title:set(tabs.title(state.find("chat:chat-1", "tab1")))
end }
return panel
