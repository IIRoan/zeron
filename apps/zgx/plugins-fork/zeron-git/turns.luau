--!strict

-- Has each chat's checkout remembered as a turn of it starts: what "Last
-- turn" compares with.
return function(zeron: any)
	local was: { [string]: string } = {}
	local function new(s: any): boolean
		local made = tonumber(s.created)
		if not made then
			return false
		end
		if made > 1e12 then
			made /= 1000
		end
		return os.time() - made < 60
	end
	local function hear(id: string, s: any, cwd: any)
		local status = s.status or ""
		local before = was[id]
		was[id] = status
		-- (From "input": what it asked was answered, in the same turn.)
		local started = status == "working" and before ~= "working" and before ~= "input" and (before ~= nil or new(s))
		if started and type(cwd) == "string" and cwd ~= "" then
			zeron.service(s.device):call("turn_start", { cwd = cwd, chat = id }, { timeout = 120 }):after(nil, function(err: any)
				print(`git: turn_start for {id}: {err}`)
			end)
		end
	end
	-- (Side chats aren't among a plugin's sessions.)
	local all = ui.shared("sessions", {} :: any)
	ui.effect(function()
		local sessions = zeron.sessions()
		for id, s in sessions do
			hear(id, s, s.cwd)
		end
		for parent, list in (all:get() or {}).children or {} do
			for _, c in list do
				if c.child_kind ~= "subagent" then
					hear(c.id, c, (sessions[parent] or {}).cwd)
				end
			end
		end
	end)
end
