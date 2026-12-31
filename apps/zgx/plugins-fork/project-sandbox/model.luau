--!strict
-- A project's sandbox, as the engine reports it (`GetProjectSandbox`):
--   { available, sandbox = Status?, build = { running, log }, suggestedConfig? }
-- Status: { root, config, hostPorts, publishPorts, readOnly, shareGithub,
--   signCommits, container, state, imageBuilt, ... }.
-- One model per project, shared by its settings section and its panel tab.
local STEP = "▸"

local Project = require("./fork_project")

return function(zeron: any)
	local M = Project.environment(zeron)

	-- The build log's steps ("▸ Building the image …"); the last says where
	-- it is, "▸ Failed: …" that it stopped.
	function M.last_step(log: string?): string?
		local last = nil
		for line in string.gmatch(log or "", "[^\n]+") do
			if string.sub(line, 1, #STEP) == STEP then
				last = line
			end
		end
		return last
	end

	function M.failed(build: any?): boolean
		local step = M.last_step(build and build.log)
		return step ~= nil and string.find(step, `^{STEP} Failed`) ~= nil
	end

	-- "2:14", "1:02:09": how long a build has run.
	function M.clock(seconds: number): string
		local s = math.max(0, math.floor(seconds))
		local h = s // 3600
		return if h > 0 then string.format("%d:%02d:%02d", h, s % 3600 // 60, s % 60) else string.format("%d:%02d", s // 60, s % 60)
	end

	-- The log's last line with something on it, for a one-line progress.
	function M.latest(log: string?): string?
		local last = nil
		for line in string.gmatch(log or "", "[^\n]+") do
			if string.find(line, "%S") then
				last = line
			end
		end
		return last
	end

	-- Its last `n` lines (a long build writes thousands).
	function M.tail(log: string?, n: number): string
		local text = log or ""
		if n <= 0 then return "" end
		if string.sub(text, -1) == "\n" then text = string.sub(text, 1, -2) end
		-- Find only the requested tail; do not allocate every preceding line.
		local reversed, at = string.reverse(text), 1
		for i = 1, n do
			local edge = string.find(reversed, "\n", at, true)
			if not edge then return text end
			if i == n then return string.sub(text, #text - edge + 2) end
			at = edge + 1
		end
		return text
	end

	function M.create(context: any): any
		local key = context.key
		local m: any = {
			context = context,
			reply = ui.state(`sandbox.{key}.reply`, nil :: any),
			error = ui.state(`sandbox.{key}.error`, ""),
			-- "" | "on" | "off": a SetProjectSandbox still running (a build
			-- takes minutes; it carries on if its page closes).
			requesting = ui.state(`sandbox.{key}.requesting`, ""),
			log = ui.state(`sandbox.{key}.log`, false),
		}

		function m.call(method: string, params: any?): any
			return zeron.workbench(method, context, params or {})
		end

		Project.reader(m, function()
			return m.call("GetProjectSandbox")
		end)

		-- Building (or turning off) now, read reactively.
		function m.building(): boolean
			local r = m.reply:get()
			return m.requesting:get() ~= "" or (r ~= nil and r.build ~= nil and r.build.running == true)
		end
		-- The same, for timers.
		function m.building_now(): boolean
			local r = m.reply:peek()
			return m.requesting:peek() ~= "" or (r ~= nil and r.build ~= nil and r.build.running == true)
		end

		function m.on(): boolean
			local r = m.reply:get()
			return r ~= nil and r.sandbox ~= nil
		end

		-- The settings it runs with now, to build again with (Rebuild).
		function m.current(): any?
			local r = m.reply:peek()
			local s = r and r.sandbox
			if not s then
				return nil
			end
			return {
				config = s.config,
				hostPorts = s.hostPorts or {},
				publishPorts = s.publishPorts or {},
				readOnly = s.readOnly or {},
				shareGithub = s.shareGithub == true,
				signCommits = s.signCommits == true,
			}
		end

		-- Build and start it with `settings` (enabled), or remove it. The
		-- engine answers once the container runs, or fails, minutes later.
		function m.apply(enabled: boolean, settings: any?, done: (() -> ())?)
			if m.requesting:peek() ~= "" then
				return
			end
			m.invalidate()
			m.began, m.quiet = os.time(), nil
			m.requesting:set(if enabled then "on" else "off")
			m.error:set("")
			local params = if settings then table.clone(settings) else {}
			params.enabled = enabled
			m.call("SetProjectSandbox", params):after(function(reply: any)
				m.invalidate()
				m.requesting:set("")
				m.accept(reply)
				if not enabled then
					zeron.toast(`Sandbox off · {context.name}`)
				elseif M.failed(reply.build) then
					zeron.toast(`Sandbox build failed · {context.name}`)
					m.log:set(true)
				else
					zeron.toast(`Sandbox ready · {context.name}`)
				end
				if done then
					done()
				end
			end, function(err: any)
				m.invalidate()
				m.requesting:set("")
				m.error:set(Project.message(err))
				if enabled then
					zeron.toast(`Sandbox build failed · {context.name}`)
				end
				m.refresh()
			end)
		end

		return m
	end

	return M
end
