--!strict
-- The sandbox tab beside a chat: the project's container, what it reaches
-- and publishes, its build's progress and log, and Rebuild (which asks
-- first: it stops what runs in the container and takes minutes).
local Button = require("@ds/button")
local IconButton = require("@ds/icon_button").IconButton
local Badge = require("@ds/badge").Badge
local EmptyState = require("@ds/empty_state")
local StatusGlyph = require("@ds/status_glyph")
local Status = require("@ds/status")
local Chrome = require("@ds/pane")
local Notice = require("./fork_notice")
local Project = require("./fork_project")
local fm = require("./fork_motion")

local LOG_LINES = 600

return function(zeron: any, Model: any)
	local function Fact(label: string, value: () -> string): Node
		return ui.row {
			w_full = true,
			min_h = "$zeron.size.row",
			py = "$space.1",
			gap = "$space.3",
			items = "start",
			ui.text { label, w = 112, shrink = 0, color = "$text.tertiary", text_size = "$font.size.md", line_height = "$font.line.md" },
			ui.text { value, grow = 1, min_w = 0, wrap = true, selectable = true, font = "$font.mono", text_size = "$font.size.sm", line_height = "$font.line.md" },
		}
	end

	local Pane = ui.component(function(p: any): Node
		local m = Model.get(p.context)
		local confirming = ui.use_state(false)
		local box = ui.ref()
		ui.after(0, function()
			m.refresh()
		end)
		ui.every(1000, function() if Project.showing(zeron, box) then m.poll() end end)

		local function sandbox(): any?
			local r = m.reply:get()
			return r and r.sandbox
		end
		local function build(): any?
			local r = m.reply:get()
			return r and r.build
		end

		local function pill(): (string, string)
			if m.building() then
				return "Building", "accent"
			elseif m.reply:get() == nil then
				return if m.error:get() == "" then "Checking" else "Unavailable", "neutral"
			end
			local s = sandbox()
			if not s then
				return "Off", "neutral"
			end
			if Model.failed(build()) then
				return "Failed", "danger"
			end
			local state = tostring(s.state or "unknown")
			local word = string.upper(string.sub(state, 1, 1)) .. string.sub(state, 2)
			return word, if state == "running" then "success" else "neutral"
		end

		local function rebuild()
			local settings = m.current()
			if settings then
				m.apply(true, settings)
			end
		end

		local function off(): Node
			local r = m.reply:peek()
			return EmptyState {
				icon = "shield-check",
				size = "sm",
				title = "No sandbox",
				body = if r and r.available
					then "Agents, services and terminals of this project run on this machine. A sandbox runs them in a container built from the project's devcontainer."
					else "Project sandboxes need Linux and rootless podman on the project's machine.",
				action = if r and r.available
					then {
						label = "Set up",
						on_click = function()
							zeron.open { settings = `project:{m.context.project}` }
						end,
					}
					else nil,
			}
		end

		local function part(title: string, ...: Node): Node
			return ui.column {
				w_full = true,
				ui.text { title, h = "$zeron.size.row", px = "$space.2", weight = "$font.weight.medium", text_size = "$font.size.sm", line_height = 28, color = "$text.secondary" },
				ui.column { w_full = true, px = "$space.3", py = "$space.1", rounded = "$radius.lg", border = 1, border_color = "$border", bg = "$surface.raised", ... },
			}
		end
		local function on(): Node
			return ui.column {
				w_full = true,
				gap = "$space.2",
				part(
					"Container",
					Fact("Name", function()
						local s = sandbox()
						local name = if s then tostring(s.container or "") else ""
						return if s and s.imageBuilt == false then `{name} · image not built` else name
					end),
					Fact("Config", function()
						local s = sandbox()
						return if s then tostring(s.config or "") else ""
					end),
					Fact("Read-only", function()
						local s = sandbox()
						local files = table.concat((s and s.readOnly) or {}, ", ")
						return if files == "" then "None" else files
					end),
					Fact("GitHub login", function()
						local s = sandbox()
						return if s and s.shareGithub then "Shared" else "Not shared"
					end),
					Fact("Signing", function()
						local s = sandbox()
						return if s and s.signCommits then "On · commits signed in the container" else "Off"
					end)
				),
				part(
					"Ports",
					Fact("Published here", function()
						local s = sandbox()
						local ports = zeron.ports.format(s and s.publishPorts)
						return if ports == "" then "Every port a server opens" else ports
					end),
					Fact("Reaches here", function()
						local s = sandbox()
						local ports = zeron.ports.format(s and s.hostPorts)
						return if ports == "" then "No port of this machine" else ports
					end)
				),
			}
		end

		-- How long it has built: the engine's start, or since this saw it.
		local clock = ui.use_state(os.time())
		local seen = 0
		-- (Turning it off is waited for too, and builds nothing.)
		local function making(): boolean
			return m.building() and m.requesting:get() ~= "off"
		end
		ui.effect(function()
			if making() then
				seen = os.time()
				-- Its log opens by itself. (Folded by hand after, it stays so.)
				ui.after(0, function()
					m.log:set(true)
				end)
				ui.every(1000, function()
					clock:set(os.time())
				end)
			end
		end)
		local function strip(): Node
			return ui.row {
				id = "sandbox-building",
				role = "status",
				w_full = true,
				h = "$zeron.size.bar",
				shrink = 0,
				px = "$space.4",
				gap = "$space.2",
				items = "center",
				bg = "$zeron.tone.accent.wash",
				border_sides = { 0, 0, 1, 0 },
				border_color = "$border",
				StatusGlyph { kind = "working" },
				ui.text {
					function()
						local b = build()
						return (string.gsub(Model.last_step(b and b.log) or "Starting…", "^▸ ", ""))
					end,
					literal = true,
					min_w = 0,
					shrink = 1,
					truncate = true,
					weight = "$font.weight.medium",
					text_size = "$font.size.md",
				},
				ui.text {
					function()
						local b = build()
						local took = Model.clock(clock:get() - ((b and b.since) or seen))
						return if b and b.step then `step {b.step} · {took}` else took
					end,
					literal = true,
					shrink = 0,
					tabular = true,
					color = "$text.tertiary",
					text_size = "$font.size.sm",
				},
				ui.div { grow = 1 },
				ui.text { "Keeps going if you leave", shrink = 1, min_w = 0, truncate = true, color = "$text.tertiary", text_size = "$font.size.sm" },
			}
		end

		-- The first press asks, here; the second, within six seconds, does it.
		local left = ui.use_state(0)
		local function disarm()
			confirming:set(false)
		end
		ui.effect(function()
			if not confirming:get() then
				return
			end
			left:set(6)
			ui.every(1000, function()
				left:add(-1)
				if left:peek() <= 0 then
					disarm()
				end
			end)
		end)
		local function ready(): boolean
			return sandbox() ~= nil and not confirming:get()
		end

		return ui.column {
			ref = box,
			w_full = true,
			h_full = true,
			min_h = 0,
			Chrome.Toolbar {
				ui.presence(function()
					local word, tone = pill()
					return `{word}|{tone}`
				end, function(key: string): Node
					local word, tone = string.match(key, "^(.*)|(.*)$")
					return Badge { word or "", tone = tone :: any, dot = true }
				end, fm.swap()),
				Chrome.Meta {
					function()
						return if sandbox() then `One container for all of {m.context.name}` else m.context.name
					end,
				},
				Chrome.Space(),
				Notice {
					id = "sandbox-problem",
					items = function()
						return if m.reply:get() then Project.problem(m, "Couldn't change the sandbox", "Couldn't read the sandbox") else {}
					end,
					eager = m.asked,
					since = function()
						return m.began
					end,
				},
				-- The chat's shell, in the container at its checkout (the
				-- desktop app's open_shell_panel): Linux Workbench opens
				-- its terminal dock on it.
				ui.show(function()
					return p.panel ~= nil and ready()
				end, Button {
					"Open terminal",
					tone = "ghost",
					size = "sm",
					disabled = m.building,
					on_click = function()
						p.panel.open_tab { kind = "shell-terminal", title = "Terminal", icon = "terminal" }
					end,
				}),
				ui.show(ready, Button {
					"Rebuild…",
					tone = "secondary",
					size = "sm",
					disabled = m.building,
					on_click = function()
						confirming:set(true)
					end,
				}),
				IconButton {
					icon = "settings",
					label = "Settings",
					size = "sm",
					on_click = function()
						zeron.open { settings = `project:{m.context.project}` }
					end,
				},
			},
			ui.show(confirming, ui.row {
				role = "alert",
				w_full = true,
				px = "$space.4",
				py = "$space.2",
				gap = "$space.2",
				items = "center",
				bg = "$zeron.tone.warning.wash",
				border_sides = { 0, 0, 1, 0 },
				border_color = "$zeron.tone.warning.edge",
				ui.column {
					grow = 1,
					min_w = 0,
					ui.text { "Rebuild the sandbox?", weight = "$font.weight.medium", text_size = "$font.size.md", line_height = "$font.line.md" },
					ui.text { "It stops the agents, services and terminals inside, and takes minutes.", wrap = true, color = "$text.secondary", text_size = "$font.size.sm", line_height = "$font.line.sm" },
				},
				Button { "Cancel", tone = "ghost", size = "sm", on_click = disarm },
				Button { function() return `Rebuild now · {left:get()}s` end, label = "Rebuild now", tone = "danger", size = "sm", on_click = function() disarm(); rebuild() end },
			}),
			ui.show(making, strip),
			ui.column {
				w_full = true,
				grow = 1,
				min_h = 0,
				p = "$space.3",
				gap = "$space.2",
			ui.presence(function()
				local r = m.reply:get()
				if r == nil then
					return if m.error:get() == "" then "loading" else "failed"
				end
				if making() then
					return "building"
				end
				return if r.sandbox then "on" elseif r.available then "off" else "unavailable"
			end, function(kind: string): Node
				if kind == "loading" then
					return Project.loading("Reading the project's sandbox…")
				elseif kind == "failed" then
					return Project.unread(m, "shield-check", "Couldn't read the sandbox")
				elseif kind == "building" then
					-- (The strip and the log say it all.)
					return ui.div {}
				end
				return if kind == "on" then on() else off()
			end, fm.swap { w_full = true }),
			ui.column {
				w_full = true,
				grow = 1,
				min_h = 0,
				gap = "$space.2",
				-- (No build yet: nothing to call finished.)
				hidden = function()
					local b = build()
					return not m.building() and (b == nil or (b.log or "") == "")
				end,
				ui.row {
					w_full = true,
					items = "center",
					ui.text { "Build log", grow = 1, weight = "$font.weight.medium", text_size = "$font.size.sm" },
					ui.text {
						function()
							local b = build()
							if m.building() then
								return "Building…"
							end
							local age = if b and b.finished then Status.since(b.finished) else nil
							local ended = if not age then "" elseif age < 60 then " just now" else ` {Status.ago(age)} ago`
							return (if Model.failed(b) then "Failed" else "Finished") .. ended
						end,
						color = function()
							return if Model.failed(build()) and not m.building() then "$danger" else "$text.tertiary"
						end,
						text_size = "$font.size.sm",
					},
					IconButton {
						icon = "copy",
						label = "Copy the log",
						size = "sm",
						on_click = function()
							local b = m.reply:peek()
							ui.clipboard.write((b and b.build and b.build.log) or "")
						end,
					},
					Button {
						function()
							return if m.log:get() then "Hide" else "Show"
						end,
						tone = "ghost",
						size = "sm",
						on_click = function()
							m.log:set(not m.log:peek())
						end,
					},
				},
				-- (The log opens and closes, filling what's left.)
				ui.show(m.log, ui.scroll {
					grow = 1,
					min_h = 0,
					w_full = true,
					p = "$space.3",
					rounded = "$radius.md",
					bg = "$surface.sunken",
					ui.text {
						function()
							local b = build()
							local tail = Model.tail(b and b.log, LOG_LINES)
							return if tail == "" then "No output yet" else tail
						end,
						font = "$font.mono",
						text_size = "$font.size.sm",
						wrap = true,
						selectable = true,
					},
				}),
			},
			},
		}
	end)

	return Project.panel(Model, Pane, "shield-check", "Open a chat in a project to see its sandbox.")
end
