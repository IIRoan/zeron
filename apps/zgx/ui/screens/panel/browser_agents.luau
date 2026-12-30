-- Agents driving the browser: the engine's `browser_*` tools, as the Linux
-- desktop app had them (crates/ui/src/shell/browser_control.rs). A tab is
-- its chat's alone, and an agent uses it only while its bar's bot toggle is
-- on: off for a tab a person opens, on for one an agent opens, checked
-- again as each request runs. An agent opens tabs of its own with nobody
-- asked (the engine lets a chat with full access): their pages have a
-- session (cookies, storage) per chat, apart from the person's, so none of
-- the person's logins, and gone with the app (the host deletes it at the
-- next start). The host (src/browser_agents.rs) lists the
-- window's tabs to the engine and hands each request here, where the pages
-- are: navigation through the page's controller, reading and filling
-- through the desktop app's page script (`automation`, the host's), and a
-- person's click, typing and keys, and the page's picture, as WebKit takes
-- them (`web:click`, `type`, `key`, `snapshot`).
--
--   Agents.enabled(id)        whether agents may use the tab (tracked)
--   Agents.set_enabled(id, on)
--   Agents.showing(id)        a page view shows the tab: what it returns ends that
--   Agents.Stage {}           boxes, out of sight, for agents' tabs no view shows
--                             (a page exists only while a box shows it)
--   Agents.hooks              screens/panel/browser's: page(id) (the tab's page,
--                             if it has one), make(tab) (it, made as the
--                             browser makes them), close(tab), title(tab)

local state = require("@app/screens/panel/state")
local api = require("@app/screens/panel/browser_api")
local sessions = require("@account/sessions")
local toast = require("@ds/toast")

type Tab = state.Tab

local M = {}

M.hooks = {
	page = function(_id: string): any
		return nil
	end,
	make = function(_tab: Tab): any
		return nil
	end,
	close = function(_tab: Tab) end,
	title = function(_tab: Tab): string?
		return nil
	end,
	watch_title = function(_id: string, _web: any) end,
}

local enabled = ui.state("browser_agents_enabled", {} :: { [string]: boolean })
-- An explicit handover survives a change of view, but never a closed tab.
-- A personal page that was never shared has no handover to offer.
local manual = ui.state("browser_agents_manual", {} :: { [string]: boolean })
local shown = ui.state("browser_agents_shown", {} :: { [string]: number })
-- Requests handed to the page already (kept over a reload: none runs twice).
local taken = ui.state("browser_agents_taken", {} :: { [string]: boolean })
local requests = ui.shared("browser_agents.requests", {})
-- This run of the app, in its agents' sessions' names (kept over a reload).
local this_run = ui.shared("browser_agents.run", "0-0")
-- Use a number per chat. WebKit turns punctuation in profile names into
-- underscores, which would otherwise collapse distinct chat IDs.
local numbers = ui.state("browser_agents_sessions", {} :: { [string]: number })
local next_number = ui.state("browser_agents_next", 1)
local function session(chat: string): string
	local n = numbers:peek()[chat]
	if not n then
		n = next_number:peek()
		next_number:set(n + 1)
		numbers:set_key(chat, n)
	end
	return `agent-{this_run:peek()}-{n}`
end
-- As many tabs as a chat's agent has at once: each is a page in memory.
local MOST = 8

function M.enabled(id: string): boolean
	return enabled:get()[id] == true
end

-- An agent acting on a tab, from its first action until 2s after its last:
-- what it did, when, and (a click) where on the page.
export type Driving = { action: string, at: number, x: number?, y: number? }
local driving = ui.state("browser_agents_driving", {} :: { [string]: Driving })
local QUIET = 2000

-- Async page callbacks belong to one uninterrupted grant of control.
local grants: { [string]: {} } = {}
function M.set_enabled(id: string, on: boolean)
	manual:set_key(id, nil)
	enabled:set_key(id, if on then true else nil)
	if not on then
		grants[id] = nil
		driving:set_key(id, nil)
	end
end

function M.take_over(id: string)
	if enabled:peek()[id] then
		M.set_enabled(id, false)
		manual:set_key(id, true)
	end
end

function M.manual(id: string): boolean
	return manual:get()[id] == true
