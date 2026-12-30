-- A chat as the host keeps it (src/chat.rs): the session open in this window, its transcript and what streams into it, the models to choose from, and what can be

local Transcript = require("@ds/transcript")
local ds = require("@ds")
local shared = require("@app/screens/chat/shared")
local prefs = require("@app/screens/settings/prefs")
local route = require("@app/screens/shell/route")

local M = {}

export type Message = Transcript.Message
export type Draft = Transcript.Draft
export type Ask = {
	request: string,
	kind: "approval" | "question",
	approval: any?,
	question: any?,
}
export type Session = {
	history_pending: boolean?,
	id: string,
	state: string,
	title: string?,
	project: string?,
	device: string?,
	cwd: string?,
	harness: string?,
	agent: string?,
	model: string?,
	model_label: string?,
	effort: string?,
	fast: boolean?,
	options: { [string]: string }?,
	access: string?,
	plan: boolean?,
	running: boolean?,
	context: number?,
	context_tokens: number?,
	context_window: number?,
	ask: Ask?,
	queue: { any }?,
	todos: { any }?,
	tasks: { any }?,
	notice: any?,
}
export type Catalog = { state: string, harnesses: { ds.Harness }, models: { ds.Model } }
export type Request = {
	session: string?,
	text: string,
	attachments: { { kind: string, path: string, name: string } }?,
	appshots: { any }?,
	project: string?,
	device: string?,
	checkout: string?,
	branch: string?,
	harness: string?,
	model: string?,
	effort: string?,
	fast: boolean?,
	options: { [string]: string }?,
	access: string?,
	plan: boolean?,
	fresh: boolean?,
	cwd: string?,
	worktree: boolean?,
	worktree_name: string?,
	worktree_branch: string?,
	message_id: string?,
}

M.session = ui.shared("chat.session", nil :: Session?)
M.messages = ui.shared("chat.messages", {} :: { Message })
M.draft = ui.shared("chat.draft", { id = "", text = "" } :: Draft)
M.catalog = ui.shared("chat.catalog", { state = "looking", harnesses = {}, models = {} } :: Catalog)

function M.offers_auto(model: string?): boolean
	if not model then
		return true
	end
	local harness = string.match(model, "^([^/]+)/")
	for _, h in (M.catalog:get() :: any).harnesses do
		if h.id == harness then
			return h.auto == true
		end
	end
	return true
end
local function quietly(p: any)
	p:after(function() end, function() end)
end

local watching = ui.shared("chat.watching", "")
function M.open(id: string?)
	local key = id or ""
	if watching:peek() == key then
		return
	end
	watching:set(key)
	ui.invoke("chat.open", id)
end
route.opening = function(id: string)
	M.open(id)
end

function M.creating(req: Request)
	ui.invoke("chat.creating", req)
end
function M.created(id: string)
	ui.invoke("chat.created", id)
end
function M.create_failed(id: string)
	ui.invoke("chat.create_failed", id)
end

function M.new_id(): string
	local hex = "0123456789abcdef"
	local out = {}
	for i = 1, 32 do
		local n = math.random(1, 16)
		if i == 13 then
			n = 5
		elseif i == 17 then
			n = 9 + (n % 4)
		end
		table.insert(out, string.sub(hex, n, n))
	end
	local s = table.concat(out)
	return `{string.sub(s, 1, 8)}-{string.sub(s, 9, 12)}-{string.sub(s, 13, 16)}-{string.sub(s, 17, 20)}-{string.sub(s, 21, 32)}`
end

