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
	local M = Project.environment(zeron)

	-- What an action still running is doing.
	M.BUSY = {
		save = "Saving…",
		disconnect = "Disconnecting…",
		clipboard = "Saving clipboard sharing…",
		start = "Connecting this project's ports (starting the VM first if it is stopped)…",
		stop = "Shutting Windows down…",
		view = "Opening the viewer…",
		exec = "Running the command…",
		launch = "Starting it on the desktop…",
	}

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

	-- Its ports not all connected, as a notice says it (fork_notice).
	function M.tunnel_problem(m: any): any?
		local r = m.reply:get()
		local said = r and r.vm and r.vm.tunnelError
		if not said or said == "" then
			return nil
		end
		return {
			tone = "warning",
			title = "Some ports aren't connected",
			body = tostring(said),
			action = if m.busy:get() == "" then { label = "Reconnect ports", on_click = function() m.control("start") end } else nil,
		}
	end

	function M.create(context: any): any
		local key = context.key
		local m: any = {
			context = context,
			reply = ui.state(`windows-vm.{key}.reply`, nil :: any),
			error = ui.state(`windows-vm.{key}.error`, ""),
			-- The action running now ("save", "disconnect", "start", "stop",
			-- "view", "exec", "launch"), or "".
			busy = ui.state(`windows-vm.{key}.busy`, ""),
			screen = ui.state(`windows-vm.{key}.screen`, nil :: any),
			screen_at = ui.state(`windows-vm.{key}.screen-at`, 0),
			screen_error = ui.state(`windows-vm.{key}.screen-error`, ""),
			health = ui.state(`windows-vm.{key}.health`, nil :: any),
			health_at = ui.state(`windows-vm.{key}.health-at`, 0),
			reading = ui.state(`windows-vm.{key}.reading`, false),
			ran = ui.state(`windows-vm.{key}.ran`, nil :: any),
			capturing = false,
		}
		-- A late screenshot or diagnostic must not repopulate a disconnected VM.
		local revision = 0
		local runs = 0
		local captured_at = -math.huge
		local function clear_session()
			revision += 1
			m.screen:set(nil)
			m.health:set(nil)
		end

		local function begin(action: string): boolean
			if m.busy:peek() ~= "" then return false end
			m.began, m.quiet = os.time(), nil
			m.busy:set(action)
			m.invalidate()
			m.error:set("")
			return true
		end

		local function failed(err: any)
			m.busy:set("")
			m.error:set(Project.message(err))
		end

		local function refresh_after_error(err: any)
			failed(err)
			m.refresh()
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
			if not begin("clipboard") then return end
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
			end, refresh_after_error)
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

		local function configure(params: any, done: (() -> ())?)
			if not begin(if params.enabled then "save" else "disconnect") then return end
			m.call("SetProjectWindowsVm", params):after(function(reply: any)
				m.busy:set("")
				m.accept(reply)
				if done then done() end
			end, failed)
		end

		function m.save(settings: any, done: (() -> ())?)
			local params = table.clone(settings)
			params.enabled = true
			configure(params, done)
		end

		function m.disconnect()
			configure({ enabled = false }, clear_session)
		end

		-- start, stop, view, exec, launch: one at a time.
		function m.control(action: string, command: string?)
			if not begin(action) then return end
			m.call("ControlProjectWindowsVm", { action = action, command = command or ui.null }):after(function(reply: any)
				m.busy:set("")
				-- (The reply carries the VM's state: no second `winvm status`.)
				local whole = reply.settings ~= nil and reply.vm ~= nil
				if whole then
					m.accept(reply)
				end
				if action == "exec" or action == "launch" then
					-- Numbered: the same command run again shows its new output.
					runs += 1
					m.ran:set({ run = runs, kind = action, command = command or "", result = reply.result })
				end
				if action == "stop" then clear_session() end
				if not whole then m.refresh() end
			end, refresh_after_error)
		end

		-- The screen now: the host keeps the picture (`host:` src), replaced
		-- in place on the next one, so what shows it follows.
		function m.capture()
			if m.capturing then
				return
			end
			m.capturing = true
			captured_at = os.time()
			local started = revision
			m.call("ControlProjectWindowsVm", { action = "screenshot" }):after(function(reply: any)
				m.capturing = false
				if started ~= revision then return end
				m.screen_error:set("")
				if reply.result and reply.result.src then
					m.screen:set(reply.result)
					m.screen_at:set(os.time())
				end
			end, function(err: any)
				m.capturing = false
				if started ~= revision then return end
				m.screen_error:set(Project.message(err))
			end)
		end

		-- For a timer: a picture every five seconds while Windows runs.
		function m.recapture()
			local r = m.reply:peek()
			if r and r.vm and r.vm.state == "running" and os.time() - captured_at >= 5 then
				m.capture()
			end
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
				-- (Read by itself as the VM comes up: not to be opened.)
				m.quiet = Project.message(err)
				m.error:set(m.quiet)
			end)
		end

		return m
	end

	return M
end