end

function M.driving(id: string): Driving?
	return driving:get()[id]
end

local function acting(id: string, action: string, point: { x: number, y: number }?)
	local at = ui.now()
	driving:set_key(id, { action = action, at = at, x = point and point.x, y = point and point.y })
	ui.after(QUIET, function()
		local now = driving:peek()[id]
		if now and now.at == at then
			driving:set_key(id, nil)
		end
	end)
end

function M.showing(id: string): () -> ()
	shown:set_key(id, (shown:peek()[id] or 0) + 1)
	return function()
		local n = (shown:peek()[id] or 1) - 1
		shown:set_key(id, if n > 0 then n else nil)
	end
end

-- Every chat's browser tabs (a project's panel has no chat to act for).
local function chat_tabs(sessions: { [string]: any }): { { chat: string, tab: Tab } }
	local out = {}
	for key, s in sessions do
		local chat = string.match(key, "^chat:(.+)$")
		if chat then
			for _, t in s.tabs do
				if t.kind == "browser" then
					table.insert(out, { chat = chat, tab = t })
				end
			end
		end
	end
	return out
end

-- The host's action, where there is one (src/browser_agents.rs: the Linux
-- app's main window; not other platforms, nor tests): the browser works
-- without agents all the same.
local function host(action: string, value: any)
	pcall(ui.invoke, action, value)
end

local function reply(id: string, value: any, err: string?)
	host("browser_agents.reply", { id = id, value = value, error = err })
end

-- A deleted chat has no panel where its pages can be closed. Stop the
-- staged pages too, and don't reopen one from a request awaiting dispatch.
sessions.on_deleted = function(chat: string)
	local key = `chat:{chat}`
	local s = state.sessions:peek()[key]
	if s then
		for _, t in s.tabs do
			if t.kind == "browser" then
				M.hooks.close(t)
				state.close(key, t.id, true)
			end
		end
	end
	numbers:set_key(chat, nil)
	for _, r in requests:peek() do
		if r.chat == chat and not taken:peek()[r.id] then
			taken:set_key(r.id, true)
			reply(r.id, nil, "browser_closed")
		end
	end
end

local KEYS = {
	Enter = true, Tab = true, Escape = true, Backspace = true, Delete = true,
	ArrowLeft = true, ArrowRight = true, ArrowUp = true, ArrowDown = true,
	Home = true, End = true, PageUp = true, PageDown = true, Space = true,
}

-- The page's work, once the tab is checked: what the desktop app's page did.
local function page_work(r: any, web: any)
	local grant = grants[r.tab] or {}
	grants[r.tab] = grant
	local function revoked(): boolean
		if grants[r.tab] == grant then
			return false
		end
		reply(r.id, nil, "browser_disabled: agent control was turned off")
		return true
	end
	local c = r.command
	local action = c.action
	if action == "screenshot" then
		-- (The app makes the PNG of it.)
		web:snapshot():after(function(picture: any)
			if not revoked() then
				host("browser_agents.picture", { id = r.id, picture = picture })
			end
		end, function(err: any)
			reply(r.id, nil, `browser_screenshot_failed: {if err then err.message else "no picture"}`)
		end)
		return
	end
	if action == "evaluate" then
		web:eval(c.script, function(value: any, err: string?)
			if not revoked() then
				reply(r.id, value, err)
			end
		end)
		return
	end
	if action == "type" then
		web:type(c.text)
		reply(r.id, { ok = true })
		return
	end
	if action == "keypress" then
		local key = c.key
		if not (KEYS[key] or utf8.len(key) == 1) then
			reply(r.id, nil, "browser_invalid_key: use Enter, Tab, Escape, arrow keys, or one character")
			return
		end
		web:key(key)
		reply(r.id, { ok = true })
		return
	end
	-- snapshot, click, fill, select, scroll: the page script.
	web:eval(r.automation, function(value: any, err: string?)
		if revoked() then
			return
		end
		if err then
			reply(r.id, nil, err)
		elseif type(value) == "table" and type(value.error) == "string" then
			reply(r.id, nil, value.error)
		elseif action == "click" then
			local point = if type(value) == "table" then value.point else nil
			if type(point) ~= "table" or type(point.x) ~= "number" or type(point.y) ~= "number" then
				reply(r.id, nil, "browser_invalid_target")
				return
			end
			acting(r.tab, "click", point)
			web:click(point.x, point.y)
			-- Answered once the page has had the click (it may navigate).
			web:eval("({clicked:true})", function(done: any, e: string?)
				reply(r.id, done, e)
			end)
		else
			reply(r.id, value)
		end
	end)
