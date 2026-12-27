--!strict
-- The Windows VM tab beside a chat, on one page: what Windows is doing (its
-- screen, what's open, connected and used), what is wrong, one line each,
-- and what happened. The rest is behind the ··· button.
local Callout = require("@ds/banner").Callout
local Button = require("@ds/button")
local ContextMenu = require("@ds/context_menu")
local Dialog = require("@ds/dialog").Dialog
local EmptyState = require("@ds/empty_state")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local TextField = require("@ds/text_field")
local Chrome = require("@ds/pane")
local locale = require("@ds/locale")
local fm = require("./fork_motion")
local Project = require("./fork_project")
local Timeline = require("./timeline")

-- Where the page stops growing, and the widths its top goes by: the picture small beside the facts, then larger.
local PAGE, SMALL, LARGE = 960, 440, 600
-- Under this the bar keeps one button beside its menu.
local TIGHT = 420
local MENU = 232

local TITLES: { [string]: { any } } = {
	running = { "Windows is running", "$success" },
	starting = { "Windows is starting", "$warning" },
	stopping = { "Windows is shutting down", "$warning" },
	stopped = { "Windows is off", "$text.tertiary" },
	stuck = { "Windows is not up yet", "$danger" },
	frozen = { "Windows is not answering", "$danger" },
}

local function gb(n: number): string
	return if n < 10 then `{math.floor(n * 10 + 0.5) / 10}` else `{math.floor(n + 0.5)}`
end

return function(zeron: any, Model: any)
	local function listed(names: { string }): string
		if #names <= 2 then
			return table.concat(names, " and ")
		end
		return `{table.concat(names, ", ", 1, #names - 1)} and {names[#names]}`
	end

	local Pane = ui.component(function(p: any): Node
		local m = Model.get(p.context)
		local here = zeron.context("session")
		local chat: string? = here and here.id
		-- (Services start in its folder, and it's the one Windows is given to.)
		m.chat = chat
		local command = ui.use_state("")
		local opened = ui.use_state({} :: { [string]: boolean })
		local box = ui.ref()
		local clock = ui.use_state(os.time())
		ui.after(0, function()
			m.refresh()
		end)
		ui.every(1000, function()
			if Project.showing(zeron, box) then
				m.poll()
				m.watching()
				clock:set(os.time())
			end
		end)

		local function now(): any
			return m.overview() or {}
		end
		local function busy(): boolean
			return m.busy:get() ~= ""
		end
		local function is(...: string): () -> boolean
			local any_of = { ... }
			return function(): boolean
				return table.find(any_of, m.state()) ~= nil
			end
		end
		local function act(action: string): () -> ()
			return function()
				m.control(action)
			end
		end
		local function settings()
			zeron.open { settings = `project:{m.context.project}` }
		end
		-- (Not measured yet: as wide as the panel usually is.)
		local function wide(): number
			local w = box.width or 0
			return if w > 0 then w else 650
		end

		-- What's typed or picked for an action, each in its own small dialog.
		local asks: { [string]: any } = {}
		for _, name in { "stop", "force_stop", "restart", "launch", "send", "get", "iso", "snapshots", "take" } do
			asks[name] = ui.use_state(false)
		end
		local function open(name: string): () -> ()
			return function()
				asks[name]:set(true)
			end
		end
		local function confirm(name: string, title: string, label: string, body: () -> string, danger: boolean?): Node
			return Dialog { open = asks[name], title = title, body = body, tone = if danger then "danger" else nil, confirm = { label = label, on_click = act(name) } }
		end
		local function typed(name: string, title: string, field: string, example: string, label: string, run: (text: string) -> ()): Node
			local text = ui.use_state("")
			local function go()
				local said = string.match(text:peek(), "^%s*(.-)%s*$") or ""
				if said ~= "" then
					asks[name]:set(false)
					text:set("")
					run(said)
				end
			end
			return Dialog {
				open = asks[name],
				title = title,
				confirm = {
					label = label,
					on_click = go,
					disabled = function(): boolean
						return not string.find(text:get(), "%S")
					end,
				},
				build = function(): Node
					return TextField { value = text, label = field, placeholder = example, w_full = true, autofocus = true, on_commit = go }
				end,
			}
		end
		-- Who and what a shutdown would cut off.
		local function cut_off(): string
			local o, l = now(), m.link(chat)
			local out = {}
			if l and l.working then
				table.insert(out, `{if l.mine then "This chat" else l.title} is working in it now and loses what it is doing there.`)
			end
			if #(o.apps or {}) > 0 then
				table.insert(out, `{listed(o.apps)} will close. Save your work there first.`)
			end
			return if #out > 0 then table.concat(out, " ") else "Nothing is open in it."
		end

		-- One chat at a time has Windows: another one's is asked for first if that chat is in it now.
		-- (In the bar while there's room: off, its start buttons take that.)
		local function take_in_bar(): boolean
			local l = m.link(chat)
			return l ~= nil and not l.mine and chat ~= nil and m.state() == "running" and wide() >= TIGHT
		end
		local function take()
			local l = m.link(chat)
			if l and not l.mine and l.working then
				asks.take:set(true)
			else
				m.take(chat)
			end
		end

		local function send()
			if m.can_pick == false then
				asks.send:set(true)
			else
				m.pick_files(m.send_files)
			end
		end
		local function attach()
			if m.can_pick == false then
				asks.iso:set(true)
			else
				m.pick_iso(m.attach_iso)
			end
		end

		local open_menu: any = nil
		local menu_at = ui.ref()
		local function more(): Node
			return ContextMenu {
				width = MENU,
				hook = function(show: any)
					open_menu = show
				end,
				items = function(): { any }
					local state = m.state()
					local on, off = state == "running", state == "stopped"
					local wait = m.busy:peek() ~= ""
					local vm = (m.reply:peek() or {}).vm or {}
					local out: { any } = {}
					if off and wide() < TIGHT then
						table.insert(out, { icon = "monitor", label = "Start without opening", disabled = wait, on_select = act("start") })
					end
					if state == "starting" or state == "stopping" or (state == "stuck" and wide() < TIGHT) then
						table.insert(out, { icon = "stop", label = "Force stop…", danger = true, on_select = open("force_stop") })
					else
						table.insert(out, { icon = "refresh", label = "Restart Windows…", disabled = wait or not on, on_select = open("restart") })
					end
					table.insert(out, { icon = "download", label = "Get files…", disabled = wait or not on, on_select = open("get") })
					table.insert(out, {
						icon = "clipboard",
						label = "Share clipboard",
						disabled = wait,
						checked = function(): boolean
							return vm.clipboard == true
						end,
						on_select = function()
							m.share_clipboard(vm.clipboard ~= true)
						end,
					})
					table.insert(out, { icon = "plug-circle", label = "Reconnect services", disabled = wait or not on, on_select = act("start") })
					table.insert(out, { icon = "archive-minimalistic", label = "Attach ISO…", disabled = wait or not on, on_select = attach })
					table.insert(out, { icon = "restart", label = "Snapshots…", disabled = if off then wait else "Only while Windows is off", on_select = open("snapshots") })
					table.insert(out, { separator = true })
					local l = m.link(chat)
					if l and l.mine then
						table.insert(out, { icon = "close", label = "Release", on_select = m.release })
					elseif chat ~= nil and not take_in_bar() then
						table.insert(out, { icon = "pin", label = if l then "Use it in this chat" else "Keep for this chat", on_select = take })
					end
					table.insert(out, { icon = "settings", label = "Settings", on_select = settings })
					return out
				end,
				IconButton {
					ref = menu_at,
					icon = "more-horizontal",
					label = "More",
					size = "sm",
					tone = "quiet",
					on_click = function()
						local el = menu_at:peek()
						if open_menu and el and el.x and el.y then
							-- (Its end under the button's: over the panel, not the chat.)
							open_menu(el.x + (el.width or 24) - MENU, el.y + (el.height or 24) + 4)
						end
					end,
				},
			}
		end

		local function roomy(): boolean
			return wide() >= TIGHT
		end

		local function bar(state: string): Node
			local look = TITLES[if state == "stuck" and now().step == "not answering" then "frozen" else state] or TITLES.starting
			local buttons: { Node } = {
				ui.show(take_in_bar, function(): Node
					return Button { "Use it in this chat", tone = "ghost", size = "sm", on_click = take }
				end),
			}
			if state == "running" then
				table.insert(buttons, Button { "Shut down…", tone = "ghost", size = "sm", disabled = busy, on_click = open("stop") })
			elseif state == "stopped" then
				table.insert(buttons, ui.show(roomy, function(): Node
					return Button { "Start", tone = "secondary", size = "sm", disabled = busy, on_click = act("start") }
				end))
				table.insert(buttons, Button { "Start and open desktop", tone = "primary", size = "sm", disabled = busy, on_click = m.start_and_open })
			elseif state == "stuck" then
				table.insert(buttons, ui.show(roomy, function(): Node
					return Button { "Force stop…", tone = "ghost", size = "sm", on_click = open("force_stop") }
				end))
				table.insert(buttons, Button { "Keep waiting", tone = "primary", size = "sm", on_click = m.keep_waiting })
			end
			return Chrome.Toolbar {
				if state == "stuck"
					then ui.div { shrink = 0, color = look[2], Icon { name = "danger-triangle", size = 16 } }
					else ui.div { w = 8, h = 8, shrink = 0, rounded = "$radius.full", bg = look[2] },
				ui.text { look[1], shrink = 1, min_w = 0, truncate = true, heading = 1, weight = "$font.weight.semibold", text_size = "$font.size.md", color = "$text.primary" },
				Chrome.Meta {
					function(): string
						local doing = m.busy:get()
						-- (Starting and stopping say themselves.)
						if doing ~= "" and not (state ~= "running" and state ~= "stopped") then
							return (Model.BUSY :: any)[doing] or "Working…"
						end
						local l = m.link(chat)
						return if l and roomy() then `used by {if l.mine then "this chat" else l.title}` else ""
					end,
				},
				Chrome.Space(),
				ui.row { shrink = 0, gap = "$space.1", items = "center", table.unpack(buttons) },
				more(),
			}
		end

		-- Its screen as last seen, dark while it's off.
		local function screen(): Node
			local function lit(): boolean
				return m.state() ~= "stopped"
			end
			return ui.div {
				relative = true,
				shrink = 0,
				w = function(): any
					local w = wide()
					return if w >= 900 then 400 elseif w >= LARGE then 300 elseif w >= SMALL then 212 else "100%"
				end,
				aspect = 1.6,
				rounded = "$radius.lg",
				border = 1,
				border_color = "$border",
				bg = "$surface.sunken",
				overflow = "hidden",
				ui.show(function(): boolean
					return m.screen:get() ~= nil
				end, function(): Node
					return ui.image {
						src = function(): string
							local s = m.screen:get()
							return if s then s.src else ""
						end,
						label = "Windows' screen",
						w_full = true,
						h_full = true,
						fit = "contain",
						opacity = function(): number
							return if lit() then 1 else 0.25
						end,
					}
				end, function(): Node
					return ui.column {
						w_full = true,
						h_full = true,
						items = "center",
						justify = "center",
						gap = "$space.2",
						color = "$text.tertiary",
						Icon { name = "monitor", size = 20 },
						ui.text {
							function(): string
								if not lit() then
									return ""
								end
								return if m.screen_error:get() ~= "" then "No picture of the screen" else "Getting the picture…"
							end,
							text_size = "$font.size.sm",
							color = "$text.tertiary",
						},
					}
				end),
				ui.show(is("running", "starting"), function(): Node
					return ui.div {
						absolute = true,
						right = 8,
						bottom = 8,
						Button {
							"Open desktop",
							Icon { name = "arrow-up-right", size = 14 },
							tone = "primary",
							size = "sm",
							disabled = function(): boolean
								return m.busy:get() == "view"
							end,
							on_click = act("view"),
						},
					}
				end),
			}
		end

		local function fact(name: string, read: () -> string?, ink: (() -> string)?): Node
			return ui.row {
				w_full = true,
				h = 26,
				gap = "$space.3",
				items = "center",
				ui.text { name, w = 56, shrink = 0, text_size = "$font.size.md", color = "$text.tertiary" },
				ui.text {
					function(): string
						return read() or "…"
					end,
					literal = true,
					grow = 1,
					min_w = 0,
					truncate = true,
					tabular = true,
					text_size = "$font.size.md",
					color = ink or "$text.primary",
				},
			}
		end
		local function facts(): Node
			return ui.column {
				w_full = true,
				fact("Apps", function(): string?
					local apps = now().apps
					return if not apps then nil elseif #apps == 0 then "None open" else table.concat(apps, ", ")
				end),
				fact("Services", function(): string?
					local o = now()
					if o.has_services == false then
						return "None set up"
					elseif not o.services then
						return nil
					end
					local out = table.clone(o.services)
					if #(o.services_starting or {}) > 0 then
						table.insert(out, `{listed(o.services_starting)} starting…`)
					end
					return if #out == 0 then "Off" else table.concat(out, ", ")
				end),
				fact("Load", function(): string?
					local o = now()
					local out = {}
					if o.cpu then
						table.insert(out, `CPU {math.floor(o.cpu + 0.5)}%`)
					end
					if o.memory and (o.memory.total or 0) > 0 then
						table.insert(out, `memory {gb(o.memory.used or 0)} of {gb(o.memory.total)} GB`)
					end
					return if #out > 0 then table.concat(out, ", ") else nil
				end),
				fact("Disk", function(): string?
					local disk = now().disk
					return if disk and disk.free then `{gb(disk.free)} GB free` else nil
				end, function(): string
					local disk = now().disk
					local level = if disk and (disk.total or 0) > 0 then Model.level(100 * (1 - (disk.free or 0) / disk.total)) else "normal"
					return if level == "critical" then "$danger" elseif level == "warning" then "$warning" else "$text.primary"
				end),
			}
		end

		local function buttons(): Node
			return ui.row {
				w_full = true,
				gap = "$space.2",
				flex_wrap = true,
				Button { "Start app…", tone = "secondary", size = "sm", disabled = busy, on_click = open("launch") },
				Button { "Send files…", tone = "secondary", size = "sm", disabled = busy, on_click = send },
				if chat
					then Button {
						"Picture to chat",
						tone = "secondary",
						size = "sm",
						disabled = function(): boolean
							return busy() or m.screen:get() == nil
						end,
						on_click = function()
							m.picture_to_chat(chat)
						end,
					}
					else nil,
			}
		end

		local function says(text: () -> string, ink: string?): Node
			return ui.text { text, literal = true, wrap = true, w_full = true, text_size = "$font.size.md", line_height = "$font.line.md", color = ink or "$text.secondary" }
		end

		-- Beside the screen: what there is to know of it now.
		local function beside(state: string): Node
			if state == "running" then
				return ui.column {
					w_full = true,
					h_full = true,
					facts(),
					ui.show(function(): boolean
						return wide() >= LARGE
					end, function(): Node
						return ui.column { w_full = true, grow = 1, justify = "end", pt = "$space.2", buttons() }
					end),
				}
			elseif state == "stopped" then
				return says(function(): string
					local o = now()
					local out = { if o.usual_start then `Takes about {math.max(5, math.floor(o.usual_start / 5 + 0.5) * 5)} seconds to start.` else "An agent starts it by itself when it needs it." }
					if #(o.with_services or {}) > 0 then
						table.insert(out, `Starts {listed(o.with_services)} too.`)
					end
					return table.concat(out, " ")
				end)
			elseif state == "stuck" then
				return ui.column {
					w_full = true,
					gap = "$space.3",
					says(function(): string
						local o = now()
						local since = if o.step_since then math.max(1, (clock:get() - o.step_since) // 60) else nil
						local long = if since then ` for {since} {if since == 1 then "minute" else "minutes"}` else ""
						if o.step == "not answering" then
							return `It was up, but hasn't answered{long}. Its screen may show why.`
						end
						return `Stuck at {o.step or "starting"}{long}. Its screen shows why.`
					end, "$text.primary"),
					ui.row {
						gap = "$space.2",
						flex_wrap = true,
						Button { "Open desktop", tone = "secondary", size = "sm", disabled = busy, on_click = act("view") },
						if chat
							then Button {
								"Ask the agent",
								tone = "secondary",
								size = "sm",
								on_click = function()
									m.ask_agent(chat)
								end,
							}
							else nil,
					},
				}
			elseif state == "stopping" then
				return says(function(): string
					return "Windows is closing its apps."
				end)
			end
			return says(function(): string
				local o = now()
				local step = o.step or "starting"
				local out = `{string.upper(string.sub(step, 1, 1))}{string.sub(step, 2)}`
				if o.step_since then
					out ..= `, {locale.elapsed(clock:get() - o.step_since)}`
				end
				return out .. (if o.usual_start then `. It usually takes about {math.max(5, math.floor(o.usual_start / 5 + 0.5) * 5)} seconds.` else ".")
			end)
		end

		-- (Going off, Windows takes no commands.)
		local function deaf(): boolean
			return busy() or m.state() == "stopping"
		end
		local function run()
			local text = command:peek()
			if string.find(text, "%S") and not deaf() then
				command:set("")
				m.control("exec", text)
			end
		end
		-- What the person just ran opens as it ends: its answer is what they wait for. So does what they fetched: it says where it is.
		local waiting: { kind: string, at: number }? = nil
		ui.effect(function()
			local doing = m.busy:get()
			if doing == "exec" or doing == "get" then
				waiting = waiting or { kind = doing, at = os.time() }
			end
			local w = waiting
			if not w then
				return
			end
			for _, e in m.timeline() do
				if e.at and e.at < w.at - 1 and not e.now then
					break
				end
				if e.who == "you" and e.kind == w.kind and not e.running and doing == "" then
					waiting = nil
					if (e.output or "") ~= "" then
						local all = table.clone(opened:peek())
						all[e.id] = true
						opened:set(all)
						m.load_step(e.id)
					end
					return
				end
			end
		end)

		local picked, going_back, deleting = ui.use_state(""), ui.use_state(false), ui.use_state(false)
		local function snapshots(): Node
			local name = ui.use_state("")
			local function save()
				local said = string.match(name:peek(), "^%s*(.-)%s*$") or ""
				if said ~= "" and not busy() then
					name:set("")
					m.snapshot("save", said)
				end
			end
			return ui.column {
				w_full = true,
				gap = "$space.2",
				ui.each(ui.computed(function(): { any }
					return m.snapshots() or {}
				end), function(s: any): Node
					return ui.row {
						w_full = true,
						h = "$zeron.size.row",
						gap = "$space.2",
						items = "center",
						ui.text { s.name, literal = true, min_w = 0, truncate = true, text_size = "$font.size.md", color = "$text.primary" },
						ui.text { if s.at then locale.ago(os.time() - s.at) else "", literal = true, grow = 1, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
						Button {
							"Go back…",
							label = `Go back to {s.name}`,
							tone = "ghost",
							size = "sm",
							disabled = busy,
							on_click = function()
								picked:set(s.name)
								going_back:set(true)
							end,
						},
						IconButton {
							icon = "trash-bin-minimalistic",
							label = `Delete {s.name}`,
							size = "sm",
							tone = "quiet",
							disabled = busy,
							on_click = function()
								picked:set(s.name)
								deleting:set(true)
							end,
						},
					}
				end, {
					key = function(s: any): string
						return s.name
					end,
				}),
				TextField {
					value = name,
					name = "Name of the new snapshot",
					placeholder = "Name of the new snapshot",
					w_full = true,
					on_commit = save,
					trailing = Button { "Save", tone = "secondary", size = "sm", disabled = busy, on_click = save },
				},
				ui.show(function(): boolean
					return m.busy:get() == "snapshot"
				end, function(): Node
					return Project.loading(Model.BUSY.snapshot)
				end),
			}
		end

		-- What is wrong, a line each. (What it does is asked for again as it's pressed: a list keeps no functions.)
		local wrong = ui.computed(function(): { any }
			local out = {}
			for _, said in m.problems() do
				-- (The bar and the words beside the screen say that one.)
				if said.id ~= "stuck" then
					table.insert(out, { id = said.id, quiet = said.quiet == true, text = said.text, label = if said.action then said.action.label else nil, dismiss = said.dismiss ~= nil })
				end
			end
			return out
		end)
		local function problem(id: string): any?
			for _, said in m.problems() do
				if said.id == id then
					return said
				end
			end
			return nil
		end

		local function page(): Node
			return ui.column {
				w_full = true,
				h_full = true,
				min_h = 0,
				ui.presence(m.state, bar, { w_full = true, shrink = 0 }),
				ui.scroll {
					w_full = true,
					grow = 1,
					min_h = 0,
					items = "center",
					ui.column {
						w_full = true,
						max_w = PAGE,
						px = "$space.3",
						pt = "$space.4",
						pb = "$space.3",
						gap = "$space.3",
						ui.row {
							w_full = true,
							px = "$space.1",
							gap = "$space.4",
							items = "stretch",
							flex_wrap = true,
							screen(),
							ui.presence(m.state, beside, { grow = 1, basis = 0, min_w = 190 }),
						},
						ui.show(function(): boolean
							return m.state() == "running" and wide() < LARGE
						end, function(): Node
							return ui.div { w_full = true, px = "$space.1", buttons() }
						end),
						fm.each(wrong, function(said: any): string
							-- (A row stays as it was made: other words are another row.)
							return `{said.id}:{said.quiet}:{said.text}:{said.label or ""}`
						end, function(said: any): Node
							local function act_on()
								local now = problem(said.id)
								if now and now.action then
									now.action.run()
								end
							end
							-- Nothing broke: a line in passing.
							if said.quiet then
								return ui.row {
									w_full = true,
									min_h = "$zeron.size.row",
									px = "$space.2",
									gap = "$space.3",
									items = "center",
									ui.text { said.text, literal = true, grow = 1, min_w = 0, truncate = true, text_size = "$font.size.md", color = "$text.tertiary" },
									if said.label then Button { said.label, tone = "secondary", size = "sm", disabled = busy, on_click = act_on } else nil,
								}
							end
							return ui.div {
								w_full = true,
								pb = "$space.1",
								Callout {
									tone = "danger",
									title = said.text,
									action = if said.label
										then {
											label = said.label,
											on_click = act_on,
										}
										else nil,
									on_dismiss = if said.dismiss
										then function()
											local now = problem(said.id)
											if now and now.dismiss then
												now.dismiss()
											end
										end
										else nil,
								},
							}
						end, { w_full = true }),
						Timeline.view(zeron, m, opened, busy, clock, roomy),
					},
				},
				ui.div {
					w_full = true,
					max_w = PAGE,
					self = "center",
					shrink = 0,
					px = "$space.3",
					py = "$space.2",
					TextField {
						value = command,
						name = "Run a command in Windows",
						placeholder = function(): string
							local state = m.state()
							return if state == "running" then "Run a command in Windows" elseif state == "stopped" then "Run a command: starts Windows first" elseif state == "stopping" then "Windows is shutting down" else "Run a command once Windows is up"
						end,
						icon = "terminal",
						w_full = true,
						on_commit = run,
						trailing = Button {
							"Run",
							label = "Run in PowerShell",
							tone = "secondary",
							size = "sm",
							busy = function(): boolean
								return m.busy:get() == "exec"
							end,
							disabled = deaf,
							on_click = run,
						},
					},
				},
				confirm("stop", "Shut Windows down?", "Shut down", cut_off),
				Dialog {
					open = asks.take,
					title = "Use Windows in this chat?",
					body = function(): string
						local l = m.link(chat)
						return `{if l then l.title else "Another chat"} is working in Windows now and loses it.`
					end,
					confirm = { label = "Use it in this chat", on_click = function()
							m.take(chat)
						end },
				},
				confirm("restart", "Restart Windows?", "Restart", cut_off),
				confirm("force_stop", "Force Windows to stop?", "Force stop", function(): string
					return "This is like pulling the plug: unsaved work is lost. If its screen shows updates, let them finish first."
				end, true),
				typed("launch", "Start an app in Windows", "App or command", "notepad", "Start", function(text: string)
					m.control("launch", text)
				end),
				typed("get", "Get files from Windows", "File or folder in Windows", "C:\\Users\\dev\\Desktop\\report.txt", "Get", m.get_files),
				typed("send", "Send files to Windows", "File on this computer", "~/Downloads/setup.exe", "Send", function(text: string)
					m.send_files({ text })
				end),
				typed("iso", "Attach an ISO to Windows", "ISO on this computer", "~/Downloads/drivers.iso", "Attach", m.attach_iso),
				Dialog {
					open = asks.snapshots,
					title = "Snapshots",
					body = "A snapshot keeps Windows as it is now. Going back to one drops everything after it.",
					cancel = "Close",
					build = snapshots,
				},
				Dialog {
					open = going_back,
					title = function(): string
						return `Go back to {picked:get()}?`
					end,
					body = "Everything in Windows after that snapshot is lost.",
					tone = "danger",
					confirm = {
						label = "Go back",
						on_click = function()
							asks.snapshots:set(false)
							m.snapshot("restore", picked:peek())
						end,
					},
				},
				Dialog {
					open = deleting,
					title = function(): string
						return `Delete {picked:get()}?`
					end,
					body = "Windows stays as it is, but can't go back to that snapshot any more.",
					tone = "danger",
					confirm = {
						label = "Delete",
						on_click = function()
							m.snapshot("delete", picked:peek())
						end,
					},
				},
			}
		end

		return ui.div {
			ref = box,
			w_full = true,
			h_full = true,
			min_h = 0,
			ui.presence(function(): string
				local state = m.state()
				if m.reply:get() == nil and m.error:get() ~= "" then
					return "unread"
				end
				return if state == "none" or state == "checking" or state == "unavailable" then state else "page"
			end, function(kind: string): Node
				if kind == "page" then
					return page()
				elseif kind == "unread" then
					return Project.unread(m, "monitor", "Couldn't read the Windows VM")
				elseif kind == "checking" then
					return EmptyState { icon = "monitor", size = "sm", fill = true, title = "Looking at Windows…" }
				elseif kind == "none" then
					local r = m.reply:peek()
					local possible = not (r and r.available == false)
					return EmptyState {
						icon = "monitor",
						size = "sm",
						fill = true,
						title = "No Windows VM for this project",
						body = if possible then "Connect one to give this project's agents a Windows machine." else "The Windows VM isn't set up on this machine yet (scripts/winvm).",
						action = { label = "Connect in settings", on_click = settings },
					}
				end
				return EmptyState {
					icon = "danger-triangle",
					size = "sm",
					fill = true,
					title = "Windows can't be used now",
					body = function(): string
						local vm = (m.reply:get() or {}).vm or {}
						return if vm.error and vm.error ~= "" then vm.error else "The VM can't be used on this machine yet."
					end,
					action = Project.again(m),
				}
			end, fm.swap { w_full = true, h_full = true }),
		}
	end)

	return Project.panel(Model, Pane, "monitor", "Open a chat in a project to see its Windows VM.")
end
