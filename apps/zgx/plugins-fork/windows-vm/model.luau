--!strict
-- A project's Windows VM, for its panel and its settings: one model per
-- project (docs/windows-vm.md). `GetProjectWindowsVm` answers
--   { available, settings = { root, toVm, fromVm, viewer, startWith,
--     autoPorts }?, vm = { state = "stopped" | "starting" | "running" |
--     "unavailable", toVm, fromVm, answering, wouldConnect, health?, step?,
--     stepSince?, usualStart?, clipboard, tunnelError?, error? }?,
--     history = { revision, steps }?, result?,
--     link = { chat, title, agent?, since, kept, working }? }
-- at once (the engine keeps watching the VM while it's asked), the history
-- only when it changed; `ControlProjectWindowsVm` does things with the VM
-- and answers the same, with a `result`. One chat uses Windows at a time:
-- `link` says which (`SetProjectWindowsVm { link = chat | "" }` changes it).
-- The project's services are what Windows reaches here: `settings.services`
-- (their ids; absent: all but the databases) start together with it.
local Project = require("./fork_project")

local AGENTS: { [string]: string } = {
	["claude-code"] = "Claude Code", codex = "Codex", cursor = "Cursor", devin = "Devin", grok = "Grok", hermes = "Hermes", fx = "Fx",
	pi = "Pi", opencode = "OpenCode", antigravity = "Antigravity", muse = "Muse", omp = "Omp",
}
-- An agent that did something this recently is using it now.
local USING = 90
-- Steps of one agent this close together are one line.
local TOGETHER = 30 * 60
-- Lines the timeline has.
local LINES = 60

return function(zeron: any)
	local M = Project.environment(zeron)

	-- What an action still running is doing.
	M.BUSY = {
		save = "Saving…",
		disconnect = "Disconnecting…",
		clipboard = "Saving clipboard sharing…",
		start = "Connecting this project's services (starting Windows first if it is off)…",
		stop = "Shutting Windows down…",
		restart = "Restarting Windows…",
		force_stop = "Forcing Windows off…",
		view = "Opening the desktop…",
		exec = "Running the command…",
		launch = "Starting the app…",
		send = "Sending the files…",
		get = "Getting the files…",
		media = "Attaching the ISO…",
		snapshot = "Working on the snapshot…",
		picture = "Taking the picture…",
		link = "Handing Windows over…",
	}

	-- How full something is (0-100), and how worried to be about it.
	function M.level(percent: number): string
		return if percent >= 95 then "critical" elseif percent >= 80 then "warning" else "normal"
	end

	function M.listed(names: { string }): string
		if #names <= 2 then
			return table.concat(names, " and ")
		end
		return `{table.concat(names, ", ", 1, #names - 1)} and {names[#names]}`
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
			title = "Some services aren't connected",
			body = tostring(said),
			action = if m.busy:get() == "" then { label = "Reconnect services", on_click = function() m.control("start") end } else nil,
		}
	end

	-- The engine's step as the timeline reads it.
	local function told(s: any): any
		return {
			id = s.id, at = s.at, who = s.who, agent = s.agent, name = if s.who == "agent" then AGENTS[s.agent or ""] or "An agent" else nil,
			kind = s.kind, command = s.command, failed = s.failed, exit = s.exit, output = s.output, running = s.running,
			has_image = s.hasImage, took = s.took, chat = s.chat, chat_title = s.chatTitle,
		}
	end

	local function both(a: any, b: any): boolean
		return a.who == "agent" and b.who == "agent" and a.chat == b.chat and a.agent == b.agent
	end

	-- Newest first: an agent's steps in a row are one line, "did 4 things". `away`: between when and when nobody looked.
	function M.lines(steps: { any }, away: { from: number, to: number }?): { any }
		local out: { any } = {}
		local i = 1
		while i <= #steps and #out < LINES do
			local first = steps[i]
			local last = i
			while steps[last + 1] and both(first, steps[last + 1]) and steps[last].at - steps[last + 1].at < TOGETHER do
				last += 1
			end
			if last == i then
				table.insert(out, first)
			else
				-- (Named by its oldest step: it stays the same line while more is done.)
				table.insert(out, {
					id = `did:{steps[last].id}`, at = first.at, who = "agent", agent = first.agent, name = first.name, kind = "did", chat = first.chat,
					chat_title = first.chat_title, steps = table.move(steps, i, last, 1, {}),
					away = away ~= nil and first.at > away.from and first.at < away.to,
				})
			end
			i = last + 1
		end
		return out
	end

	-- What's open in it, each once, as the person knows them.
	function M.apps(apps: { any }): { string }
		local out: { string } = {}
		for _, app in apps do
			local about = app.about or ""
			local name = if app.name == "explorer" then "File Explorer" elseif about ~= "" then about else app.name
			name = string.gsub(name, "%.[eE][xX][eE]$", "")
			if not table.find(out, name) then
				table.insert(out, name)
			end
		end
		return out
	end

	-- When the person last had the panel in sight, across projects: it is one VM.
	local seen: number? = nil
	local away = ui.state("windows-vm.away", nil :: any)

	function M.create(context: any): any
		local key = context.key
		local function state(name: string, first: any): any
			return ui.state(`windows-vm.{key}.{name}`, first)
		end
		local m: any = {
			context = context,
			reply = state("reply", nil),
			error = state("error", ""),
			-- The action running now (a key of `BUSY`), or "".
			busy = state("busy", ""),
			screen = state("screen", nil),
			screen_error = state("screen-error", ""),
			-- Files are picked on this computer: only for a VM on it.
			can_pick = true,
		}
		-- (Kept here, not in a state: that would copy all of it at every look. `changed` says when they did.)
		local steps: { any }, runs: { any }, served: { [string]: { number } } = {}, {}, {}
		local changed = state("changed", 0)
		local whole = state("whole", {} :: { [string]: any })
		local snaps = state("snapshots", {} :: { any })
		local clock = state("clock", os.time())
		local patience = state("patience", 0)
		local revision: number? = nil
		local mark: string? = nil
		local capturing, reading = false, false
		local read_at, snaps_at = 0, 0
		local services_said = ""
		local services_known = false
		-- Started a moment ago, until they say how it went.
		local pending: { [string]: number } = {}
		local cut_since: number? = nil
		local ending: number? = nil

		function m.call(method: string, params: any?): any
			return zeron.workbench(method, context, params or {})
		end

		local function take(reply: any)
			local history = reply.history
			if history then
				revision = history.revision
				local out = {}
				for _, s in history.steps do
					table.insert(out, told(s))
				end
				steps = out
				changed:set(changed:peek() + 1)
			end
		end

		-- The VM answers while an action runs too: what it does shows meanwhile.
		Project.reader(m, function()
			local asked = m.call("GetProjectWindowsVm", { brief = false, history = revision })
			return {
				after = function(_: any, done: (any) -> (), fail: (any) -> ())
					asked:after(function(reply: any)
						take(reply)
						done(reply)
					end, fail)
				end,
			}
		end, function()
			local doing = m.busy:peek()
			return doing == "save" or doing == "disconnect" or doing == "clipboard"
		end)
		-- (Read every second: the engine has the answer ready.)
		function m.building_now(): boolean
			return m.reply:peek() ~= nil and m.reply:peek().settings ~= nil
		end

		local function failed(err: any)
			m.busy:set("")
			m.error:set(Project.message(err))
			m.refresh()
		end

		-- One action at a time, its reply as good as a read.
		local function act(doing: string, params: any, done: ((reply: any) -> ())?): boolean
			-- (A start or shutdown that hangs is still "running" here: that is when it is forced.)
			if m.busy:peek() ~= "" and doing ~= "force_stop" then return false end
			m.began, m.quiet = os.time(), nil
			m.busy:set(doing)
			m.error:set("")
			params.history = revision
			params.chat = m.chat
			m.call(if not params.action then "SetProjectWindowsVm" else "ControlProjectWindowsVm", params)
				:after(function(reply: any)
					-- (A read asked before this ended would bring back how it was.)
					m.invalidate()
					take(reply)
					if reply.settings ~= nil and reply.vm ~= nil or not params.action then
						m.accept(reply)
					else
						m.refresh()
					end
					m.busy:set("")
					if done then done(reply) end
				end, failed)
			return true
		end

		function m.connected(): boolean
			local r = m.reply:get()
			return r ~= nil and r.settings ~= nil
		end

		function m.save(settings: any, done: (() -> ())?)
			local params = table.clone(settings)
			params.enabled = true
			act("save", params, function() if done then done() end end)
		end

		function m.disconnect()
			act("disconnect", { enabled = false }, function() m.screen:set(nil) end)
		end

		function m.share_clipboard(enabled: boolean)
			act("clipboard", { action = "clipboard", enabled = enabled }, function(reply: any)
				local now = table.clone(reply)
				now.vm = table.clone(reply.vm or {})
				now.vm.clipboard = enabled
				m.reply:set(now)
			end)
		end

		local function vm(): any
			local r = m.reply:get()
			return (r and r.vm) or {}
		end

		-- What it waits for that takes too long, or nil. (Windows takes its time now and then: three of its usual starts, a minute at least.)
		local function stuck_since(): number?
			local v = vm()
			if not v.step or v.stopping or m.busy:get() == "restart" then return nil end
			local limit = if v.step == "not answering" then 30 else math.max(60, 3 * (v.usualStart or 0))
			local since = (v.stepSince or clock:get()) + limit
			return if clock:get() >= math.max(since, patience:get()) then since else nil
		end

		-- "none" (not this project's), "checking", "stopped", "starting", "stuck", "running", "stopping" or "unavailable".
		function m.state(): string
			local r = m.reply:get()
			if not r then
				return "checking"
			elseif not r.settings then
				return "none"
			elseif not r.vm then
				return "checking"
			end
			local v, doing = r.vm, m.busy:get()
			if v.state ~= "stopped" and v.state ~= "unavailable" and (doing == "stop" or doing == "force_stop" or v.stopping) then
				return "stopping"
			elseif v.state == "stopped" then
				return if doing == "start" then "starting" else "stopped"
			elseif stuck_since() then
				return "stuck"
			elseif doing == "restart" or v.step then
				return "starting"
			end
			return tostring(v.state or "unavailable")
		end

		-- The chat this panel is in (its view says so): what it starts runs in that chat's folder.
		m.chat = nil :: string?
		-- Who has Windows, or nil: `mine` when it is `chat` (two panels side by side share this model), `kept` when the person gave it.
		function m.link(chat: string?): any?
			local l = (m.reply:get() or {}).link
			if not l then return nil end
			return { mine = l.chat == (chat or m.chat), title = l.title or AGENTS[l.agent or ""] or "Another chat", agent = l.agent, kept = l.kept == true, working = l.working == true }
		end
		function m.take(chat: string?)
			local to = chat or m.chat
			if to then act("link", { link = to }) end
		end
		function m.release()
			act("link", { link = "" })
		end

		-- Who and what a shutdown would cut off, asked in `chat` ("": in none).
		function m.cut_off(chat: string?): string
			local apps, l = m.overview().apps or {}, m.link(chat)
			local out = {}
			if l and l.working then
				table.insert(out, `{if l.mine then "This chat" else l.title} is working in it now and loses what it is doing there.`)
			end
			if #apps > 0 then
				table.insert(out, `{M.listed(apps)} will close. Save your work there first.`)
			end
			return if #out > 0 then table.concat(out, " ") else "Nothing is open in it."
		end

		-- The agent that uses it now.
		local function user(): any?
			local _ = changed:get()
			for _, s in steps do
				if s.who == "agent" and (s.running or clock:get() - s.at - (s.took or 0) / 1000 < USING) then
					return s
				end
			end
			return nil
		end

		-- The services Windows uses, as `is` says of each. (nil: not read yet.)
		local function services(is: (s: any) -> boolean): { string }?
			local _ = changed:get()
			if not services_known then return nil end
			local out: { string } = {}
			for _, s in runs do
				if s.wanted and is(s) then table.insert(out, s.name) end
			end
			return out
		end
		local function up(s: any): boolean
			return s.status == "running"
		end
		local function coming(s: any): boolean
			return not up(s) and (s.status == "restarting" or pending[s.id] ~= nil)
		end
		local function off(s: any): boolean
			return not up(s) and not coming(s)
		end
		-- An engine's words with its services' names for their ports.
		local function named(text: string): string
			return (string.gsub(text, "%d+", function(port: string): string?
				for _, s in runs do
					if table.find(served[s.id] or {}, tonumber(port) :: number) then return s.name end
				end
				return nil
			end))
		end
		-- What Windows reaches here now: its services, and servers started some other way.
		local function reached(): { string }?
			local out = services(up)
			if not out then return nil end
			local others = 0
			for _, port in vm().answering or {} do
				local known = false
				for _, s in runs do
					known = known or table.find(served[s.id] or {}, port) ~= nil
				end
				if not known then others += 1 end
			end
			if others > 0 then
				table.insert(out, if others == 1 then "1 other server" else `{others} other servers`)
			end
			return out
		end

		-- The panel's facts; what isn't known yet is nil.
		function m.overview(): any
			local v = vm()
			local health = v.health
			local memory, disk = health and health.memoryMB, health and health.diskGB
			return {
				apps = if health then M.apps(health.apps or {}) else nil,
				services = reached(),
				services_starting = services(coming),
				has_services = if services_known then #(services(function() return true end) or {}) > 0 else nil,
				with_services = services(off),
				cpu = health and health.cpuLoadPercent,
				memory = if memory then { used = (memory.total - memory.free) / 1024, total = memory.total / 1024 } else nil,
				disk = disk,
				step = if m.busy:get() == "restart" then "restarting" else v.step,
				step_since = if m.busy:get() == "restart" then m.began else v.stepSince,
				usual_start = v.usualStart,
				signed_in = v.signedIn,
				uptime = health and health.uptimeSeconds,
			}
		end

		local function services_context(): any
			return Project.services(zeron, m.chat, context.project) or context
		end
		-- Those Windows uses that are off, one after the other; `only` that one.
		function m.start_services(only: string?)
			local todo: { string } = {}
			for _, s in runs do
				if (s.wanted and off(s) and not only) or s.id == only then
					table.insert(todo, s.id)
					pending[s.id] = os.time()
				end
			end
			changed:set(changed:peek() + 1)
			local function start(i: number)
				read_at = 0
				if not todo[i] then return end
				zeron.workbench("ControlProjectTerminals", services_context(), { serviceId = todo[i], action = "start" }):after(function()
					start(i + 1)
				end, function(err: any)
					pending, read_at = {}, 0
					m.error:set(Project.message(err))
				end)
			end
			start(1)
		end
		-- The project's services as the settings list them, or nil.
		function m.services(): { any }?
			local _ = changed:get()
			return if services_known then runs else nil
		end

		-- What is wrong, worst first, each with what helps. (Ids stay the same while it stays wrong.)
		function m.problems(): { any }
			local out: { any } = {}
			local state = m.state()
			if state == "stuck" then
				table.insert(out, { id = "stuck", text = if vm().step == "not answering" then "Windows stopped answering" else `Windows is stuck at {vm().step}` })
			end
			local said = m.error:get()
			if said ~= "" then
				table.insert(out, { id = "action", text = said, dismiss = function() m.error:set("") end })
			end
			if state ~= "running" then
				return out
			end
			local v, now, _ = vm(), clock:get(), changed:get()
			-- (Lost for a moment, they come back by themselves.)
			if (v.tunnelError or "") ~= "" and cut_since and now - cut_since > 8 then
				table.insert(out, { id = "tunnel", text = `Some services aren't connected: {named(v.tunnelError)}`, action = { label = "Reconnect services", run = function() m.control("start") end } })
			end
			-- (What broke is a problem; what is merely off is said in passing.)
			for _, r in runs do
				if r.wanted and r.status == "failed" and not coming(r) then
					table.insert(out, { id = `service:{r.id}`, text = `{r.name} stopped with an error, so Windows can't reach it`, action = { label = `Start {r.name}`, run = function() m.start_services(r.id) end } })
				end
			end
			local down = services(function(r) return off(r) and r.status ~= "failed" end) or {}
			local all = services(function() return true end) or {}
			if #down > 0 then
				local some = `{table.concat(down, ", ", 1, math.max(1, #down - 1))}{if #down > 1 then ` and {down[#down]}` else ""}`
				table.insert(out, {
					id = "off", quiet = true,
					text = if #down == #all then "Services are off" else `{some} {if #down == 1 then "is" else "are"} off`,
					action = { label = if #down == 1 then `Start {down[1]}` else "Start services", run = function() m.start_services() end },
				})
			elseif services_known and #all == 0 and v.answering then
				for _, port in ((m.reply:get() or {}).settings or {}).toVm or {} do
					if not table.find(v.answering, port) then
						table.insert(out, { id = "off", quiet = true, text = "A server Windows uses is off" })
						break
					end
				end
			end
			local disk = v.health and v.health.diskGB
			if disk and disk.total > 0 and M.level(100 * (1 - disk.free / disk.total)) == "critical" then
				table.insert(out, { id = "disk", text = `Windows' disk is nearly full: {disk.free} GB left` })
			end
			return out
		end

		local grouped = ui.computed(function(): { any }
			local _ = changed:get()
			local all = table.clone(steps)
			for _, s in runs do
				if s.status == "failed" and s.since and s.wanted then
					table.insert(all, { id = `service:{s.id}:{s.since}`, at = s.since, who = "windows", kind = "service_stopped", service = s.name, output = s.cause })
				end
			end
			-- (Those of one second stay as the engine has them.)
			local order: { [any]: number } = {}
			for i, s in all do order[s] = i end
			table.sort(all, function(a: any, b: any): boolean
				return if a.at == b.at then order[a] < order[b] else a.at > b.at
			end)
			return M.lines(all, away:get())
		end)
		-- (What the clock decides, by itself: the list is made anew as it changes, not every second.)
		local stuck = ui.computed(function(): string
			local since = stuck_since()
			return if since then `{since}|{vm().step}` else ""
		end)
		local using = ui.computed(function(): string
			local by = if vm().state == "running" then user() else nil
			return if by then `{by.agent or ""}|{by.chat or ""}` else ""
		end)
		local timeline = ui.computed(function(): { any }
			local out, late, by = grouped:get(), stuck:get(), using:get()
			if late == "" and by == "" then return out end
			out = table.clone(out)
			if late ~= "" then
				local since, step = string.match(late, "^(%d+)|(.*)$")
				table.insert(out, 1, { id = "stuck", at = tonumber(since) or 0, who = "windows", kind = "stuck", command = step })
			end
			if by ~= "" then
				local agent, chat = string.match(by, "^(.-)|(.*)$")
				table.insert(out, 1, { id = "now", at = 0, now = true, who = "agent", agent = agent, name = AGENTS[agent or ""] or "An agent", kind = "using", chat = chat })
			end
			return out
		end)
		function m.timeline(): { any }
			return timeline:get()
		end

		-- A step whole: all it printed, and its picture.
		function m.step(id: string): any?
			return whole:get()[id]
		end
		function m.load_step(id: string)
			if whole:peek()[id] or string.find(id, ":", 1, true) or id == "now" or id == "stuck" then return end
			m.call("ControlProjectWindowsVm", { action = "step", command = id }):after(function(reply: any)
				local r = reply.result or {}
				local now = table.clone(whole:peek())
				now[id] = { id = id, output = r.output, image = if r.src then { src = r.src, width = r.width, height = r.height } else nil }
				whole:set(now)
			end, function() end)
		end

		-- start, stop, restart, force_stop, view, exec (starts Windows first when it's off) or launch.
		function m.control(action: string, command: string?)
			act(action, { action = action, command = command })
		end
		function m.start_and_open()
			read_at = 0
			act("start", { action = "start" }, function() m.control("view") end)
		end
		function m.keep_waiting()
			patience:set(os.time() + 120)
		end
		function m.send_files(paths: { string })
			act("send", { action = "send", paths = paths })
		end
		function m.get_files(path: string)
			act("get", { action = "get", command = path })
		end
		function m.attach_iso(path: string)
			act("media", { action = "media", command = path })
		end
		local function pick(title: string, multiple: boolean, done: ({ string }) -> ())
			ui.open_files({ title = title, multiple = multiple }):after(function(files: any)
				local paths = {}
				for _, file in files or {} do
					if file.path then table.insert(paths, file.path) end
				end
				if #paths > 0 then done(paths) end
			end, function(err: any) m.error:set(Project.message(err)) end)
		end
		function m.pick_files(done: ({ string }) -> ())
			pick("Send files to Windows", true, done)
		end
		function m.pick_iso(done: (string) -> ())
			pick("Attach an ISO to Windows", false, function(paths) done(paths[1]) end)
		end

		-- The screen, whole, in the message box of a chat.
		function m.picture_to_chat(session: string)
			act("picture", { action = "screenshot", attach = session })
		end
		function m.ask_agent(session: string)
			local step = vm().step or "starting"
			local how = if step == "not answering" then "was up but stopped answering" else `is stuck at {step}`
			zeron.compose(`The Windows VM {how}. Look at its screen (vm_screenshot), find out why, and get it running again.`, { session = session })
		end

		local function kept(reply: any)
			snaps:set(reply.result or {})
			snaps_at = os.time()
		end
		-- Read as they're looked at.
		function m.snapshots(): { any }
			if os.time() - snaps_at > 10 then
				snaps_at = os.time()
				ui.after(0, function()
					m.call("ControlProjectWindowsVm", { action = "snapshots" }):after(kept, function(err: any) m.error:set(Project.message(err)) end)
				end)
			end
			return snaps:get()
		end
		function m.snapshot(operation: string, name: string)
			act("snapshot", { action = "snapshot", command = operation, name = name }, kept)
		end

		-- The screen now, small; nothing comes when it didn't change. (The host keeps the picture under one `host:` name.)
		local function capture()
			if capturing then return end
			capturing = true
			m.call("ControlProjectWindowsVm", { action = "picture", command = mark }):after(function(reply: any)
				capturing = false
				m.screen_error:set("")
				local r = reply.result or {}
				mark = r.mark
				if r.src then m.screen:set(r) end
			end, function(err: any)
				capturing = false
				m.screen_error:set(Project.message(err))
			end)
		end

		local function read_services()
			reading, read_at = true, os.time()
			local function lost() reading = false end
			-- (Set up per folder, but one that runs for another of the project's folders is up for Windows too.)
			zeron.workbench("GetProjectTerminals", services_context(), {}):after(function(snapshot: any)
				zeron.workbench("ListActiveProjectServices", context, {}):after(function(active: any)
					reading = false
					local by: { [string]: any } = {}
					for _, run in snapshot.runs or {} do by[run.serviceId] = run end
					for _, one in active or {} do
						local before = by[one.run.serviceId]
						if not before or before.status ~= "running" then by[one.run.serviceId] = one.run end
					end
					local chosen = ((m.reply:peek() or {}).settings or {}).services
					-- (Its ports as last seen: a service has none once it stopped.)
					local out, ports = {}, table.clone(served)
					for _, s in (snapshot.config or {}).services or {} do
						local run = by[s.id] or {}
						local database = s.setupPrerequisite ~= nil
						local status = run.status or "stopped"
						local asked = pending[s.id]
						if asked and (status == "running" or os.time() - asked > 90 or (status == "failed" and (run.since or 0) >= asked)) then
							pending[s.id] = nil
						end
						table.insert(out, {
							id = s.id, name = s.name, status = status, since = run.since, cause = run.cause, database = database,
							wanted = if chosen then table.find(chosen, s.id) ~= nil else not database,
						})
						if #(run.ports or {}) > 0 then ports[s.id] = run.ports end
					end
					local now = ui.json.encode({ out, ports, pending })
					if now ~= services_said or not services_known then
						services_said, services_known = now, true
						served, runs = ports, out
						changed:set(changed:peek() + 1)
					end
				end, lost)
			end, lost)
		end
		function m.watch_services()
			if not reading and os.time() - read_at >= (if next(pending) then 1 else 5) then
				read_services()
			end
		end

		-- Once a second while the panel is in sight.
		function m.watching()
			local now = os.time()
			clock:set(now)
			-- (Which computer this is, is known only a moment after the app opens.)
			m.can_pick = true
			for _, d in zeron.devices():peek() or {} do
				if d.id == context.scope.device and d.here == false then
					m.can_pick = false
				end
			end
			if seen and now - seen > 60 then
				away:set({ from = seen, to = now })
			end
			seen = now
			local v = (m.reply:peek() or {}).vm or {}
			cut_since = if (v.tunnelError or "") == "" then nil else cut_since or now
			-- (Off, it shows the last picture: the desktop, not Windows' own "Shutting down". One that takes long shows why.)
			ending = if m.state() == "stopping" then ending or now else nil
			if (v.state == "running" or v.state == "starting") and not (ending and now - ending < 20) then
				capture()
			end
			m.watch_services()
		end

		return m
	end

	return M
end
