-- (Linux Workbench) A prompt on its way says what it waits for. A chat
-- whose run needs a new worktree waits while the engine prepares it: its
-- project's shared databases ready, its dependencies installed, its setup
-- workflow run. Upstream says "Sending…" through all of it; this says the
-- step, from the project's worktree setup state (the engine's own words
-- for it, `GetWorktreeSettings`), and leaves every other case upstream's.
local original = require("@app-original/screens/chat/turn_glue")
local host = require("@app/screens/settings/host")
local sessions = require("@account/sessions")

local setup = require("@app/screens/worktrees/setup")

local M = table.clone(original)

local setup_of = require("./setup_wait")(function(request: any)
	return host.call("settings.engine", request)
end, function() return sessions.projects:peek() end)

function M.of(session: () -> any, messages: any?): (m: any, sending: boolean) -> any
	local inner = original.of(session, messages)
	return function(m: any, sending: boolean): any
		local s = session()
		if sending and s and s.project and s.device == sessions.here:get() then
			-- (Said shorter while the setup's card shows its steps.)
			local short = if m and m.id then setup.waiting(s, m.id) else nil
			local said = short or setup_of(s, m and m.id)
			if said then
				return { text = said, spinner = true }
			end
		end
		return inner(m, sending)
	end
end

return M
