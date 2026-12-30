-- What a chat's composer shows of its session beyond its draft, and what's done with it, for one chat by its id: what the agent asks (a question, an approval), th

local store = require("@app/screens/chat/store")
local Carried = require("@app/screens/chat/carried")
local Quote = require("@ds/quote")
local ComposerAtoms = require("@ds/composer_atoms")
local T = require("@ds/transcript")
local Draft = require("@ds/draft_text")

local Ask = require("@ds/composer_ask")
local prefs = require("@app/screens/settings/prefs")
local ENTER_SETTLES = Ask.ENTER_SETTLES
Ask.sends_with = prefs.send_with
local PASSES = 10000

local Shared = require("@app/screens/chat/shared")
local M = {}

export type Edits = {
	id: () -> string?,
	text: State<string>,
	atoms: State<{ any }>?,
	quotes: State<{ [string]: string }>,
	editing: State<Shared.QueueEdit?>,
	recover: (string, Shared.MessageDraft) -> (),
	focus: () -> (),
	say: (tone: string, key: string) -> (),
	cargo: (() -> { any })?,
	set_cargo: (({ any }) -> ())?,
}

local chips = 0
function M.chips_of(attachments: { any }?, queued: boolean?): { any }
	local out = {}
	for _, a in attachments or {} do
		chips += 1
		table.insert(out, {
			id = `queued-file-{chips}`,
			kind = a.kind,
			name = a.name,
			src = a.src or (if queued == false and a.kind == "image" then a.path else nil),
			path = a.path,
			rel = a.rel,
			mention = if queued == false then #out + 1 else nil,
			on_host = queued ~= false or a.on_host,
		})
	end
	return out
end

function M.queue_edits(e: Edits): { [string]: any }
	local pending: string? = nil
	local function finish(action: string)
		local now = e.editing:peek()
		local id = if now then now.chat or e.id() else nil
		if not now or not id then
			return
		end
		local raw_words = e.text:peek()
		local atoms = if e.atoms then ComposerAtoms.live(e.atoms) else {}
		local cargo = if e.cargo then e.cargo() else {}
		local quotes = e.quotes:peek()
		local encoded = ComposerAtoms.encode(raw_words, atoms)
		local pack = Carried.pack(cargo, Quote.expand(encoded, Quote.kept(encoded, quotes)), raw_words)
		local words = Carried.text(pack.typed, pack)
		local files = if e.cargo then pack.attachments else nil
		ui.batch(function()
			e.editing:set(nil)
			e.quotes:set(now.aside_quotes or {})
			if e.atoms then
				ComposerAtoms.apply(e.text, e.atoms, now.aside, now.aside_atoms or {})
			else
				e.text:set(now.aside)
			end
			if e.set_cargo and now.aside_cargo then
				e.set_cargo(now.aside_cargo)
			end
		end)
		store.queue_finish(id, now.item, action, if action == "commit" then words else nil, if action == "commit" then files else nil):after(function() end, function(err: any)
			if action == "commit" then
				e.recover(id, { text = raw_words, atoms = atoms, cargo = cargo, quotes = quotes })
			end
			if e.id() ~= id then return end
			local why = err and err.message
			e.say("danger", if why == "conflict" then "chat.composer.edit_conflict" elseif why == "too_large" then "chat.composer.file_too_large" else "chat.composer.edit_not_saved")
		end)
	end
	return {
		finish = finish,
		on_queue_edit = function(item: string)
			local id = e.id()
			if not id or pending == id or e.editing:peek() then
				return
			end
			pending = id
			store.queue_edit(id, item):after(function(got: any)
				if pending == id then pending = nil end
				if e.id() ~= id or e.editing:peek() then
					store.queue_finish(id, item, "cancel"):after(function() end, function() end)
					return
				end
				ui.batch(function()
					e.editing:set {
						chat = id,
						item = item,
						aside = e.text:peek(),
						aside_quotes = e.quotes:peek(),
						aside_cargo = if e.cargo then e.cargo() else nil,
						aside_atoms = if e.atoms then ComposerAtoms.live(e.atoms) else nil,
					}
					e.quotes:set({})
					e.text:set(if got then got.text else "")
					if e.atoms then
						e.atoms:set({})
					end
					if e.set_cargo then
						e.set_cargo(M.chips_of(if got then got.attachments else nil))
					end
				end)
				e.focus()
			end, function(err: any)
				if pending == id then pending = nil end
				if e.id() ~= id then return end
				e.say("warning", if err and err.message == "locked" then "chat.composer.edit_locked" else "chat.composer.edit_unavailable")
			end)
		end,
		on_queue_save = function()
			finish("commit")
		end,
		on_queue_cancel = function()
			finish("cancel")
		end,
	}
