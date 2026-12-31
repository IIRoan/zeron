-- A terminal tab: a shell on the session's device, in its folder, through the engine's terminal calls (src/terminal.rs), drawn by zgx's terminal.

local ds = require("@ds")
local toast = require("@ds/toast")
local state = require("@app/screens/panel/state")
local api = require("@app/screens/panel/terminal_api")
local files_paths = require("@app/screens/files/paths")
local TermTab = require("@app/screens/panel/terminal_tab")
local control = require("@ds/control")
local store = require("@app/screens/chat/store")
local sessions = require("@account/sessions")
local checkouts = require("@app/screens/worktrees/data")

type Tab = state.Tab

local M = {}

-- How long until a terminal that couldn't be asked about is asked about again.
local AGAIN_MS = 5000

local target_of = files_paths.target_of

-- The launch belongs to the tab, which can move or remount while the engine is answering.
local starting: { [string]: boolean } = {}
-- Named state survives Reload Interface. An action can still be running in
-- the engine when the script that would receive its terminal id is gone.
local launching = ui.state("terminal_action_launching", {} :: { [string]: boolean })
local failures = ui.state("terminal_open_failures", {} :: { [string]: { key: string?, text: string? } })

M.title = TermTab.title

-- Consent is for this terminal id alone. No command, output or path is
-- included in panel_tabs, and an explicit new shell starts with history off.
function M.history_entry(tab: Tab): any
	local terminal = tab.terminal
	if not terminal or (tab.ended and not tab.history) or (tab.device and tab.device ~= sessions.now:peek().here) then
		return nil
	end
	local enable = not tab.history
	return {
		label = ui.t(if enable then "panel.terminal.keep" else "panel.terminal.forget"):get(),
		on_select = function()
			api.history(terminal, tab.device, if enable then "keep" else "forget"):after(function()
				state.set_history(tab.id, enable)
			end, function()
				toast.show { title = ui.t("panel.terminal.history_error"):get(), tone = "danger" }
			end)
		end,
	}
end

function M.closing(tab: Tab, done: (boolean) -> ())
	if tab.ended or not tab.terminal then
		done(false)
		return
	end
	api.status(tab.terminal, tab.device, tab.run ~= nil):after(function(s: any)
		if tab.run and s then
			state.set_result(tab.id, { output = s.output, code = s.code or (if not s.busy then TermTab.code(tab.id) else nil) })
		end
		done(s ~= nil and s.busy == true)
	end, function()
		done(true)
	end)
end

function M.close(tab: Tab)
	local t = TermTab.term(tab.id)
	if t then
		pcall(function()
			t:close()
		end)
	end
	TermTab.forget(tab.id)
	starting[tab.id] = nil
	launching:set_key(tab.id, nil)
	failures:set_key(tab.id, nil)
	if tab.terminal then
		api.close(tab.terminal, tab.device):after(function() end, function() end)
	end
end

export type Props = { key: string, tab: string, project: any?, session: any?, [any]: any }

