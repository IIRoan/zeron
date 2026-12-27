--!strict
-- What happened in Windows, newest first: a line each, opened for what it
-- printed or showed; an agent's steps in a row are one line, opened to them.
local Avatar = require("@ds/avatar")
local AgentMark = require("@ds/agent_mark")
local Button = require("@ds/button")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local Segmented = require("@ds/segmented")
local control = require("@ds/control")
local locale = require("@ds/locale")
local fm = require("./fork_motion")

local MARKS: { [string]: string } = {
	["claude-code"] = "claude", codex = "openai", cursor = "cursor", grok = "grok", devin = "devin", opencode = "opencode",
	pi = "pi", omp = "omp", hermes = "hermes", antigravity = "antigravity", muse = "muse",
}
local TIME_W, TIME_GAP, MARK = 60, 8, 16

local M = {}

-- What didn't happen, after "couldn't": the words, with the name of what it was about where it's worth saying.
local FAILED: { [string]: string } = {
	start = "start Windows", stop = "shut Windows down", force_stop = "force Windows off", restart = "restart Windows", view = "open the desktop",
	send = "send % to Windows", get = "get % from Windows", picture = "take a picture", input = "use the mouse or keyboard", clipboard = "change clipboard sharing",
	snapshot = "save the snapshot %", snapshot_restore = "go back to %", snapshot_delete = "delete the snapshot %", media = "attach %",
}

-- What a step says: words, then what was run or named (as typed), then more words. `you` starts a sentence of the person's own.
function M.words(e: any): (string, string?, string?)
	local you = e.who == "you"
	local who = if you then "You" else e.name or "An agent"
	local kind = e.kind
	if e.who == "windows" then
		if kind == "service_stopped" then
			return `{e.service or "A service"} stopped`
		elseif kind == "stuck" then
			local step = e.command or "starting"
			if step == "not answering" then
				return "Windows stopped answering"
			end
			return `{string.upper(string.sub(step, 1, 1))}{string.sub(step, 2)} takes too long`
		elseif kind == "start" then
			return "Windows started"
		elseif kind == "stop" then
			return "Windows shut down"
		elseif kind == "restart" then
			return "Windows restarted"
		end
	elseif e.failed and FAILED[kind] then
		local before, after = string.match(FAILED[kind], "^(.-)%%(.*)$")
		return `{who} couldn't {if before then before .. (e.command or "it") .. after else FAILED[kind]}`
	elseif kind == "using" then
		return `{who} is using Windows`
	elseif kind == "did" then
		local n = #(e.steps or {})
		return `{who} did {n} {if n == 1 then "thing" else "things"}`, nil, if e.away then "while you were away" else nil
	elseif kind == "start" then
		return `{who} started Windows`
	elseif kind == "stop" then
		return `{who} shut Windows down`
	elseif kind == "force_stop" then
		return `{who} forced Windows off`
	elseif kind == "restart" then
		return `{who} restarted Windows`
	elseif kind == "view" then
		return `{who} opened the desktop`
	elseif kind == "link" then
		return `{who} gave Windows to {e.command or "a chat"}`
	elseif kind == "unlink" then
		return `{who} released Windows`
	elseif kind == "exec" then
		return `{who} ran`, e.command, if e.failed then "failed" else nil
	elseif kind == "launch" then
		if e.app then
			return if e.failed then `{e.app} didn't start` else `{who} started {e.app}`
		end
		return if e.failed then `{who} couldn't start` else `{who} started`, e.command
	elseif kind == "send" then
		return `{who} sent {e.command or "files"} to Windows`
	elseif kind == "get" then
		return `{who} got {e.command or "files"} from Windows`
	elseif kind == "picture" then
		return `{who} took a picture`
	elseif kind == "input" then
		return `{who} used the mouse or keyboard`
	elseif kind == "clipboard" then
		return `{who} turned clipboard sharing {e.command or "on"}`
	elseif kind == "snapshot" then
		return `{who} saved a snapshot`, e.command
	elseif kind == "snapshot_restore" then
		return `{who} went back to`, e.command
	elseif kind == "snapshot_delete" then
		return `{who} deleted the snapshot`, e.command
	elseif kind == "media" then
		return `{who} attached`, e.command or "an ISO"
	end
	return `{who} used Windows`, e.command
end

local function bad(e: any): boolean
	return e.failed == true or e.kind == "stuck" or e.kind == "service_stopped"
end

-- What went wrong, those of an agent's steps too.
function M.problems(list: { any }): { any }
	local out = {}
	for _, e in list do
		if bad(e) then
			table.insert(out, e)
		else
			for _, step in e.steps or {} do
				if bad(step) then
					table.insert(out, step)
				end
			end
		end
	end
	return out