end

-- A tab agents may use, beside the chat's others, not in front (the
-- person's tab stays theirs): in the session of the tab it comes from, else
-- in the chat's agents' own. Nil at the most a chat has.
local function open_tab(chat: string, url: string, from: Tab?): string?
	local on, n = enabled:peek(), 0
	for _, it in chat_tabs(state.sessions:peek()) do
		if it.chat == chat and on[it.tab.id] then
			n += 1
		end
	end
	if n >= MOST then
		return nil
	end
	-- (Its id is never one a tab kept from an earlier run has: agents may use this tab alone.)
	local id = state.new_id()
	local profile = if from then from.profile else session(chat)
	enabled:set_key(id, true)
	state.add_behind(`chat:{chat}`, { id = id, kind = "browser", url = url, profile = profile })
	return id
end

-- A link of a tab agents use that opens one of its own: agents may use that
-- too. In front for the person's own click. False: the tab isn't agents'.
function M.popup(key: string, id: string, url: string): boolean
	local from = state.find(key, id)
	local chat = string.match(key, "^chat:(.+)$")
	if not (from and chat) then
		return false
	end
	if not enabled:peek()[id] then
		if not from.profile then
			return false
		end
		-- Take over revokes control but keeps this page's session for its links.
		state.open(key, "browser", { url = url, profile = from.profile })
		return true
	end
	local made = open_tab(chat, url, from)
	if shown:peek()[id] then
		if not made then
			toast.show { tone = "warning", title = ui.t("panel.browser.agent.tab_limit", { n = MOST }) }
		elseif not driving:peek()[id] then
			state.activate(key, made)
		end
	end
	return true
end

