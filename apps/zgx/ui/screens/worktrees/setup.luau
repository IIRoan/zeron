-- A new worktree's setup, in the chat that made it: a card where the turn will
-- start, with the engine's steps and the end of their output. A setup that
-- fails only holds the prompt when the project requires successful setup.

local ds = require("@ds")
local StatusGlyph = require("@ds/status_glyph")
local Dialog = require("@ds/dialog").Dialog
local tool_detail = require("@ds/tool_detail")
local route = require("@app/screens/shell/route")
local sessions = require("@account/sessions")
local data = require("@app/screens/worktrees/data")

local M = {}

local POLL = 1500
local TAIL = 6

export type Step = { key: string, detail: string?, seen: number? }
export type Card = {
	chat: string,
	message: string,
	project: string,
	path: string,
	phase: string,
	required: boolean?,
	attempt: string?,
	steps: { Step },
	at: number,
	error: string?,
	log: string,
	began: number,
	ended: number?,
	-- The log as it was when this run began: what an earlier one said.
	before: string?,
}

-- Kept over a restart, the newest of them: a card says what happened to its
-- worktree for as long as its message is there to stand under.
local KEPT = 100
M.cards = ui.persist("worktrees_setup_cards", {} :: { [string]: Card })
local function put(card: Card)
	local all = table.clone(M.cards:peek())
	all[card.chat] = card
	local n, oldest = 0, nil :: Card?
	for _, c in all do
		n += 1
		if c.chat ~= card.chat and (not oldest or c.began < oldest.began) then
			oldest = c
		end
	end
	if n > KEPT and oldest then
		all[oldest.chat] = nil
	end
	M.cards:set(all)
end

local function s(key: string, args: { [string]: any }?): string
	return ui.t(`worktrees.{key}`, args):get()
end

-- The steps a snapshot's settings make, in the engine's order.
function M.steps(snapshot: any, base: string?): { Step }
	local set = snapshot.settings or {}
	local out: { Step } = { { key = "created", detail = base } }
	local names, files = {}, {}
	for _, d in snapshot.databases or {} do
		table.insert(names, d.name)
	end
	if #names > 0 then
		table.insert(out, { key = "databases", detail = table.concat(names, ", ") })
	end
	for _, file in set.envFiles or {} do
		if file.mode ~= "skip" then
			table.insert(files, file.path)
		end
	end
	if #files > 0 then
		table.insert(out, { key = "env", detail = table.concat(files, ", ") })
	end
	if set.dependencies == "install" then
		local command = data.install_command(snapshot, set)
		if command ~= "" then
			table.insert(out, { key = "install", detail = command })
		end
	elseif set.dependencies == "copy" or set.dependencies == "link" then
		table.insert(out, { key = set.dependencies, detail = table.concat(set.dependencyPaths or {}, ", ") })
	end
	if (set.setupCommand or "") ~= "" then
		table.insert(out, { key = "script", detail = (string.match(set.setupCommand, "^%s*([^\r\n]+)")) })
	end
	return out
end

-- Which of them the engine's words for its step name.
local SAID: { [string]: string } = {
	["Waiting for project services"] = "databases",
	["Preparing environment files"] = "env",
	["Copying node_modules"] = "copy",
	["Linking node_modules"] = "link",
	["Installing dependencies"] = "install",
	["Running setup workflow"] = "script",
}
function M.place(steps: { Step }, said: string?, was: number): number
	for i, step in steps do
		if step.key == SAID[said or ""] then
			return i
		end
	end
	return was
end