-- (Who sent last, `<chat>#<n>`: its tab is kept, screens/shell/split.)
local sent, sends = ui.shared("chat.sent", ""), 0
-- Chats whose worktree is still being made, by the folder they stand in until then (the project's own): what would run in the chat's
-- folder waits. The engine makes it after the send is answered, and says so by the chat's cwd alone.
-- ponytail: one that couldn't be made is given up on after a while; the engine's refusal isn't told apart from a slow one.
local MAKING_MS = 120000
M.making = ui.state("chat.making_worktree", {} :: { [string]: string })
-- Whether chat `c` stands in its project's folder only until then.
function M.awaits_worktree(c: any, project: any): boolean
	local from = if c then M.making:get()[c.id] else nil
	if not from then
		return false
	end
	local cwd = c.cwd or ""
	return cwd == "" or cwd == from or (project ~= nil and cwd == project.path)
end
function M.send(req: Request): any
	sends += 1
	sent:set(`{req.session or ""}#{sends}`)
	local out = ui.call("chat.send", req)
	local id = req.session
	if id and req.worktree then
		local function done()
			M.making:set_key(id, nil)
		end
		M.making:set_key(id, req.cwd or "")
		ui.after(MAKING_MS, done)
		out:after(function() end, done)
	end
	return out
end

function M.warm(id: string, req: Request, typed: boolean): any
	local p = ui.call("chat.warm", { id = id, req = req, typed = typed })
	quietly(p)
	return p
end
function M.unwarm(id: string)
	quietly(ui.call("chat.unwarm", { id = id }))
end
function M.warm_cleared(id: string)
	quietly(ui.call("chat.warm_cleared", { id = id }))
end
function M.warm_taken(id: string)
	ui.invoke("chat.warm_taken", id)
end

export type Ref = { name: string, current: boolean, worktree: string? }

function M.refs(path: string, device: string?): any
	return ui.call("chat.refs", { path = path, device = device })
end

function M.paste_image(): any
	return ui.call("chat.paste_image", nil)
end

function M.remove_held(id: string, item: string, message: string?): any
	return ui.call("chat.remove_held", { id = id, item = item, message = message })
end

function M.retry(id: string, message: string)
	quietly(ui.call("chat.retry", { id = id, message = message }))
end

function M.interrupt(id: string)
	quietly(ui.call("chat.interrupt", id))
end

function M.approve(id: string, request: string, scope: string)
	quietly(ui.call("chat.respond", { id = id, request = request, decision = scope }))
end

function M.deny(id: string, request: string)
	quietly(ui.call("chat.respond", { id = id, request = request, decision = "deny" }))
end

function M.question_back(id: string, request: string): any
	return ui.call("chat.question_back", { id = id, request = request })
end

function M.answer(id: string, request: string, answer: { values: { string }, text: string }, failed: () -> ())
	ui.call("chat.respond", {
		id = id,
		request = request,
		decision = "answer",
		values = answer.values,
		text = answer.text,
	}):after(function() end, failed)
end

-- What was picked on the page for a chat since it last ran, as its composer sends it.
function M.page_picks(id: string): { [string]: any }
	local out: { [string]: any } = table.clone(shared.picks:peek()[id] or {})
	if out.model then
		for _, m in M.catalog:peek().models do
			if m.value == out.model then
				out.harness = m.harness
				break
			end
		end
		out.harness = out.harness or string.match(out.model, "^([^/]+)/")
	end
	return out
end

function M.configure(id: string, patch: { [string]: any })
	local args = table.clone(patch)
	args.id = id
	quietly(ui.call("chat.configure", args))
end

function M.queue_edit(id: string, item: string): any
	return ui.call("chat.queue_edit", { id = id, item = item })
end

function M.queue_finish(id: string, item: string, action: string, text: string?, attachments: { any }?): any
	return ui.call("chat.queue_finish", { id = id, item = item, action = action, text = text, attachments = attachments })
end

function M.queue(id: string, op: { [string]: any }, failed: (() -> ())?)
	local args = table.clone(op)
	args.id = id
	local call = ui.call("chat.queue", args)
	if failed then
		call:after(function() end, failed)
	else
		quietly(call)
	end
end

function M.insert(text: string, inline: boolean?)
	local now = shared.text:peek()
	local sep = if now == "" or inline or string.sub(now, -1) == "\n" then "" else "\n"
	shared.text:set(now .. sep .. text)
	shared.focus:add(1)
end

function M.load_catalog()
	ui.invoke("chat.catalog")
end

function M.respond_child(chat: string, request: string, decision: string, option: string?): any
	return ui.call("chat.respond_child", { chat = chat, request = request, decision = decision, option = option })
end

function M.stop_task(session: string, task: string): any
	return ui.call("chat.stop_task", { session = session, task = task })
end

function M.catalog_on(device: string?)
	ui.invoke("chat.catalog_on", { device = device })
end

-- (`writing`: the chat's draft has words or files, which Esc must not cost a turn.)
function M.escape_chat(id: string, s: any, writing: boolean?): boolean
	if shared.let_go() then
		return true
	end
	-- (While it asks, Esc is an answer or nothing: never the end of the run.)
	if not prefs.escape_stops:peek() or not s or not s.running or s.ask or writing then
		return false
	end
	M.interrupt(id)
	return true
end

function M.escape(): boolean
	if shared.let_go() then
		return true
	end
	if not prefs.escape_stops:peek() or shared.text:peek() ~= "" or #shared.cargo:peek() > 0 then
		return false
	end
	local now = route.current:peek()
	local s = M.session:peek()
	-- (A message waiting for its worktree's setup is called back the same way.)
	local last = if M.messages:len() > 0 then M.messages:at(M.messages:len()) else nil
	local waits = s ~= nil and last ~= nil and last.role == "user" and last.waiting == "sending" and require("@app/screens/worktrees/setup").preparing(s.id)
	if now.name ~= "session" or not s or s.id ~= now.session or not (s.running or waits) or s.ask then
		return false
	end
	M.interrupt(s.id)
	return true
end

return M