local function run(r: any)
	local key = `chat:{r.chat}`
	local c = r.command
	local action = c.action
	local t = if r.tab then state.find(key, r.tab) else nil
	-- (A new tab of the agent's own names no other.)
	if r.tab or action ~= "new_tab" then
		if not t or t.kind ~= "browser" then
			-- (Another chat's tab, or one closed since it was listed.)
			local elsewhere = false
			for _, it in chat_tabs(state.sessions:peek()) do
				if it.tab.id == r.tab then
					elsewhere = true
				end
			end
			reply(r.id, nil, if elsewhere then "browser_denied: tab belongs to another chat" else "browser_closed")
			return
		end
		if not enabled:peek()[t.id] then
			reply(r.id, nil, "browser_disabled: agent control was turned off")
			return
		end
	end
	if action == "new_tab" then
		if not api.allowed(c.url) then
			reply(r.id, nil, "Only explicit http and https links are supported.")
			return
		end
		local id = open_tab(r.chat, c.url, t)
		if not id then
			reply(r.id, nil, `browser_too_many_tabs: this chat's agent has {MOST} open; close one with browser_close_tab`)
			return
		end
		acting(id, "navigate")
		reply(r.id, { tab = id, loading = true })
		return
	end
	assert(t)
	if action ~= "close" then
		acting(t.id, action)
	end
	if action == "close" then
		M.hooks.close(t)
		state.close(key, t.id, true)
		reply(r.id, { ok = true })
		return
	end
	local web = M.hooks.page(t.id)
	if not web then
		reply(r.id, nil, "browser_loading: the tab's page isn't open yet; try again")
		return
	end
	if action == "navigate" then
		if not api.allowed(c.url) then
			reply(r.id, nil, "Only explicit http and https links are supported.")
			return
		end
		state.set_url(key, t.id, c.url)
		web:load(c.url)
		reply(r.id, { ok = true })
		return
	end
	if action == "back" or action == "forward" or action == "reload" then
		if action == "back" then
			web:back()
		elseif action == "forward" then
			web:forward()
		else
			web:reload()
		end
		reply(r.id, { ok = true })
		return
	end
	local failed = type(web.error) == "string" and web.error ~= ""
	-- (No progress yet: its process still starts, and what's asked of it now would be lost.)
	if web.loading or (not failed and (web.progress or 0) == 0) then
		reply(r.id, nil, "browser_loading: wait for the page to finish loading")
		return
	end
	if failed then
		reply(r.id, nil, `browser_page_error: {web.error}`)
		return
	end
	page_work(r, web)
end

-- The window's tabs for the engine, as they change.
ui.effect(function()
	local list = {}
	local on = enabled:get()
	for _, it in chat_tabs(state.sessions:get()) do
		local t = it.tab
		local web = M.hooks.page(t.id)
		local url = if web and type(web.url) == "string" and web.url ~= "" then web.url else t.url
		-- (A page's own title: one on agents' stage has no view to tell it.)
		local title = if web and type(web.title) == "string" and web.title ~= "" then web.title else M.hooks.title(t)
		table.insert(list, {
			tab = t.id,
			chat = it.chat,
			title = title or "",
			url = url,
			loading = web ~= nil and web.loading == true,
			enabled = on[t.id] == true,
			agentOwned = t.profile ~= nil,
		})
	end
	host("browser_agents.tabs", list)
end)

-- The effect's timer is cancelled whenever the host adds or removes a
-- request. Claim only the work we actually start, from the latest list.
ui.effect(function()
	local list = requests:get()
	local seen = taken:peek()
	local live = {}
	local pending = false
	for _, r in list do
		live[r.id] = true
		if not seen[r.id] then
			pending = true
		end
	end
	if pending then
		ui.after(0, function()
			for _, r in requests:peek() do
				if not taken:peek()[r.id] then
					taken:set_key(r.id, true)
					local ok, err = pcall(run, r)
					if not ok then
						reply(r.id, nil, `browser_failed: {err}`)
					end
				end
			end
		end)
	end
	-- (Answered ones leave the host's list: forgotten here too.)
	for id in seen do
		if not live[id] then
			taken:set_key(id, nil)
		end
	end
end)

-- An agent's tab no view shows: a box out of sight (transparent, taking no
-- pointer), so its page lives and answers.
local staged = ui.computed(function(): { Tab }
	local on, showing = enabled:get(), shown:get()
	local out = {}
	for _, it in chat_tabs(state.sessions:get()) do
		if on[it.tab.id] and not showing[it.tab.id] then
			table.insert(out, it.tab)
		end
	end
	return out
end)

M.Stage = ui.component(function(): Node
	-- (Mounted, never drawn, opacity 0: a page has a window's size, 1280 by
	-- 800, until a box of it is first drawn, and then keeps that one's. Drawn,
	-- each would take its size in the window's 64 MB for pages' pictures, past
	-- which the window draws no frame at all.)
	return ui.div {
		id = "browser-agents-stage",
		absolute = true,
		left = 0,
		top = 0,
		w = 1,
		h = 1,
		overflow = "hidden",
		opacity = 0,
		pointer_events = "none",
		aria_hidden = true,
		ui.each(staged, function(t: Tab): Node
			local web = M.hooks.make(t)
			if not web then
				return ui.div {}
			end
			if t.url and not (type(web.url) == "string" and web.url ~= "" and web.url ~= "about:blank") then
				local url = t.url
				ui.after(0, function()
					web:load(url)
				end)
			end
			-- A redirect, link or history step changes the page without an
			-- explicit navigate command. Keep the strip and reopen URL current.
			M.hooks.watch_title(t.id, web)
			ui.effect(function()
				local url = web.url
				if type(url) == "string" and api.allowed(url) then
					local key = state.place_of(t.id)
					if key then
						state.set_url(key, t.id, url)
					end
				end
			end)
			return api.view {
				web = web,
				absolute = true,
				left = 0,
				top = 0,
				pointer_events = "none",
				on_new_window = function(url: string)
					local key = state.place_of(t.id)
					if key and api.allowed(url) then
						M.popup(key, t.id, url)
					end
				end,
			}
		end, { key = function(t: Tab): string
			return t.id
		end }),
	}
end)

M.run = run -- (the tests')

return M
