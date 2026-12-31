-- A chat's turn starts as it begins to work, a side chat's too; an answer to
-- what it asked goes on with the same turn.
local calls = {}
local sessions = ui.state("test.sessions", { chat = { cwd = "/repo", device = "local" } } :: any)
local all = ui.shared("sessions", {} :: any)
require("./turns")({
	sessions = function() return sessions:get() end,
	service = function(device)
		return { call = function(_, method, args)
			table.insert(calls, `{method} {device} {args.chat} {args.cwd}`)
			return { after = function() end }
		end }
	end,
})
local passed = ui.state("test.passed", "waiting")
local steps = {}
local function chat(status) table.insert(steps, function() sessions:set({ chat = { cwd = "/repo", device = "local", status = status } }) end) end
local function side(status)
	table.insert(steps, function()
		all:set({ children = { chat = {
			{ id = "side", device = "local", status = status, child_kind = "side" },
			{ id = "sub", device = "local", status = status, child_kind = "subagent" },
		} } })
	end)
end
local function heard(n, last, why)
	table.insert(steps, function() assert(#calls == n and calls[n] == last, `{why}: {table.concat(calls, ", ")}`) end)
end
chat("working"); heard(1, "turn_start local chat /repo", "a chat's turn")
chat("input"); chat("working"); heard(1, "turn_start local chat /repo", "an answer isn't a turn")
chat("done"); chat("working"); heard(2, "turn_start local chat /repo", "the next message is")
side("done"); side("working"); heard(3, "turn_start local side /repo", "a side chat's turn, not a subagent's")
local function step(i)
	if steps[i] then
		steps[i]()
		ui.after(20, function() step(i + 1) end)
	else
		passed:set("passed")
	end
end
step(1)
return ui.text { id = "passed", function() return passed:get() end }
