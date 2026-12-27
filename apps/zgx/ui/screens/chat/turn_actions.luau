-- What a chat's turns offer (ds/turn's Actions), for one chat: the main
-- window's, a side chat's, a split pane's.

local T = require("@ds/transcript")
local Ask = require("@ds/composer_ask")
local locale = require("@ds/locale")
local sessions = require("@account/sessions")
local lanes = require("@app/screens/chat/lanes")
local prefs = require("@app/screens/settings/prefs")
local shared = require("@app/screens/chat/shared")
local store = require("@app/screens/chat/store")
local boundary = require("@app/screens/shell/boundary")
local Worktrees = require("@app/screens/worktrees/data")

local M = {}

export type Bind = {
	id: () -> string?,
	session: () -> any,
	messages: any,
	-- Whether Enter would say yes to what is asked, and Esc no.
	allows: (() -> boolean)?,
	-- The chat its tabs open beside: itself, or a side chat's own parent.
	home: () -> string?,
	-- Its transcript's name, when it isn't the page's.
	name: string?,
	-- What its own composer sends with and its model picker, when it isn't the page's.
	picks: (() -> { [string]: any }?)?,
	open_model: (() -> ())?,
}

-- Source control asked for at a scope; its plugin reads it (zeron-git's view).
local source = ui.shared("zeron.source_control", nil :: any)
local GIT = { "zeron-git", "git" }
local plugins = ui.shared("plugins", { list = {} } :: any)
function M.git_plugin(): string?
	for _, id in GIT do
		for _, p in (plugins:get() or {}).list or {} do
			if p.id == id and p.status == "on" then
				return id
			end
		end
	end
	return nil
end

local asked = 0
-- What a turn changed ("turn"), or all that isn't committed ("working").
-- (`side`: a side chat in the same checkout, whose turn it is.)
function M.review(chat: string, scope: string?, side: string?)
	local plugin = M.git_plugin()
	local panel: any = boundary.load("@app/screens/panel")
	if not plugin or not panel then
		return
	end
	asked += 1
	source:set { chat = chat, scope = scope or "turn", side = side, n = asked }
	panel.open_plugin_tab(chat, {
		plugin = plugin,
		kind = "git-changes",
		title = "Source control",
		icon = "git-branch",
		data = { session = chat, scope = scope or "turn", opened = `{scope or "turn"}:{asked}` },
	})
end

-- What was picked on the page for a chat since it last ran, as its composer sends it.
local function page_picks(id: string): { [string]: any }
	local out: { [string]: any } = table.clone(shared.picks:peek()[id] or {})
	if out.model then
		for _, m in store.catalog:peek().models do
			if m.value == out.model then
				out.harness = m.harness
				break
			end
		end
		out.harness = out.harness or string.match(out.model, "^([^/]+)/")
	end
	return out
end

-- The prompt a reply answers.
local function prompt_before(messages: any, message: string): any
	local at = messages:index_of("id", message)
	for i = (at or 0) - 1, 1, -1 do
		local m = messages:at(i)
		if m and m.role == "user" then
			return m
		end
	end
	return nil
end

function M.bind(b: Bind): any
	-- (`prompt`: the message it repeats, as it showed.)
	local function say(text: string, prompt: any?)
		local id = b.id()
		if not id then
			return
		end
		local s = b.session()
		local req: { [string]: any } = table.clone(if b.picks then b.picks() or {} else page_picks(id))
		req.session, req.text = id, text
		if s and s.running then
			store.send(req :: any):after(function() end, function() end)
			return
		end
		local mid = store.new_id()
		req.message_id = mid
		T.send(function()
			b.messages:push {
				id = mid,
				role = "user",
				text = if prompt then prompt.text else text,
				attachments = if prompt then prompt.attachments else nil,
				waiting = "sending",
			}
			store.send(req :: any):after(function() end, function() end)
		end, mid, b.name)
	end
	local function again(message: string)
		local prompt = prompt_before(b.messages, message)
		if prompt then
			say(prompt.sent or prompt.text, prompt)
		end
	end
	local ACCESS = { supervised = true, edits = true, auto = true, full = true }
	return {
		hints = function(): { any }
			local s = b.session()
			local ask = if s then s.ask else nil
			if ask and ask.approval then
				if b.allows and not b.allows() then
					return {}
				end
				local plan = ask.approval.plan ~= nil
				return {
					{ keys = Ask.enter_key(), label = locale.s(if plan then "ds.composer_ask.approve" else "ds.composer.allow") },
					{ keys = "escape", label = locale.s(if plan then "ds.composer_ask.keep_planning" else "ds.composer.deny") },
				}
			elseif ask then
				return {}
			end
			return if prefs.escape_stops:get() then { { keys = "escape", label = locale.s("ds.working.stop") } } else {}
		end,
		access = function(): string?
			local s = b.session()
			local mode = if s then s.access else nil
			return if mode and ACCESS[mode] then locale.s(`ds.composer.access.{mode}`) else nil
		end,
		can_review = function(): boolean
			local id, home = b.id(), b.home()
			if not id or not home or M.git_plugin() == nil then
				return false
			end
			if id == home then
				return true
			end
			-- (A side chat's opens in its parent's Source control, so only where both work in one checkout.)
			local s = b.session()
			for _, c in sessions.now:get().chats do
				if c.id == home then
					return s ~= nil and s.id == id and s.cwd == c.cwd and s.device == c.device
				end
			end
			return false
		end,
		on_review = function(_message: string)
			local id, home = b.id(), b.home()
			if home then
				M.review(home, nil, if id ~= home then id else nil)
			end
		end,
		on_again = again,
		on_continue = function()
			say(locale.s("chat.turn.continue_words"))
		end,
		on_fork = function(message: string, last: boolean)
			local id = b.id()
			if id then
				lanes.fork(id, if last then nil else message)
			end
		end,
		-- (An older engine takes no end for a copy, and would copy it all.)
		forks_anywhere = function(): boolean
			local s = b.session()
			return s ~= nil and Worktrees.supports(s.device)
		end,
		more = function(message: string): { any }
			local at = b.messages:index_of("id", message)
			local m = if at then b.messages:at(at) else nil
			local out: { any } = {}
			if m and m.copy then
				table.insert(out, {
					label = locale.s("ds.transcript.copy_message"),
					icon = "copy",
					on_select = function()
						ui.clipboard.write(m.copy)
					end,
				})
			end
			table.insert(out, {
				label = ui.t("chat.turn.new_side_chat"):get(),
				icon = "side-chat",
				on_select = function()
					lanes.new_side_chat(b.home())
				end,
			})
			table.insert(out, {
				label = ui.t("chat.turn.fork_whole"):get(),
				icon = "git-branch",
				on_select = function()
					lanes.fork(b.id())
				end,
			})
			return out
		end,
		on_account = function()
			if b.open_model then
				b.open_model()
			else
				shared.open_model_picker()
			end
		end,
	}
end

return M