function M.tail(log: string, n: number): string
	local lines = {}
	for line in string.gmatch(log, "[^\r\n]+") do
		if string.find(line, "%S") then
			table.insert(lines, line)
		end
	end
	return table.concat(lines, "\n", math.max(1, #lines - n + 1))
end

local function update(chat: string, change: (card: Card) -> ())
	local now = M.cards:peek()[chat]
	if now then
		local next = table.clone(now)
		change(next)
		put(next)
	end
end

-- What this run said: not what one before it left in the log.
function M.output(card: Card): string
	local before = card.before or ""
	return if before ~= "" and string.sub(card.log, 1, #before) == before then string.sub(card.log, #before + 1) else card.log
end

local watching: { [string]: boolean } = {}
local function watch(chat: string, message: string, p: sessions.Project, path: string)
	if watching[chat] then
		return
	end
	watching[chat] = true
	local quiet = 0
	local function poll()
		data.call(p.device, "GetWorktreeSettings", { spaceId = p.id, checkoutPath = path, chatId = chat }, function(snapshot: any)
			local state: any = nil
			local entry: any = nil
			for _, w in snapshot.worktrees or {} do
				if w.path == path then
					state, entry = w.state, w
				end
			end
			local required = snapshot.defaults and snapshot.defaults.requireSuccessfulSetup == true
			local pending = snapshot.pendingSetup
			if pending and pending.messageId ~= message then
				pending = nil
			end
			local phase = if pending then "failed" elseif state then state.phase else "notPrepared"
			local card = M.cards:peek()[chat]
			if card and (card.message ~= message or card.path ~= path) then
				card = nil
			end
			if (phase == "preparing" and (not card or card.phase ~= "preparing")) or (not card and (phase == "failed" or phase == "interrupted" or phase == "ready")) then
				-- (Not preparing: over before it was seen to begin.)
				local steps = M.steps(snapshot, entry and entry.branch)
				steps[1].seen = os.time()
				put({ chat = chat, message = message, project = p.id, path = path, phase = "preparing", steps = steps, at = 1, log = "", began = os.time(), before = if card then card.log else nil })
				card = M.cards:peek()[chat]
			end
			if not card then
				-- Nothing to set up, or not begun: looked for a little longer.
				quiet += 1
				if quiet > 40 then
					watching[chat] = nil
				else
					ui.after(POLL, poll)
				end
				return
			end
			data.call(p.device, "GetWorktreeSetupLog", { spaceId = p.id, checkoutPath = path }, function(log: any)
				update(chat, function(c)
					c.log = tool_detail.plain(if type(log) == "string" then log else (if type(log) == "table" then log.output else nil) or "")
				end)
			end)
			update(chat, function(c)
				-- A quick failure can be the first report of this step.
				if state and (phase == "preparing" or phase == "failed") then
					local at = M.place(c.steps, state.step, c.at)
					if at ~= c.at then
						local steps = table.clone(c.steps)
						steps[at] = table.clone(steps[at])
						steps[at].seen = os.time()
						c.steps, c.at = steps, at
					end
				end
				if phase ~= "preparing" then
					c.ended = os.time()
				end
				c.required, c.attempt = required, pending and pending.attempt
				c.phase, c.error = phase, if pending then pending.error else state and state.error
			end)
			-- A checkout can report failure just before the send registers
			-- its decision, or still show the previous run on a retry.
			if phase == "preparing" or (required and not pending and quiet < 2) then
				quiet = if phase == "preparing" then 0 else quiet + 1
				ui.after(POLL, poll)
			else
				watching[chat] = nil
				data.look(p, path)
			end
		end, function()
			quiet += 1
			if quiet > 5 then
				watching[chat] = nil
			else
				ui.after(POLL * 2, poll)
			end
		end)
	end
	ui.after(0, poll)
end

-- A message was sent that makes a worktree: its card begins with the chat's
-- folder, however soon the setup is over.
local expected: { [string]: string } = {}
local expecting = ui.state("worktrees_setup_expecting", 0)
function M.expect(chat: string, message: string)
	expected[chat] = message
	expecting:set(expecting:peek() + 1)
end
ui.effect(function()
	expecting:get()
	if next(expected) == nil then
		return
	end
	for _, c in sessions.now:get().chats do
		local at = if expected[c.id] then data.checkout_of(c) else nil
		if at and not at.main then
			local message = expected[c.id]
			expected[c.id] = nil
			watch(c.id, message, at.project, at.path)
		end
	end
end)

-- Asked while a message waits to be sent: whether its worktree is being set
-- up. The words said under the message then, or nil.
function M.waiting(session: any, message: string): string?
	local at = data.checkout_of(session)
	if not at or at.main or not at.name then
		return nil
	end
	local card = M.cards:get()[session.id]
	if not card or card.message ~= message then
		watch(session.id, message, at.project, at.path)
		return nil
	end
	return if card.attempt then s("setup_held") elseif card.phase == "preparing" then s("not_sent_yet", { name = at.name }) else nil
end

function M.retry(chat: string)
	local c = M.cards:peek()[chat]
	local p = if c then data.project(c.project) else nil
	if not c or not p then
		return
	end
	data.call(p.device, "PrepareWorktree", { spaceId = p.id, checkoutPath = c.path }, nil, nil)
	watching[chat] = nil
	update(chat, function(card)
		card.phase, card.error, card.at, card.before = "preparing", nil, 1, card.log
		card.began, card.ended = os.time(), nil
	end)
	ui.after(200, function()
		data.read_states(p)
		watch(chat, c.message, p, c.path)
	end)
end
-- Stops the setup; the engine starts the agent with what there is.
function M.skip(chat: string)
	local c = M.cards:peek()[chat]
	local p = if c then data.project(c.project) else nil
	if c and p then
		data.call(p.device, "CancelWorktreeSetup", { spaceId = p.id, checkoutPath = c.path }, nil, function(why: string)
			ds.toast.show { title = s("couldnt_skip"), body = why, tone = "danger" }
		end)
	end
end

function M.preparing(chat: string): boolean
	local c = M.cards:peek()[chat]
	return c ~= nil and (c.phase == "preparing" or c.attempt ~= nil)
end

-- Gives up the setup and the send: the worktree stays, and the message goes
-- back to the box (the engine's answer to a Stop).
function M.cancel(chat: string)
	require("@app/screens/chat/store").interrupt(chat)
end

local function clock(seconds: number): string
	local n = math.max(0, math.floor(seconds))
	return if n < 60 then `{n}s` else string.format("%d:%02d", math.floor(n / 60), n % 60)
end

local function mono(text: string | () -> string, ink: string?): { [any]: any }
	return { text, literal = true, font = "$font.mono", text_size = "$font.size.sm", line_height = "$font.line.sm", color = ink or "$text.tertiary" }
end

local Panel = ui.component(function(props: { chat: string }): Node
	local chat = props.chat
	local card = ui.computed(function(): Card?
		return M.cards:get()[chat]
	end)
	local tick = ui.use_state(os.time())
	local log_open = ui.use_state(false)
	local function phase(): string
		local c = card:get()
		return if c then c.phase else ""
	end
	ui.effect(function()
		if phase() == "preparing" then
			ui.every(1000, function()
				tick:set(os.time())
			end)
		end
	end)
	local function bad(): boolean
		return phase() == "failed" or phase() == "interrupted"
	end
	-- Whether its message still waits for it. (After "Set up again" it was
	-- sent long ago.)
	local waits = ui.computed(function(): boolean
		local c = card:get()
		local list = require("@app/screens/chat/store").messages
		local last = if list:len() > 0 then list:at(list:len()) else nil
		return c ~= nil and last ~= nil and last.id == c.message and last.waiting == "sending"
	end)
	local function held(): boolean
		local c = card:get()
		return c ~= nil and c.attempt ~= nil and waits:get()
	end
	local resolving = ui.use_state(false)
	local function resolve(choice: string)
		local c = card:peek()
		local p = if c then data.project(c.project) else nil
		if not c or not p or not held() or resolving:peek() then
			return
		end
		resolving:set(true)
		-- Only the engine resumes the original Run. Never send another copy
		-- or launch an independent PrepareWorktree for a held prompt.
		data.ask(p, "resolveSetup", { chatId = chat, attempt = c.attempt, choice = choice }, function()
			resolving:set(false)
			update(chat, function(now)
				if now.attempt == c.attempt then
					now.attempt = nil
					if choice == "retry" then
						now.phase, now.error, now.at, now.before = "preparing", nil, 1, now.log
						now.began, now.ended = os.time(), nil
					end
				end
			end)
			if choice == "retry" then
				watch(chat, c.message, p, c.path)
			end
		end, function(why: string)
			resolving:set(false)
			ds.toast.show { title = ui.t("common.something_went_wrong"):get(), body = why, tone = "danger" }
			watch(chat, c.message, p, c.path)
		end)
	end
	-- (The app was closed while it ran.)
	ui.effect(function()
		local c = card:peek()
		local p = if c and (c.phase == "preparing" or c.attempt) then data.project(c.project) else nil
		if c and p then
			ui.after(0, function()
				watch(chat, c.message, p, c.path)
			end)
		end
	end)
	local unfolded = ui.use_state(false)
	local function full(): boolean
		return phase() ~= "ready" or unfolded:get()
	end
	local function took(): string
		local c = card:get()
		return if c then clock((c.ended or tick:get()) - c.began) else ""
	end
	local function step_row(step: Step, i: number): Node
		local function kind(): string
			local c = card:get()
			if not c then
				return "idle"
			elseif c.phase == "ready" or i < c.at then
				return "done"
			elseif i > c.at then
				return "later"
			end
			return if c.phase == "preparing" then "working" else "failed"
		end
		local detail = mono(step.detail or "")
		detail.grow, detail.min_w, detail.truncate = 1, 0, true
		return ui.row {
			w_full = true,
			h = "$zeron.size.row",
			gap = "$space.2",
			items = "center",
			ui.presence(kind, function(k: string): Node
				if k == "later" then
					return ui.div { w = 16, h = 16, items = "center", justify = "center", ui.div { w = 8, h = 8, rounded = "$radius.full", border = 1, border_color = "$border.strong" } }
				end
				return StatusGlyph { kind = k :: any }
			end, { shrink = 0, w = 16, h = 16 }),
			ui.text {
				ui.t(`worktrees.step_{step.key}`),
				shrink = 0,
				text_size = "$font.size.md",
				color = function(): string
					local k = kind()
					return if k == "working" or k == "failed" then "$text.primary" else "$text.tertiary"
				end,
			},
			ui.text(detail),
			ui.show(function(): boolean
				return kind() == "working"
			end, ui.text(mono(function(): string
				local c = card:get()
				local own = if c then c.steps[i] else nil
				return if own and own.seen then clock(tick:get() - own.seen) else ""
			end))),
		}
	end
	local c = card:peek()
	local rows = {}
	for i, step in if c then c.steps else {} do
		table.insert(rows, step_row(step, i))
	end
	local function title(): string
		return s(`setup_title_{phase()}`, { name = data.folder(if c then c.path else "") })
	end
	return ui.column {
		id = "worktree-setup",
		role = "group",
		label = ui.t("worktrees.setup"),
		w_full = true,
		shrink = 0,
		overflow = "hidden",
		rounded = "$radius.xl",
		border = 1,
		border_color = function(): string
			return if bad() then "$zeron.tone.danger.edge" else "$border"
		end,
		bg = "$surface.raised",
		ui.button {
			label = title,
			w_full = true,
			h = "$zeron.size.bar",
			px = "$space.3",
			gap = "$space.2",
			items = "center",
			justify = "start",
			rounded = 0,
			bg = "#00000000",
			cursor = "default",
			on_click = function()
				if phase() == "ready" then
					unfolded:toggle()
				end
			end,
			StatusGlyph {
				kind = function(): any
					return if phase() == "ready" then "done" elseif bad() then "failed" else "working"
				end,
			},
			ui.text {
				title,
				literal = true,
				grow = 1,
				min_w = 0,
				truncate = true,
				text_size = "$font.size.md",
				weight = "$font.weight.medium",
				color = "$text.primary",
			},
			ui.text(mono(took)),
			ui.show(function(): boolean
				return phase() == "ready"
			end, ui.div { shrink = 0, color = "$text.tertiary", ds.Icon { name = "alt-arrow-down", size = 14 } }),
		},
		ui.show(full, function(): Node
			return ui.column {
				w_full = true,
				px = "$space.3",
				pb = "$space.3",
				gap = "$space.1",
				ui.column { w_full = true, table.unpack(rows) },
				ui.show(function(): boolean
					local now = card:get()
					return bad() and now ~= nil and (now.error or "") ~= ""
				end, ui.text {
					function(): string
						local now = card:get()
						return if now then now.error or "" else ""
					end,
					literal = true,
					w_full = true,
					wrap = true,
					selectable = true,
					text_size = "$font.size.md",
					line_height = "$font.line.md",
					color = "$danger",
				}),
				ui.show(function(): boolean
					local now = card:get()
					return now ~= nil and string.find(M.output(now), "%S") ~= nil
				end, function(): Node
					local out = mono(function(): string
						local now = card:get()
						return if now then M.tail(M.output(now), TAIL) else ""
					end, "$text.secondary")
					out.w_full, out.wrap, out.selectable = true, true, true
					return ui.column {
						w_full = true,
						mt = "$space.1",
						px = "$space.3",
						py = "$space.2",
						rounded = "$radius.md",
						bg = "$surface.sunken",
						ui.text(out),
					}
				end),
				ui.row {
					w_full = true,
					pt = "$space.1",
					gap = "$space.2",
					items = "center",
					ui.text {
						function(): string
							if held() then
								return s("setup_held")
							end
							if waits:get() then
								return if phase() == "ready" then "" else s("sent_when_done")
							end
							return if bad() then s("started_anyway") else ""
						end,
						literal = true,
						grow = 1,
						min_w = 0,
						wrap = true,
						text_size = "$font.size.sm",
						color = "$text.tertiary",
					},
					ui.show(function(): boolean
						local now = card:get()
						return now ~= nil and string.find(now.log, "%S") ~= nil
					end, ds.Button {
						ui.t("worktrees.full_log"),
						size = "sm",
						tone = "ghost",
						on_click = function()
							log_open:set(true)
						end,
					}),
					ui.show(function(): boolean
						local now = card:get()
						return phase() == "preparing" and not (now and now.required and waits:get())
					end, ds.Button {
						function(): string
							return s(if waits:get() then "start_now" else "stop_setup")
						end,
						size = "sm",
						tone = "ghost",
						on_click = function()
							M.skip(chat)
						end,
					}),
					ui.show(function(): boolean
						return phase() == "preparing" and waits:get()
					end, ds.Button {
						ui.t("worktrees.cancel_setup"),
						size = "sm",
						tone = "ghost",
						keys = "escape",
						on_click = function()
							M.cancel(chat)
						end,
					}),
					ui.show(function(): boolean
						local now = card:get()
						return bad() and not (now and (now.attempt or (now.required and waits:get())))
					end, ui.row {
						gap = "$space.2",
						ds.Button {
							ui.t("worktrees.edit_setup"),
							size = "sm",
							tone = "ghost",
							on_click = function()
								route.settings(`project:{if c then c.project else ""}`)
							end,
						},
						ds.Button {
							ui.t("worktrees.retry"),
							size = "sm",
							tone = "secondary",
							on_click = function()
								M.retry(chat)
							end,
						},
					}),
				},
				ui.show(held, function(): Node
					return ui.row {
						w_full = true,
						justify = "end",
						gap = "$space.2",
						ds.Button { ui.t("common.cancel"), size = "sm", tone = "ghost", disabled = resolving, on_click = function() resolve("cancel") end },
						ds.Button { ui.t("worktrees.start_anyway"), size = "sm", tone = "secondary", disabled = resolving, on_click = function() resolve("startAnyway") end },
						ds.Button { ui.t("worktrees.setup_retry"), size = "sm", disabled = resolving, on_click = function() resolve("retry") end },
					}
				end),
			}
		end),
		Dialog {
			open = log_open,
			title = ui.t("worktrees.log_title"),
			size = "lg",
			build = function(): Node
				local out = mono(function(): string
					local now = card:get()
					return if now then now.log else ""
				end, "$text.secondary")
				out.w_full, out.wrap, out.selectable = true, true, true
				return ui.div { w_full = true, p = "$space.3", rounded = "$radius.md", bg = "$surface.sunken", ui.text(out) }
			end,
		},
	}
end)

-- Under a prompt (ds/transcript's `under_prompt`): its worktree's setup.
function M.under(chat: () -> string?): (message: string) -> Node
	return function(message: string): Node
		return ui.presence(function(): string
			local id = chat()
			local c = if id then M.cards:get()[id] else nil
			return if c and c.message == message then `{c.chat}|{c.began}` else ""
		end, function(key: string): Node
			if key == "" then
				return ui.div {}
			end
			return ui.column { w_full = true, pt = "$space.4", Panel { chat = string.split(key, "|")[1] } }
		end, { w_full = true })
	end
end

return M