end

export type Bind = {
	id: () -> string?,
	text: State<string>?,
	session: () -> any,
	chosen: State<{ [string]: boolean }>,
	asked: State<any>,
	say: ((tone: string, key: string) -> ())?,
	name: (string | () -> string?)?,
	-- Whether this chat's box has the keyboard.
	has_keys: State<boolean>?,
}

function M.bind(b: Bind): { [string]: any }
	-- What's asked, with whose request it is: what is drawn keeps both, and its
	-- buttons answer that one, whichever chat is open by the time they're pressed.
	local ask = ui.computed(function(): store.Ask?
		local s = b.session()
		if not s or not s.ask then
			return nil
		end
		local out: any = table.clone(s.ask)
		out.chat = s.id or b.id()
		return out
	end)
	local function of(a: any, what: any): any
		local out = table.clone(what)
		out.request, out.chat = a.request, a.chat
		return out
	end
	local question = ui.computed(function(): any
		local a = ask:get()
		return if a and a.kind == "question" then of(a, a.question) else nil
	end)
	local approval = ui.computed(function(): any
		local a = ask:get()
		if not a or a.kind ~= "approval" then
			return nil
		end
		local out, s = of(a, a.approval), b.session()
		out.cwd = out.cwd or (s and s.cwd)
		return out
	end)
	-- Only a draft can supply the typed answer while the queue borrows the box.
	local function editing(): boolean
		local s = b.session()
		if s and s.queue then
			for _, row in s.queue do
				if row.editing then return true end
			end
		end
		return false
	end
	-- What is picked is one page's: the next question starts with nothing picked.
	local function page_of(a: any): number?
		return if a and a.question then a.question.page or 1 else nil
	end
	local pending_back: { id: string, request: string, page: number, labels: { string } }? = nil
	local function restore_back(a: any)
		local back = pending_back
		if not back then return end
		if not a or a.chat ~= back.id or a.request ~= back.request then
			pending_back = nil
			return
		end
		if page_of(a) ~= back.page then return end
		local now: { [string]: boolean } = {}
		for _, option in a.question.options do
			if table.find(back.labels, option.value) then now[option.value] = true end
		end
		if not next(now) and #back.labels == 1 and editing() then return end
		pending_back = nil
		b.asked:set { id = back.id, request = back.request, page = back.page }
		b.chosen:set(now)
		-- A free-form answer also travels as a label. Restore it where it can be edited.
		local text = b.text
		if text and not next(now) and #back.labels == 1 then
			local old = text:peek()
			text:set(if old == "" then back.labels[1] else old .. "\n\n" .. back.labels[1])
		end
	end
	ui.effect(function()
		local a = ask:get()
		local now = { id = b.id(), request = if a then a.request else nil, page = page_of(a) }
		local was = b.asked:peek()
		if type(was) ~= "table" or was.id ~= now.id or was.request ~= now.request or was.page ~= now.page then
			b.asked:set(now)
			if type(was) == "table" and was.id == now.id then
				b.chosen:set({})
			end
		end
		restore_back(a)
	end)
	local function list(key: string): any
		return ui.computed(function(): { any }
			local s = b.session()
			return if s and s[key] then s[key] else {}
		end)
	end
	-- An ask that takes another's place, or comes under the pointer, isn't what a press already on its way was for.
	local request = ui.computed(function(): string?
		local a = ask:get()
		return if a then Ask.whose(a) else nil
	end)
	local quiet_from = 0
	ui.effect(function()
		quiet_from = if request:get() then ui.now() + ENTER_SETTLES else 0
	end)
	local function settled(): boolean
		return ui.now() >= quiet_from
	end
	local queue = list("queue")
	-- (`drawn`: the ask on screen; without one, the open chat's.)
	local function on_ask(f: (id: string, request: string) -> ()): (drawn: any?) -> ()
		return function(drawn: any?)
			local a: any = if type(drawn) == "table" and drawn.request then drawn else ask:peek()
			if a and a.chat then
				f(a.chat, a.request)
			end
		end
	end
	-- Words said instead of an approval: it is turned down, and they go to
	-- the agent in the same turn if it takes a word mid-turn, else after it.
	-- The queue update and the send result can arrive in either order. Only
	-- steer the row acknowledged for this reply, even if other rows arrive first.
	local passing: { id: string, item: string }? = nil
	local function steer_reply()
		local s = b.session()
		local reply = passing
		if not reply then return end
		if not s or s.id ~= reply.id or not s.running or not s.steers then
			passing = nil
			return
		end
		for _, q in s.queue or {} do
			if q.id == reply.item then
				passing = nil
				if not q.reconfigures then
					store.queue(reply.id, { op = "send", item = reply.item })
				end
				return
			end
		end
	end
	ui.effect(steer_reply)
	local function submit(text: string): boolean
		local a: any = ask:peek()
		if not a or not a.chat or not a.question then
			return false
		end
		local values: { string } = {}
		for _, o in a.question.options do
			if b.chosen:peek()[o.value] then
				table.insert(values, o.value)
			end
		end
		if #values == 0 and (editing() or not string.find(text, "%S")) then
			return false
		end
		store.answer(a.chat, a.request, { values = values, text = if #values == 0 then text else "" })
		return #values == 0
	end
	return {
		ask = ask,
		editing = editing,
		submit = submit,
		instead = function(deliver: ((string?) -> ()) -> ())
			local id = b.id()
			if not id then return end
			on_ask(store.deny)()
			deliver(function(item: string?)
				if not item or b.id() ~= id then return end
				local reply = { id = id, item = item }
				passing = reply
				steer_reply()
				ui.after(PASSES, function()
					if passing == reply then passing = nil end
				end)
			end)
		end,
		question = question,
		approval = approval,
		chosen = b.chosen,
		on_pick = function(value: string)
			local q = question:peek()
			local now = table.clone(b.chosen:peek())
			if q and q.multi then
				now[value] = not now[value] or nil
			else
				now = { [value] = true }
			end
			b.chosen:set(now)
		end,
		on_answer = function(answer: any, drawn: any?)
			on_ask(function(id: string, request: string)
				store.answer(id, request, answer)
			end)(drawn)
		end,
		on_close_question = on_ask(store.deny),
		on_back = on_ask(function(id: string, request: string)
			local to = (page_of(ask:peek()) or 1) - 1
			store.question_back(id, request):after(function(picked: any)
				if picked then
					pending_back = { id = id, request = request, page = to, labels = picked }
					restore_back(ask:peek())
				end
			end, function() end)
		end),
		on_approve = function(scope: string, drawn: any?)
			if settled() then
				on_ask(function(id: string, request: string)
					store.approve(id, request, scope)
				end)(drawn)
			end
		end,
		on_deny = function(drawn: any?)
			if settled() then
				on_ask(store.deny)(drawn)
			end
		end,
		settled = settled,
		queue = queue,
		on_queue_send = function(item: string)
			local id = b.id()
			if id then
				T.steer(function()
					store.queue(id, { op = "send", item = item }, function()
						if b.say then
							b.say("danger", "chat.composer.didnt_send")
						end
					end)
				end, item, if type(b.name) == "function" then b.name() else b.name)
			end
		end,
		on_queue_remove = function(item: string)
			local id = b.id()
			if id then
				store.queue(id, { op = "remove", item = item })
			end
		end,
		on_queue_reorder = function(from: number, to: number)
			local id = b.id()
			local items = queue:peek()
			if id and items[from] then
				store.queue(id, { op = "move", item = items[from].id, to = to })
			end
		end,
		todos = list("todos"),
		tasks = list("tasks"),
	}
end

-- The same ask as a card in the transcript, answered with the chat's own
-- draft too (`typed`).
function M.view(b: Bind, typed: State<string>): any
	b.text = typed
	local asks = M.bind(b)
	return {
		ask = function(): any
			return asks.ask:get()
		end,
		keys = function(): boolean
			return b.has_keys ~= nil and b.has_keys:get()
		end,
		allows = function(): boolean
			return b.has_keys ~= nil and b.has_keys:get() and not Draft.has_text(typed)
		end,
		settled = asks.settled,
		chosen = asks.chosen,
		typed = function(): boolean
			return not asks.editing() and Draft.has_text(typed)
		end,
		on_pick = asks.on_pick,
		on_submit = function()
			if asks.submit(typed:peek()) then
				typed:set("")
			end
		end,
		on_back = asks.on_back,
		on_close = asks.on_close_question,
		on_approve = asks.on_approve,
		on_deny = asks.on_deny,
		access = function(): string?
			local s = b.session()
			return if s then s.access else nil
		end,
		access_auto = function(): boolean
			local s = b.session()
			return s ~= nil and store.offers_auto(s.model)
		end,
		on_access = function(mode: string)
			local id = b.id()
			if id then
				store.configure(id, { access = mode })
			end
		end,
	}
end

return M
