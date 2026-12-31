--!strict
-- What the tab keys do, for the shell's commands (screens/shell/keys has the keys). They act on the level that has the keys
-- (screens/shell/levels); ⌘1…9 are the chats from anywhere, by their tabs or, in a layout without those, by the chat list.

local levels = require("@app/screens/shell/levels")
local splits = require("@app/screens/shell/split")
local session_tabs = require("@app/screens/shell/session_tabs")
local view = require("@app/screens/shell/view")

return function(runs: { [string]: () -> ...unknown })
	runs["shell.close"] = levels.close
	runs["shell.reopen_tab"] = levels.reopen
	runs["shell.new_tab"] = levels.new
	-- (Closed, it opens at its largest.)
	runs["shell.maximise_panel"] = function()
		view.set_files(true)
		view.toggle_expanded()
	end
	runs["shell.next_session"] = function()
		levels.step(1)
	end
	runs["shell.previous_session"] = function()
		levels.step(-1)
	end
	for i = 1, 9 do
		runs[`shell.session_{i}`] = function()
			session_tabs.go_at(i)
		end
	end
	runs["shell.next_chat"] = function()
		session_tabs.step_in_list(1)
	end
	runs["shell.previous_chat"] = function()
		session_tabs.step_in_list(-1)
	end
	runs["shell.next_side"] = function()
		splits.step_side(1)
	end
	runs["shell.previous_side"] = function()
		splits.step_side(-1)
	end
	runs["shell.split_right"] = session_tabs.split_right
	runs["shell.next_level"] = function()
		levels.cycle(1)
	end
	runs["shell.previous_level"] = function()
		levels.cycle(-1)
	end
end
