-- Hold terminal replies until a test switches chats or closes the tab.
local panel = require("@app/panel_fixture")
local home = require("@app/screens/panel/home_api") :: any
local tabs = require("@app/screens/panel/terminal_tab")
local state = require("@app/screens/panel/state")
local runs = ui.state("test_terminal_runs", 0)
local resolve, reject
home.run_action = function(): any
	runs:set(runs:peek() + 1)
	return { after = function(_, done, failed)
		resolve, reject = done, failed
	end }
end
ui.command { id = "test.finish_run", title = "Action started", run = function()
	resolve("action-shell")
end }
ui.command { id = "test.reject_run", title = "Action failed", run = function()
	reject("Action did not start")
end }
ui.command { id = "test.poll_terminal", title = "Poll terminal", run = function()
	tabs.check(state.find("chat:chat-1", "tab1"))
end }
ui.command { id = "test.finish_command", title = "Complete a command during a status check", run = function()
	tabs.check(state.find("chat:chat-1", "tab1"))
	tabs.ended("tab1", 1)
end }

ui.command { id = "test.reopen_action", title = "Reopen closed tab", run = function()
	state.reopen("chat:chat-1")
end }

local api = require("@app/screens/panel/terminal_api") :: any
local history = ui.state("test_terminal_history", "")
api.history = function(id: string, _device: string?, action: string): any
	history:set(`{action}:{id}`)
	return require("@app/files_stub").settle(if action == "read" then { output = "test output", cwd = "/proj/sub" } else nil)
end
local start, claimed, status = api.start, api.claimed, api.status
api.status = function(id: string, device: string?, output: boolean?): any
	if id == "gone" then
		return require("@app/files_stub").settle(nil, "Terminal not found")
	end
	if id == "exited" then
		return require("@app/files_stub").settle({ busy = false, exited = true, output = "final output", code = 7 })
	end
	if id == "action-shell" and output then
		return require("@app/files_stub").settle({ busy = false, output = "previous action output" })
	end
	if id == "remote-kept" and device ~= "remote" then
		return require("@app/files_stub").settle(nil, "Terminal not found")
	end
	return status(id, device)
end
local delayed = ui.state("test_terminal_delayed", false)
local claims = ui.state("test_terminal_claims", 0)
local ready, failed
api.start = function(target: any): any
	if delayed:peek() then
		return { after = function(_, done)
			ready = done
		end }
	end
	return start(target)
end
api.claimed = function(claim: string): any
	claims:set(claims:peek() + 1)
	if claim == "late" then
		return { after = function(_, _, fail)
			failed = fail
		end }
	end
	return claimed(claim)
end
ui.command { id = "test.finish_start", title = "Shell command ready", run = function()
	delayed:set(false)
	ready({ command = "bridge late", claim = "late" })
end }
ui.command { id = "test.fail_claim", title = "Shell did not open", run = function()
	failed("offline")
end }
return panel
