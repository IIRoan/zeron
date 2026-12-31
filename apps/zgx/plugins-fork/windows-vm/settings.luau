--!strict
-- How a project uses the Windows VM, a section of its page in Settings →
-- Projects: which of its services start with Windows and are reached from
-- it, which other ports cross, whether its viewer opens. The VM itself is
-- one machine (scripts/winvm); a project connects to it.
local Button = require("@ds/button")
local Dialog = require("@ds/dialog").Dialog
local TextField = require("@ds/text_field")
local Switch = require("@ds/switch")
local Settings = require("@ds/settings")
local Project = require("./fork_project")
local fm = require("./fork_motion")
local Notice = require("./fork_notice")

return function(zeron: any, Model: any)
	-- What the VM is to this project now, in a line.
	local function status(m: any): string
		local busy = m.busy:get()
		if busy ~= "" then
			return (Model.BUSY :: any)[busy] or "Working…"
		end
		local r = m.reply:get()
		if not r then
			return "Reading the project's Windows VM…"
		end
		if not r.settings then
			return if r.available
				then "Off · this project's agents have no Windows VM."
				else "The Windows VM isn't set up on this machine yet (scripts/winvm)."
		end
		local vm = r.vm or {}
		local line
		if vm.state == "running" then
			local names = m.overview().services or {}
			line = if #names == 0
				then "Connected · the VM is running. None of this project's services is on."
				else `Connected · the VM is running and reaches {table.concat(names, ", ")}.`
		elseif vm.state == "starting" then
			line = "Connected · the VM is starting…"
		elseif vm.state == "stopped" then
			line = "Connected · the VM is stopped. Start it here, or an agent starts it when it needs it."
		else
			line = "Connected · the VM can't be used on this machine yet."
		end
		return line
	end

	return ui.component(function(p: any): Node
		local m = p.model
		local auto_ports = ui.use_state(true)
		local to_vm = ui.use_state("")
		local from_vm = ui.use_state("")
		-- Ids of the services Windows uses; nil: all of them.
		local chosen = ui.use_state(nil :: { string }?)
		-- Whether the services `zeron vm enable --start-with` named still start Windows.
		local starters = ui.use_state(true)
		local viewer = ui.use_state(true)
		local clipboard = ui.use_state(true)
		local problem = ui.use_state("")
		local stopping = ui.use_state(false)
		local box = ui.ref()
		-- Filled once the reply comes (and after a save answers), never
		-- under the person's typing.
		local filled = false

		local function fill(settings: any?)
			auto_ports:set(not settings or settings.autoPorts ~= false)
			to_vm:set(zeron.ports.format(settings and settings.toVm))
			from_vm:set(zeron.ports.format(settings and settings.fromVm))
			chosen:set(settings and settings.services)
			starters:set(true)
			viewer:set(not settings or settings.viewer ~= false)
		end

		ui.after(0, function()
			m.error:set("")
			m.refresh()
		end)
		ui.effect(function()
			local r = m.reply:get()
			if r and r.vm and m.busy:get() ~= "clipboard" then
				clipboard:set(r.vm.clipboard ~= false)
			end
			if r and not filled then
				filled = true
				fill(r.settings)
			end
		end)
		ui.every(1000, function()
			if Project.showing(zeron, box) then
				m.poll()
				m.watch_services()
			end
		end)

		local function save()
			problem:set("")
			-- (A frame later: the same problem said again opens again.)
			ui.after(0, function()
				local into, into_error = zeron.ports.parse(to_vm:peek())
				if not into then
					problem:set(`More ports into the VM: {into_error}`)
					return
				end
				local out, out_error = zeron.ports.parse(from_vm:peek())
				if not out then
					problem:set(`Ports from the VM: {out_error}`)
					return
				end
				m.save({
					autoPorts = auto_ports:peek(),
					toVm = into,
					fromVm = out,
					services = chosen:peek(),
					startWith = if starters:peek() then ((m.reply:peek() or {}).settings or {}).startWith or {} else {},
					viewer = viewer:peek(),
				}, function()
					filled = false
				end)
			end)
		end

		local function running(): boolean
			local s = m.state()
			return s == "running" or s == "starting"
		end
		local function busy(): boolean
			return m.busy:get() ~= ""
		end

		local function field(label: string, value: any, placeholder: string, hint: string): Node
			return Settings.Row {
				label = label,
				description = hint,
				stacked = true,
				control = TextField { value = value, name = label, placeholder = placeholder, w_full = true, font = "$font.mono" },
			}
		end
		local function switch(label: string, value: any, hint: string): Node
			return Settings.Row { label = label, description = hint, control = Switch { value = value, label = label } }
		end

		-- One switch per service: on, it starts with Windows, which reaches it by the same address as here.
		local function apps(): { any }
			local out = {}
			for _, s in m.services() or {} do
				if not s.database then table.insert(out, { id = s.id, name = s.name }) end
			end
			return out
		end
		local function service(s: any): Node
			local on = ui.use_state(true)
			ui.effect(function()
				local ids = chosen:get()
				on:set(ids == nil or table.find(ids, s.id) ~= nil)
			end)
			return Settings.Row {
				label = `Start {s.name} with Windows`,
				control = Switch {
					value = on,
					label = `Start {s.name} with Windows`,
					on_change = function(now: boolean)
						local ids, all = {}, true
						for _, other in apps() do
							local want = if other.id == s.id then now else chosen:peek() == nil or table.find(chosen:peek() :: { string }, other.id) ~= nil
							if want then table.insert(ids, other.id) else all = false end
						end
						chosen:set(if all then nil else ids)
					end,
				},
			}
		end

		-- (Only turned off here: `zeron vm enable` names them.)
		local function start_with(): { any }
			local names = ((m.reply:get() or {}).settings or {}).startWith or {}
			return if #names > 0 then { { id = "start-with", names = Model.listed(names) } } else {}
		end

		return Settings.Section {
			title = "Windows VM",
			description = "Give this project a Windows machine. Agents use it through their tools (vm_exec, vm_screenshot, …), starting it when they need it.",
			ui.column {
				id = "windows-vm-settings",
				ref = box,
				w_full = true,
				gap = "$space.3",
				ui.text {
					function()
						return status(m)
					end,
					px = Settings.inset(),
					wrap = true,
					color = "$text.secondary",
					text_size = "$font.size.sm",
				},
				Settings.Group {
					Settings.Row {
						label = "Share clipboard with Windows VM",
						description = "Share copied text and URLs in both directions. Applies immediately to this machine's shared VM for every project.",
						control = Switch {
							value = clipboard,
							label = "Share clipboard with Windows VM",
							on_change = function(on: boolean)
								if m.busy:peek() ~= "" then
									local r = m.reply:peek()
									clipboard:set(not r or not r.vm or r.vm.clipboard ~= false)
									return
								end
								m.share_clipboard(on)
							end,
						},
					},
					fm.each(ui.computed(apps), function(s: any): any return s.id end, service),
					fm.each(ui.computed(start_with), function(s: any): any return s.id end, function(s: any): Node
						return switch(`Start Windows with {s.names}`, starters, "Starting a service named here also starts Windows. Only zeron vm enable adds more.")
					end),
					switch(
						"Connect this project's servers automatically",
						auto_ports,
						"A server this project starts (in any worktree, or in its sandbox) reaches Windows on its own port."
					),
					field("More ports into the VM", to_vm, "3000, 3001", "Ports of this machine Windows reaches as its own localhost."),
					field("Ports from the VM", from_vm, "None", "Ports of a server in Windows this machine reaches."),
					switch("Open the viewer when the VM starts", viewer, "Windows' screen in a window of its own on this machine."),
				},
				ui.row {
					w_full = true,
					px = Settings.inset(),
					gap = "$space.2",
					items = "center",
					flex_wrap = true,
					fm.fade(m.connected, Button { "Disconnect", tone = "ghost", size = "sm", disabled = busy, on_click = m.disconnect }),
					ui.div { grow = 1 },
					Notice {
						id = "windows-vm-settings-problem",
						items = function()
							local said = problem:get()
							if said ~= "" then
								return { { title = "Check the settings", body = said, dismiss = function() problem:set("") end } }
							end
							local out: { any } = Project.problem(m, "Couldn't finish in Windows", "Couldn't read the Windows VM")
							local r = m.reply:get()
							local why = r and r.vm and r.vm.error
							if why and why ~= "" then
								table.insert(out, { title = "Windows VM unavailable", body = tostring(why) })
							end
							table.insert(out, Model.tunnel_problem(m))
							return out
						end,
						eager = function()
							return problem:get() ~= "" or m.asked()
						end,
						since = function()
							return if problem:get() ~= "" then nil else m.began
						end,
					},
					fm.fade(function()
						return m.connected() and running()
					end, ui.row {
						gap = "$space.2",
						Button {
							"Reconnect services",
							tone = "secondary",
							size = "sm",
							disabled = busy,
							on_click = function()
								m.control("start")
							end,
						},
						Button {
							"Open viewer",
							tone = "secondary",
							size = "sm",
							disabled = busy,
							on_click = function()
								m.control("view")
							end,
						},
						Button {
							"Stop VM…",
							tone = "secondary",
							size = "sm",
							disabled = busy,
							on_click = function()
								stopping:set(true)
							end,
						},
					}),
					fm.fade(function()
						return m.connected() and not running()
					end, Button {
						"Start VM",
						tone = "secondary",
						size = "sm",
						disabled = busy,
						on_click = function()
							m.control("start")
						end,
					}),
					Button {
						function()
							return if m.connected() then "Apply" else "Connect"
						end,
						size = "sm",
						busy = function()
							return m.busy:get() == "save"
						end,
						disabled = function()
							local r = m.reply:get()
							return busy() or r == nil or (not r.available and not r.settings)
						end,
						on_click = save,
					},
				},
			},
			Dialog {
				open = stopping,
				title = "Shut Windows down?",
				body = function(): string
					return m.cut_off("")
				end,
				confirm = { label = "Shut down", on_click = function()
						m.control("stop")
					end },
			},
		}
	end)
end
