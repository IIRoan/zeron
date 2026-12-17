--!strict
-- A project's Windows VM, as the engine reports it (`GetProjectWindowsVm`):
--   { available, settings = { root, toVm, fromVm, viewer, startWith,
--     autoPorts }?, vm = { state = "stopped" | "starting" | "running" |
--     "unavailable", toVm, fromVm, viewer, tunnelError?, error? }?, result }
-- and what `ControlProjectWindowsVm` does with it: start, stop, view (the
-- viewer window on the project's machine), diagnostics, screenshot (a
-- `host:` image the host decodes), exec (PowerShell) and launch.
local Project = require("./fork_project")

return function(zeron: any)
	local M = {}
	local models: { [string]: any } = {}

	M.message = Project.message
	function M.context(session: string?, project: string?): any?
		return Project.context(zeron, session, project)
	end

	-- A count of seconds as the person says it: "3 h 20 min", "5 min".
	function M.duration(seconds: number?): string
		local s = math.floor(seconds or 0)
		local days, hours, minutes = s // 86400, (s % 86400) // 3600, (s % 3600) // 60
		if days > 0 then
			return `{days} d {hours} h`
		elseif hours > 0 then
			return `{hours} h {minutes} min`
		end
		return `{math.max(minutes, 0)} min`
	end

	-- How full something is (0-100), and how worried to be about it.
	function M.level(percent: number): string
		return if percent >= 95 then "critical" elseif percent >= 80 then "warning" else "normal"
	end

	-- What an `exec` reply says happened.
	function M.ran(result: any): string
		if result.timedOut then
			return "Stopped · it ran longer than two minutes"
		elseif result.exitCode == nil then
			return "Ended without an exit code"
		elseif result.exitCode == 0 then
			return "Finished · exit code 0"
		end
		return `Failed · exit code {result.exitCode}`
	end

	function M.get(context: any): any
		if models[context.key] then
			return models[context.key]
		end
		local key = context.key
		local m: any = {
			context = context,
			reply = ui.state(`windows-vm.{key}.reply`, nil :: any),
			error = ui.state(`windows-vm.{key}.error`, ""),
			-- The action running now ("save", "disconnect", "start", "stop",
			-- "view", "exec", "launch"), or "".
			busy = ui.state(`windows-vm.{key}.busy`, ""),
			screen = ui.state(`windows-vm.{key}.screen`, nil :: any),
			screen_error = ui.state(`windows-vm.{key}.screen-error`, ""),
			health = ui.state(`windows-vm.{key}.health`, nil :: any),
			health_at = ui.state(`windows-vm.{key}.health-at`, 0),
			reading = ui.state(`windows-vm.{key}.reading`, false),
			ran = ui.state(`windows-vm.{key}.ran`, nil :: any),
			capturing = false,
		}
		models[key] = m
		-- A late screenshot or diagnostic must not repopulate a disconnected VM.
		local revision = 0
		local function begin(action: string)
			m.busy:set(action)
			m.invalidate()
			m.error:set("")
		end

		function m.call(method: string, params: any?): any
			return zeron.workbench(method, context, params or {})
		end

		Project.reader(m, function()
			return m.call("GetProjectWindowsVm", { brief = false })
		end, function()
			return m.busy:peek() ~= ""
		end)

		function m.connected(): boolean
			local r = m.reply:get()
			return r ~= nil and r.settings ~= nil
		end

		function m.share_clipboard(enabled: boolean)
			if m.busy:peek() ~= "" then
				return
			end
			begin("clipboard")
			zeron.service(context.scope.device):call("clipboard", { enabled = enabled }):after(function(reply: any)
				local previous = m.reply:peek()
				if previous then
					local now = table.clone(previous)
					now.vm = table.clone(previous.vm or {})
					now.vm.clipboard = reply.clipboard
					m.reply:set(now)
				end
				m.busy:set("")
				m.refresh()
			end, function(err: any)
				m.busy:set("")
				m.error:set(M.message(err))
				m.refresh()
			end)
		end

		-- The VM's state: "none" (not this project's), "checking",
		-- "running", "starting", "stopped" or "unavailable".
		function m.state(): string
			local r = m.reply:get()
			if not r then
				return "checking"
			elseif not r.settings then
				return "none"
			elseif not r.vm then
				return "checking"
			end
			return tostring(r.vm.state or "unavailable")
		end

		function m.save(settings: any, done: (() -> ())?)
			if m.busy:peek() ~= "" then
				return
			end
			begin("save")
			local params = table.clone(settings)
			params.enabled = true
			m.call("SetProjectWindowsVm", params):after(function(reply: any)
				m.busy:set("")
				m.reply:set(reply)
				if done then
					done()
				end
			end, function(err: any)
				m.busy:set("")
				m.error:set(M.message(err))
			end)
		end

		function m.disconnect()
			if m.busy:peek() ~= "" then
				return
			end
			begin("disconnect")
			m.call("SetProjectWindowsVm", { enabled = false }):after(function(reply: any)
				m.busy:set("")
				m.reply:set(reply)
				revision += 1
				m.screen:set(nil)
				m.health:set(nil)
			end, function(err: any)
				m.busy:set("")
				m.error:set(M.message(err))
			end)
		end

		-- start, stop, view, exec, launch: one at a time.
		function m.control(action: string, command: string?)
			if m.busy:peek() ~= "" then
				return
			end
			begin(action)
			m.call("ControlProjectWindowsVm", { action = action, command = command or ui.null }):after(function(reply: any)
				m.busy:set("")
				if reply.settings ~= nil or reply.vm ~= nil then
					m.reply:set(reply)
				end
				if action == "exec" or action == "launch" then
					m.ran:set({ kind = action, command = command or "", result = reply.result })
				end
				if action == "stop" then
					revision += 1
					m.health:set(nil)
					m.screen:set(nil)
				end
				m.refresh()
			end, function(err: any)
				m.busy:set("")
				m.error:set(M.message(err))
				m.refresh()
			end)
		end

		-- The screen now: the host keeps the picture (`host:` src), replaced
		-- in place on the next one, so what shows it follows.
		function m.capture()
			if m.capturing then
				return
			end
			m.capturing = true
			local started = revision
			m.call("ControlProjectWindowsVm", { action = "screenshot" }):after(function(reply: any)
				m.capturing = false
				if started ~= revision then return end
				m.screen_error:set("")
				if reply.result and reply.result.src then
					m.screen:set(reply.result)
				end
			end, function(err: any)
				m.capturing = false
				if started ~= revision then return end
				m.screen_error:set(M.message(err))
			end)
		end

		-- Windows' health (`winvm diag`): edition, uptime, who's signed in,
		-- load, memory, disk, display, and what's large, listening, stopped
		-- or failing.
		function m.diagnose()
			if m.reading:peek() then
				return
			end
			m.reading:set(true)
			local started = revision
			m.call("ControlProjectWindowsVm", { action = "diagnostics" }):after(function(reply: any)
				m.reading:set(false)
				if started ~= revision then return end
				m.health:set(reply.result)
				m.health_at:set(os.time())
			end, function(err: any)
				m.reading:set(false)
				if started ~= revision then return end
				m.error:set(M.message(err))
			end)
		end

		return m
	end

	return M
end
