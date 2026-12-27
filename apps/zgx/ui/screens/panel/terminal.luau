-- A terminal tab: a shell on the session's device, in its folder, through the engine's terminal calls (src/terminal.rs), drawn by zgx's terminal.

local ds = require("@ds")
local state = require("@app/screens/panel/state")
local api = require("@app/screens/panel/terminal_api")
local files_paths = require("@app/screens/files/paths")
local TermTab = require("@app/screens/panel/terminal_tab")
local control = require("@ds/control")
local store = require("@app/screens/chat/store")
local sessions = require("@account/sessions")

type Tab = state.Tab

local M = {}

-- How long until a terminal that couldn't be asked about is asked about again.
local AGAIN_MS = 5000

local target_of = files_paths.target_of

M.title = TermTab.title

function M.closing(tab: Tab, done: (boolean) -> ())
	if not tab.terminal then
		done(false)
		return
	end
	api.status(tab.terminal, tab.device):after(function(s: any)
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
	local failed = ui.use_state(nil :: { key: string?, text: string? }?)
	local mounted = true
	ui.on_cleanup(function()
		mounted = false
	end)
	local function open()
	local t0 = tab()
	if t0 and not t0.command then
		local target = target_of(props.project, props.session)
		if not target and (string.sub(key, 1, 5) == "page:" or key == state.NO_PROJECT) then
			target = { chat = key }
		end
		if not target then
			failed:set({ key = "panel.terminal.no_session" })
		else
			local function fail(err: any)
				local m = if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
				if m == "offline" then
					failed:set({ key = "panel.terminal.offline" })
				elseif string.find(string.lower(m), "unknown method", 1, true) then
					failed:set({ key = "panel.terminal.update" })
				else
					failed:set({ text = m })
				end
			end
			-- (Where it stands by now, the panel or the dock; closed meanwhile, nowhere.)
			local function held(terminal: string, device: string?, command: string?): boolean
				local at = state.place_of(id)
				if at then
					state.set_terminal(at, id, terminal, device, command)
				end
				return at ~= nil
			end
			local known = t0.terminal
			local run = t0.run
			if not known and run then
				local home_api = require("@app/screens/panel/home_api")
				home_api.run_action(run.space, run.chat, run.device, run.action):after(function(terminal: string)
					if not held(terminal, run.device, nil) then
						api.close(terminal, run.device):after(function() end, function() end)
						return
					end
					api.command(terminal, run.device):after(function(command: string)
						held(terminal, run.device, command)
					end, fail)
				end, fail)
			else
				local function attach(terminal: string)
					api.command(terminal, target.device):after(function(command: string)
						state.set_terminal(key, id, terminal, target.device, command)
					end, fail)
				end
				local function start()
					api.start(target):after(function(r: any)
						state.set_terminal(key, id, nil, target.device, r.command, r.claim)
						api.claimed(r.claim):after(function(terminal: string)
							if held(terminal, target.device, r.command) then
								api.command(terminal, target.device):after(function(command: string)
									held(terminal, target.device, command)
								end, function() end)
							else
								api.close(terminal, target.device):after(function() end, function() end)
							end
						end, function() end)
					end, fail)
				end
				if not known then
					start()
				elseif not t0.restored then
					attach(known)
				else
					-- From before the app was opened: still there, or gone since. An action isn't run again unasked.
					local function gone()
						if run then
							state.close(key, id, true)
						else
							start()
						end
					end
					api.status(known, target.device):after(function(s: any)
						failed:set(nil)
						if s and s.exited then
							gone()
						else
							attach(known)
						end
					end, function(err: any)
						local m = if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
						-- (Only the engine's word that it isn't there ends it. Anything else says nothing about the shell: it's looked for again.)
						if string.find(string.lower(m), "terminal not found", 1, true) then
							failed:set(nil)
							gone()
						else
							fail(err)
							ui.after(AGAIN_MS, function()
								if mounted and failed:peek() then
									open()
								end
							end)
						end
					end)
				end
			end
		end
	end
	end
	-- (A chat whose worktree is still being made stands in the project's own folder: its shell waits, not to open there.)
	local whose: any = control.value(props.session)
	local waiting = ui.computed(function(): boolean
		local id = if type(whose) == "table" then whose.id else whose
		local t = tab()
		if not id or (t and t.terminal) then
			return false
		end
		for _, c in sessions.now:get().chats do
			if c.id == id then
				for _, p in sessions.projects:get() do
					if p.id == c.project then
						return store.awaits_worktree(c, p)
					end
				end
				return store.awaits_worktree(c, nil)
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
		if failed:get() then
			return "failed"
		end
		local t = tab()
		return if t and t.command then "ready" else "opening"
	end
	return ui.column {
		id = `panel-terminal-{id}`,
		w_full = true,
		grow = 1,
		min_h = 0,
		ui.presence(kind, function(which: string): Node
			if which == "failed" then
				local why = failed:peek()
				return ds.EmptyState {
					icon = "terminal",
					size = "sm",
					fill = true,
					title = ui.t("panel.terminal.failed") :: any,
					body = (if why and why.key then ui.t(why.key) else (if why then why.text else nil) or "") :: any,
					action = {
						label = ui.t("panel.terminal.retry") :: any,
						on_click = function()
							failed:set(nil)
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