end

-- The heading a step stands under; none for what's from this part of today.
function M.day(at: number, now: number): string?
	local a, b = os.date("*t", at) :: any, os.date("*t", now) :: any
	if a.year == b.year and a.yday == b.yday then
		return if a.hour < 12 and b.hour >= 12 then "This morning" else nil
	end
	local y = os.date("*t", now - 86400) :: any
	return if a.year == y.year and a.yday == y.yday then "Yesterday" else locale.month_day(at)
end

local function opens(e: any): boolean
	return (e.steps ~= nil and #e.steps > 0) or (e.output ~= nil and e.output ~= "") or e.has_image == true
end

-- `m`: the model (its `timeline`, `step`, `load_step`, `control`). `open`: the ids opened. `busy`: whether an action runs. `roomy`: whether a line has room for more than its words.
function M.view(zeron: any, m: any, open: any, busy: () -> boolean, clock: any, roomy: () -> boolean): Node
	local shown = ui.use_state("all")
	local function face(e: any): Node
		if e.who == "windows" or (e.who == "agent" and not e.agent) then
			return ui.div {
				color = if bad(e) then "$danger" else "$text.tertiary",
				Icon { name = if bad(e) then "close" else "monitor", size = MARK },
			}
		elseif e.who == "agent" then
			return AgentMark.Mark { label = e.name or e.agent, mark = MARKS[e.agent], seed = e.agent, size = MARK, bare = true }
		end
		local me = zeron.context("profile") or {}
		-- (Signed out, there's no picture to know the person by.)
		if not me.id then
			return ui.div { color = "$text.secondary", Icon { name = "user-rounded", size = MARK } }
		end
		return Avatar { seed = me.id, src = me.avatar, size = MARK, label = "You" }
	end

	local line: (e: any, inside: boolean) -> Node

	local function detail(e: any): Node
		if e.steps and #e.steps > 0 then
			local out: { [any]: any } = { w_full = true, pl = ui.raw(TIME_W + TIME_GAP, "under its line's words") }
			for _, step in e.steps do
				table.insert(out, line(step, true))
			end
			return ui.column(out)
		end
		local function now(): any
			return m.step(e.id) or e
		end
		return ui.column {
			w_full = true,
			pl = ui.raw(TIME_W + MARK + 3 * TIME_GAP, "under its words"),
			pr = "$space.2",
			pb = "$space.2",
			gap = "$space.2",
			ui.show(function(): boolean
				return (now().output or "") ~= ""
			end, function(): Node
				return ui.div {
					w_full = true,
					relative = true,
					ui.scroll {
						w_full = true,
						max_h = 220,
						p = "$space.3",
						rounded = "$radius.md",
						bg = "$surface.sunken",
						ui.text {
							function(): string
								return (string.gsub(string.gsub(now().output or "", "%s+$", ""), "^%s*\n", ""))
							end,
							-- (As printed: a `{` in JSON or PowerShell isn't a template.)
							literal = true,
							font = "$font.mono",
							text_size = "$font.size.sm",
							wrap = true,
							selectable = true,
						},
					},
					ui.div {
						absolute = true,
						top = 4,
						right = 4,
						IconButton {
							icon = "copy",
							label = "Copy output",
							size = "sm",
							tone = "quiet",
							on_click = function()
								ui.clipboard.write(now().output or "")
							end,
						},
					},
				}
			end),
			ui.show(function(): boolean
				return now().image ~= nil
			end, function(): Node
				return ui.image {
					src = function(): string
						local image = now().image
						return if image then image.src else ""
					end,
					w_full = true,
					max_w = 420,
					aspect = function(): number
						local image = now().image
						return if image and (image.height or 0) > 0 then image.width / image.height else 1.6
					end,
					fit = "contain",
					rounded = "$radius.md",
					label = "What Windows showed",
				}
			end),
			if e.chat
				then ui.row {
					Button {
						if e.chat_title then `Open “{e.chat_title}”` else "Open the chat",
						tone = "secondary",
						size = "sm",
						on_click = function()
							zeron.open { chat = e.chat }
						end,
					},
				}
				else nil,
		}
	end

	function line(e: any, inside: boolean): Node
		local said, code, more = M.words(e)
		-- (Going back to a snapshot can take minutes: it isn't done yet.)
		if e.running then
			more = "running…"
		end
		local folds = opens(e)
		local function is_open(): boolean
			return open:get()[e.id] == true
		end
		local inner: { [any]: any } = {
			grow = 1,
			min_w = 0,
			h = "$zeron.size.row",
			gap = "$space.2",
			items = "center",
			ui.text {
				if e.now then "now" else locale.clock(e.at),
				literal = true,
				w = TIME_W,
				shrink = 0,
				tabular = true,
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			},
			ui.div { w = MARK, h = MARK, shrink = 0, items = "center", justify = "center", face(e) },
			ui.text { said, literal = true, shrink = if code then 0 else 1, min_w = 0, truncate = true, text_size = "$font.size.md", color = "$text.primary" },
			if code then ui.text { code, literal = true, shrink = 1, min_w = 0, truncate = true, font = "$font.mono", text_size = "$font.size.sm", color = "$text.primary" } else nil,
		}
		if more then
			table.insert(inner, ui.show(function(): boolean
				return e.failed == true or roomy()
			end, function(): Node
				return ui.text { more, literal = true, shrink = 0, text_size = "$font.size.md", color = if e.failed then "$danger" else "$text.tertiary" }
			end))
		end
		table.insert(inner, ui.div { grow = 1 })
		if folds then
			table.insert(inner, ui.div {
				shrink = 0,
				color = "$text.tertiary",
				Icon {
					name = function()
						return if is_open() then "alt-arrow-down" else "alt-arrow-right"
					end :: any,
					size = 14,
				},
			})
			inner.p = 0
			inner.justify = "start"
			inner.bg = "#00000000"
			inner.focus = control.ring
			inner.rounded = "$radius.md"
			inner.expanded = is_open
			inner.label = table.concat({ said, code or "", more or "" }, " ")
			inner.on_click = function()
				local now = table.clone(open:peek())
				now[e.id] = if now[e.id] then nil else true
				open:set(now)
				if now[e.id] and not e.steps then
					m.load_step(e.id)
				end
			end
		end
		local function again()
			m.control("exec", e.command)
		end
		return ui.column {
			w_full = true,
			ui.row {
				w_full = true,
				px = "$space.2",
				gap = "$space.2",
				items = "center",
				rounded = "$radius.md",
				hover = if folds then { bg = "$hover" } else nil,
				if folds then ui.button(inner) else ui.row(inner),
				if e.failed and e.kind == "exec" and e.who == "you" and e.command and not inside
					then ui.show(roomy, function(): Node
						return Button { "Run again", tone = "secondary", size = "sm", disabled = busy, on_click = again }
					end, function(): Node
						return IconButton { icon = "refresh", label = "Run again", size = "sm", tone = "quiet", disabled = busy, on_click = again }
					end)
					else nil,
			},
			if folds then fm.show(is_open, detail(e)) else nil,
		}
	end

	-- (The headings move by the day, not the second.)
	local minute = ui.computed(function(): number
		return clock:get() // 60 * 60
	end)
	local rows = ui.computed(function(): { any }
		local all = m.timeline()
		local list = if shown:get() == "problems" then M.problems(all) else all
		local now = minute:get()
		local out, last = {}, nil :: string?
		for _, e in list do
			local day = if e.now then nil else M.day(e.at, now)
			if day ~= last and day then
				table.insert(out, { id = `day:{day}`, day = day })
			end
			last = day
			table.insert(out, e)
		end
		return out
	end)

	return ui.column {
		id = "windows-timeline",
		w_full = true,
		ui.row {
			w_full = true,
			h = "$zeron.size.bar",
			px = "$space.2",
			items = "center",
			ui.text { "Timeline", heading = 2, grow = 1, weight = "$font.weight.semibold", text_size = "$font.size.md", color = "$text.primary" },
			Segmented {
				value = shown,
				label = "Which steps to show",
				options = {
					{ value = "all", label = "All" },
					{
						value = "problems",
						label = function(): string
							local n = #M.problems(m.timeline())
							return if n > 0 then `Problems {n}` else "Problems"
						end,
					},
				},
			},
		},
		fm.each(rows, function(e: any): string
			return e.id
		end, function(e: any): Node
			if e.day then
				return ui.row {
					h = "$zeron.size.row",
					px = "$space.2",
					items = "center",
					ui.text { e.day, literal = true, heading = 3, text_size = "$font.size.sm", color = "$text.tertiary" },
				}
			end
			return line(e, false)
		end, { w_full = true }),
		ui.show(function(): boolean
			return #rows:get() == 0
		end, function(): Node
			return ui.text {
				function(): string
					return if shown:get() == "problems" then "No problems." else "Nothing has happened in Windows yet."
				end,
				px = "$space.2",
				py = "$space.2",
				text_size = "$font.size.md",
				color = "$text.tertiary",
			}
		end),
	}
end

return M
