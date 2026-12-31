--!strict
-- What a terminal's tab says, in the panel and in the dock: what runs in it, and how it's going. Whether something runs is asked of the
-- engine as the terminal's title changes, and every few seconds while its strip shows.

local Icon = require("@ds/icon")
local SessionRow = require("@ds/session_row")
local TabStrip = require("@ds/tab_strip")
local api = require("@app/screens/panel/terminal_api")
local state = require("@app/screens/panel/state")

local M = {}

-- A command past this long is a server: a still dot, not the pulse.
local LONG_MS = 60000
local EVERY_MS, SETTLE_MS = 2500, 300

type Status = { busy: boolean, since: number?, long: boolean?, ended: string?, command: string? }
local statuses = ui.state("terminal_tab_status", {} :: { [string]: Status })
local platform = ui.shared("platform", "")

-- The sessions attached in this run, by tab. (Asking zgx for one it hasn't would start a shell of its own.)
local terms: { [string]: any } = {}
-- Reading the badge clears it, but the result is still useful on reopen.
local codes: { [string]: number } = {}
function M.code(id: string): number?
	return codes[id]
end
-- Responses can arrive after a newer status or the command's exit event.
local sequence = 0
local applied: { [string]: number } = {}
local attached = ui.state("terminal_tab_attached", 0)
function M.attached(id: string, term: any)
	if terms[id] ~= term then
		terms[id] = term
		attached:set(attached:peek() + 1)
	end
end
function M.term(id: string): any
	attached:get()
	return terms[id]
end
function M.forget(id: string)
	terms[id] = nil
	codes[id] = nil
	applied[id] = nil
	statuses:set_key(id, nil)
end

function M.focused(id: string): boolean
	local term = M.term(id)
	if not term then
		return false
	end
	local ok, on = pcall(function(): any
		return term.focused
	end)
	return ok and on == true
end

local function osc_title(id: string): string?
	local term = M.term(id)
	if not term then
		return nil
	end
	local ok, title = pcall(function(): any
		return term.title
	end)
	return if ok and type(title) == "string" and title ~= "" then title else nil
end

function M.title(tab: any): string
	-- The Windows bridge signals a connection loss through the console
	-- title so the status never becomes part of the shell's output.
	local title = osc_title(tab.id)
	if title == "Reconnecting..." and platform:peek() == "windows" then
		return "Reconnecting…"
	end
	if tab.title and tab.title ~= "" then
		return tab.title
	end
	local s = statuses:get()[tab.id]
	return (if s and s.busy then s.command else nil) or title or ui.t("panel.tab.terminal", { n = tab.n or 1 }):get()
end

-- "working", "running" (a server), "done", "failed"; nil at a prompt.
function M.kind(id: string): string?
	local s = statuses:get()[id]
	if not s then
		return nil
	end
	return if s.busy then (if s.long then "running" else "working") else s.ended
end

function M.lead(tab: any): Node
	local id = tab.id
	return ui.presence(function(): string
		return M.kind(id) or ""
	end, function(kind: string): Node
		if kind == "" then
			return Icon { name = "terminal", size = 16 }
		elseif kind == "running" then
			return TabStrip.Dot("running")
		end
		return SessionRow.state(kind :: any)
	end)
end

-- (A command ended: its exit code, where the shell tells it.)
function M.ended(id: string, code: number?)
	if code and terms[id] then
		codes[id] = code
		applied[id] = sequence
		statuses:set_key(id, { busy = false, ended = if code == 0 then "done" else "failed" })
	end
end
-- Looked at: how the last command ended is known.
function M.seen(id: string)
	local s = statuses:peek()[id]
	if s and s.ended then
		statuses:set_key(id, { busy = s.busy, since = s.since, long = s.long, command = s.command })
	end
end

-- Both a saved tab and a still-open window can discover an engine restart.
-- Never treat a disconnected device or a timeout as a missing terminal.
function M.missing(err: any): boolean
	local message = if type(err) == "table" then err.message else err
	return string.find(string.lower(tostring(message)), "terminal not found", 1, true) ~= nil
end

function M.retire(tab: any, status: any?)
	local id = tab.id
	local function finish(record: any?)
		local key = state.place_of(id)
		local current = if key then state.find(key, id) else nil
		if not current or current.terminal ~= tab.terminal or current.ended then
			return
		end
		local term = terms[id]
		if term then
			pcall(function()
				term:close()
			end)
			M.forget(id)
		end
		local result = record or {}
		if status and status.output then
			result = { output = status.output, code = status.code, cwd = result.cwd }
		end
		state.set_result(id, if current.history then result else nil, true)
	end
	if tab.history then
		api.history(tab.terminal, tab.device, "read"):after(finish, function()
			finish(nil)
		end)
	else
		finish(nil)
	end
end

function M.check(tab: any)
	if tab.ended or not tab.terminal then
		return
	end
	local id = tab.id
	sequence += 1
	local poll = sequence
	api.status(tab.terminal, tab.device):after(function(now: any)
		if type(now) ~= "table" or not terms[id] or poll <= (applied[id] or 0) then
			return
		end
		applied[id] = poll
		local was = statuses:peek()[id]
		local busy = now.busy == true
		local since = if busy then (if was and was.busy then was.since else ui.now()) else nil
		local next: Status = {
			busy = busy,
			since = since,
			long = since ~= nil and ui.now() - since >= LONG_MS,
			ended = if busy then nil elseif was then was.ended else nil,
			command = if busy and type(now.command) == "string" and now.command ~= "" then now.command else nil,
		}
		if not was or was.busy ~= next.busy or was.long ~= next.long or was.command ~= next.command or was.since ~= next.since then
			statuses:set_key(id, next)
		end
	end, function(err: any)
		if tab.history and terms[id] and poll > (applied[id] or 0) and M.missing(err) then
			applied[id] = poll
			M.retire(tab)
		end
	end)
end

-- Mounted beside a strip while it shows: keeps its terminals' statuses.
M.Watch = ui.component(function(props: { tabs: () -> { any }, front: () -> string? }): Node
	local function each()
		for _, t in props.tabs() do
			if t.kind == "terminal" then
				M.check(t)
			end
		end
	end
	-- (A title that changed says something started or ended there: that one is asked about, once it holds still.)
	local titles: { [string]: string } = {}
	local changes: { [string]: number } = {}
	ui.effect(function()
		for _, t in props.tabs() do
			local title = if t.kind == "terminal" and t.terminal then osc_title(t.id) or "" else nil
			if title and titles[t.id] ~= title then
				titles[t.id] = title
				local n = (changes[t.id] or 0) + 1
				changes[t.id] = n
				ui.after(SETTLE_MS, function()
					if changes[t.id] == n then
						M.check(t)
					end
				end)
			end
		end
	end)
	ui.every(EVERY_MS, each)
	ui.effect(function()
		local id = props.front()
		if id and M.kind(id) then
			M.seen(id)
		end
	end)
	return ui.div { hidden = true }
end)

return M