M.Terminal = ui.component(function(props: Props): Node
	local key, id = props.key, props.tab
	local function tab(): Tab?
		state.of(key)
		return state.find(key, id)
	end
	local mounted = true
	ui.on_cleanup(function()
		mounted = false
	end)
	-- Where the tab is now, in the panel or the dock. A closed tab has neither.
	local function held(terminal: string?, device: string?, command: string?, claim: string?): boolean
		local at = state.place_of(id)
		if at then
			state.set_terminal(at, id, terminal, device, command, claim)
		end
		return at ~= nil
	end
	local function message(err: any): string
		return if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
	end
	local function fail(err: any)
		starting[id] = nil
		if not state.place_of(id) then
			return
		end
		local m = message(err)
		if m == "offline" then
			failures:set_key(id, { key = "panel.terminal.offline" })
		elseif string.find(string.lower(m), "unknown method", 1, true) then
			failures:set_key(id, { key = "panel.terminal.update" })
		else
			failures:set_key(id, { text = m })
		end
	end
	-- Only the running bridge can leave a claim. Don't start its timeout while the tab is hidden.
	local function claim(t: Tab)
		if not t.claim or starting[id] then
			return
		end
		starting[id] = true
		api.claimed(t.claim):after(function(terminal: string)
			starting[id] = nil
			if held(terminal, t.device, t.command) then
				api.command(terminal, t.device):after(function(command: string)
					held(terminal, t.device, command)
				end, function() end)
			else
				api.close(terminal, t.device):after(function() end, function() end)
			end
		end, function(err: any)
			M.close(t)
			if held(nil, t.device, nil) then
				fail(err)
			end
		end)
	end
	local checking = false
	local function open()
		local t0 = tab()
		if not mounted or not t0 or t0.ended or t0.command or starting[id] or checking then
			return
		end
		-- A failed launch waits for an explicit retry, even after switching away and back.
		if not t0.terminal and failures:peek()[id] then
			return
		end
		local target = target_of(props.project, props.session)
		if not target and (string.sub(key, 1, 5) == "page:" or key == state.NO_PROJECT) then
			target = { chat = key }
		end
		if not target then
			failures:set_key(id, { key = "panel.terminal.no_session" })
			return
		end
		local known, run = t0.terminal, t0.run
		local device = t0.device or (if run then run.device else nil) or target.device
		local function attach(terminal: string)
			starting[id] = true
			api.command(terminal, device):after(function(command: string)
				starting[id] = nil
				failures:set_key(id, nil)
				held(terminal, device, command)
			end, fail)
		end
		local function start()
			starting[id] = true
			api.start(target):after(function(r: any)
				starting[id] = nil
				held(nil, target.device, r.command, r.claim)
			end, fail)
		end
		if not known and run then
			if launching:peek()[id] then
				failures:set_key(id, { key = "panel.terminal.interrupted_launch" })
				return
			end
			local home_api = require("@app/screens/panel/home_api")
			starting[id] = true
			launching:set_key(id, true)
			home_api.run_action(run.space, run.chat, device, run.action):after(function(terminal: string)
				launching:set_key(id, nil)
				if held(terminal, device, nil) then
					attach(terminal)
				else
					starting[id] = nil
					api.close(terminal, device):after(function() end, function() end)
				end
			end, function(err: any)
				launching:set_key(id, nil)
				fail(err)
			end)
		elseif not known then
			start()
		elseif not t0.restored then
			attach(known)
		else
			-- A missing process is a result, never permission to start one.
			checking = true
			api.status(known, device, t0.history):after(function(s: any)
				checking = false
				if not mounted then
					return
				end
				failures:set_key(id, nil)
				if s and s.exited then
					TermTab.retire(t0, s)
				else
					attach(known)
				end
			end, function(err: any)
				checking = false
				if not mounted then
					return
				end
				-- Only the engine's word that it isn't there ends it. Other failures can be transient.
				if TermTab.missing(err) then
					failures:set_key(id, nil)
					TermTab.retire(t0)
				else
					fail(err)
					ui.after(AGAIN_MS, function()
						if mounted and failures:peek()[id] then
							open()
						end
					end)
				end
			end)
		end
	end
	-- (A chat whose worktree is still being made stands in the project's own folder: its shell waits, not to open there.)
	local whose: any = control.value(props.session)
	local waiting = ui.computed(function(): boolean
		local id = if type(whose) == "table" then whose.id else whose
		local t = tab()
		if not id or (t and (t.terminal or t.ended)) then
			return false
		end
		for _, c in sessions.now:get().chats do
			if c.id == id then
				return store.awaits_worktree(c, checkouts.project(c.project))
			end
		end
		return false
	end)
	local begun = false
	ui.effect(function()
		if not waiting:get() and not begun then
			begun = true
			ui.after(0, open)
		end
	end)
	local function kind(): string
		if waiting:get() then
			return "waiting"
		end
		if failures:get()[id] then
			return "failed"
		end
		local t = tab()
		if t and t.ended then
			return if t.history then "saved" else "ended"
		end
		return if t and t.command then "ready" else "opening"
	end
	return ui.column {
		id = `panel-terminal-{id}`,
		w_full = true,
		grow = 1,
		min_h = 0,
		ui.presence(kind, function(which: string): Node
			if which == "ended" or which == "saved" then
				local t = tab() :: Tab
				local result = t.result or {}
				return ui.column {
					w_full = true, grow = 1, min_h = 0, p = "$space.3", gap = "$space.2",
					ui.text { if result.code then ui.t("panel.terminal.exit_code", { code = result.code }) else ui.t("panel.terminal.ended") },
					if result.cwd then ui.text { result.cwd, literal = true, wrap = true, color = "$text.secondary" } else nil,
					ui.scroll {
						w_full = true, grow = 1, min_h = 0,
						ui.text { result.output or "", literal = true, wrap = true, font = "$font.mono", text_size = "$font.size.sm" },
					},
					ds.Button { ui.t(if t.run then "panel.terminal.run_again" else "panel.terminal.new_shell"), size = "sm", on_click = function()
						M.close(t)
						state.again(key, id)
					end },
				}
			elseif which == "failed" then
				local why = failures:peek()[id]
				return ds.EmptyState {
					icon = "terminal",
					size = "sm",
					fill = true,
					title = ui.t("panel.terminal.failed") :: any,
					body = (if why and why.key then ui.t(why.key) else (if why then why.text else nil) or "") :: any,
					action = {
						label = ui.t("panel.terminal.retry") :: any,
						on_click = function()
							failures:set_key(id, nil)
							launching:set_key(id, nil)
							open()
						end,
					},
				}
			elseif which == "waiting" then
				return ds.EmptyState {
					size = "sm",
					fill = true,
					title = ui.t("panel.dock.waiting") :: any,
					body = ui.t("panel.dock.waiting_hint") :: any,
				}
			elseif which == "opening" then
				return ui.column { w_full = true, grow = 1 }
			end
			local t = tab() :: Tab
			local term = api.term(id, {
				command = t.command,
				cwd = "~",
				on_command = function(code: number?)
					TermTab.ended(id, code)
				end,
			})
			TermTab.attached(id, term)
			claim(t)
			ui.on_cleanup(state.focuser(props.key, id, function()
				if term and term.focus then
					term:focus()
				end
			end))
			return ui.column {
				w_full = true,
				grow = 1,
				min_h = 0,
				px = "$space.2",
				pt = "$space.2",
				api.view {
					term = term,
					label = ui.t("panel.terminal.label"),
					relative = true,
					w_full = true,
					grow = 1,
					min_h = 0,
				},
			}
		end, { w_full = true, grow = 1, min_h = 0 }),
	}
end)

return M
