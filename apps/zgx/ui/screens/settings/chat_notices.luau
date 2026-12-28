-- A chat you aren't looking at finished, failed or needs you: one toast per
-- chat, with Open, replaced as its state changes and gone once you open it or
-- it goes on. With the window in the background the system's banner says it
-- (crates/engine desktop_notify), as it does in front too when banners aren't
-- kept to the background; then no toast repeats it. Settings → Notifications
-- off means neither.

local host = require("@app/screens/settings/host")
local boundary = require("@app/screens/shell/boundary")
local sessions = require("@account/sessions")
local toast = require("@ds/toast")
local locale = require("@ds/locale")

local M = {}

export type Kind = "done" | "request" | "attention"

local TONE: { [Kind]: toast.Tone } = { done = "success", request = "warning", attention = "danger" }
-- What each chat's toast says now.
local said = ui.state("settings_chat_notices", {} :: { [string]: Kind })

-- What a chat is asked to keep to itself, per chat: "done", "needs". The engine's banners read it too.
local quiet = ui.state("settings_quiet_chats", {} :: { [string]: { string } })
local function heed(prefs: any)
	if type(prefs) == "table" and type(prefs.quiet) == "table" then
		quiet:set(prefs.quiet)
	end
end
-- Asked once a window: a reload keeps what it heard.
local asked = ui.state("settings_quiet_asked", false)
if not asked:peek() then
	asked:set(true)
	host.call("notifications.get"):after(heed, function()
		asked:set(false)
	end)
end
function M.tells(id: string, about: "done" | "needs"): boolean
	return table.find(quiet:get()[id] or {}, about) == nil
end
function M.set_tells(ids: { string }, about: "done" | "needs", on: boolean)
	local known: { [string]: boolean } = {}
	local now = sessions.now:peek()
	for _, list in { now.chats, now.archived or {} } do
		for _, c in list do
			known[c.id] = true
		end
	end
	local next_quiet: { [string]: { string } } = {}
	for id, kinds in quiet:peek() do
		if known[id] then
			next_quiet[id] = table.clone(kinds)
		end
	end
	for _, id in ids do
		local kinds = next_quiet[id] or {}
		local at = table.find(kinds, about)
		if on and at then
			table.remove(kinds, at)
		elseif not on and not at then
			table.insert(kinds, about)
		end
		next_quiet[id] = if #kinds > 0 then kinds else nil
	end
	local was = quiet:peek()
	quiet:set(next_quiet)
	host.call("notifications.set", { quiet = next_quiet }):after(function() end, function()
		quiet:set(was)
	end)
end

local function key(id: string): string
	return `chat:{id}`
end

local function on_screen(id: string): boolean
	local route: any = boundary.load("@app/screens/shell/route")
	local split: any = boundary.load("@app/screens/shell/split")
	return (route ~= nil and route.current:get().session == id) or (split ~= nil and table.find(split.members:get(), id) ~= nil)
end

function M.say(id: string, kind: Kind)
	if ui.window.active:peek() == false or not M.tells(id, if kind == "done" then "done" else "needs") then
		return
	end
	host.call("notifications.get"):after(function(prefs: any)
		if type(prefs) ~= "table" or prefs.desktop == false or prefs.background_only == false then
			return
		end
		local now = sessions.now:peek()
		local chat: sessions.Chat? = nil
		for _, c in now.chats do
			if c.id == id then
				chat = c
			end
		end
		if not chat or on_screen(id) then
			return
		end
		local about = {}
		for _, p in now.projects do
			if p.id == chat.project then
				table.insert(about, p.name)
			end
		end
		if chat.branch then
			table.insert(about, chat.branch)
		end
		said:set_key(id, kind)
		toast.show {
			key = key(id),
			title = locale.s(`shell.chat_notice.{kind}`, { title = chat.title }),
			body = if #about > 0 then table.concat(about, " · ") else nil,
			tone = TONE[kind],
			stays = kind == "request",
			action = {
				label = locale.s("common.open"),
				run = function()
					local route: any = boundary.load("@app/screens/shell/route")
					if route then
						route.open_session(id)
					end
				end,
			},
		}
	end, function() end)
end

-- Seen, or no longer so: its toast goes.
ui.effect(function()
	local now = sessions.now:get()
	local status: { [string]: string } = {}
	for _, c in now.chats do
		status[c.id] = c.status or ""
	end
	for id, kind in said:get() do
		local s = status[id]
		local over = s == nil
			or (kind == "request" and s ~= "input")
			or (kind == "attention" and s ~= "failed")
			or (kind == "done" and (s == "working" or s == "waiting"))
		if over or on_screen(id) then
			toast.put_away_key(key(id))
			said:set_key(id, nil)
		end
	end
end)

return M
