--!strict
-- Asking the chat that wrote a pull request's code about it: the chats on
-- its branch (newest first; a new chat when none exists), a
-- question sent as you'd send it ("messages.send", always asked) once its
-- chat is free, and the chat's answer as its turn ends ("turn.finished",
-- its `reply` with "messages.read"), kept with the words sent in the
-- plugin's store.
--
--   ask.chats(url, checkout)   in a build: { { id, title } }, best first
--   ask.send(pr, chat, q)      `q`: { question, where?, snippet?, lang? },
--                              or questions waiting together (`items`, each
--                              one such, `question` a note to all), or a
--                              review thread to deal with (`kind = "fix"`,
--                              `comments`: { { login, body } })
--   ask.of(url)                in a build: what was asked of that PR, newest last
--   ask.status(e)              held | sent | answering | done | failed | lost
--   ask.ai_review(pr, o)       (fork) a model you choose reviews it in a chat
--                              of its own; its findings are posted on GitHub
--                              as one review (status: starting, sent,
--                              answering, posting, posted, post_failed)

local MAX_KEPT = 60
local MAX_REPLY = 16000

return function(zeron: any, pulls: any)
	local M = {}
	local kept = zeron.store("asks", {} :: { any })

	-- Resolve the PR repository before considering branch names. Different
	-- projects frequently have identically named branches.
	function M.checkout(pr: any, done: (any) -> ())
		local repo = pr.headRepo or (not pr.isCrossRepository and string.match(pr.url, "^https://github.com/([^/]+/[^/]+)/pull/"))
		if not repo or not pr.headRefName or pr.headRefName == "" then
			done(nil)
			return
		end
		local projects = zeron.projects()
		local ids = {}
		for id, project in projects do
			if project.here and project.path and project.path ~= "" then
				table.insert(ids, id)
			end
		end
		table.sort(ids)
		local function try(i: number)
			local id = ids[i]
			if not id then
				done(nil)
				return
			end
			local project = projects[id]
			local function skip()
				try(i + 1)
			end
			pulls.repositories(project.path):after(function(names: { string })
				if not names[1] or string.lower(names[1]) ~= string.lower(repo) then
					skip()
					return
				end
				local opts = { cwd = project.path, timeout = 10 }
				zeron.run("git", { "worktree", "list", "--porcelain", "-z" }, opts):after(function(r: any)
					if not r or r.status ~= 0 then
						skip()
						return
					end
					local path = nil
					for field in string.gmatch(r.stdout or "", "[^%z]+") do
						if string.sub(field, 1, 9) == "worktree " then
							path = string.sub(field, 10)
						elseif path and field == "branch refs/heads/" .. pr.headRefName then
							done({ project = id, device = project.device, cwd = path, branch = pr.headRefName })
							return
						end
					end
					-- No linked checkout. Never switch the user's current branch.
					done({ project = id, device = project.device, cwd = project.path, prepare = true, branch = pr.headRefName })
				end, skip)
			end, skip)
		end
		try(1)
	end

	local created: { [string]: any } = {}
	local function recent(url: string, checkout: any): any
		local c = created[url]
		if c and c.project == checkout.project and c.cwd == checkout.cwd and c.branch == checkout.branch then
			return c
		end
		return nil
	end
	local starting: { [string]: boolean } = {}
	function M.chats(url: string, checkout: any): { any }
		local out: { any } = {}
		if not checkout then return out end
		local last = recent(url, checkout)
		for id, s in zeron.sessions() do
			if s.project == checkout.project and s.cwd == checkout.cwd
				and ((checkout.prepare and last and id == last.id) or (not checkout.prepare and (not s.branch or s.branch == "" or s.branch == checkout.branch))) then
				table.insert(out, { id = id, title = s.title or id, updated = tonumber(s.updated) or 0 })
			end
		end
		table.sort(out, function(a, b): boolean
			return a.updated > b.updated
		end)
		return out
	end

	local function first_prompt(pr: any, checkout: any, prompt: string): string
		if not checkout.prepare then return prompt end
		return `Work on PR #{pr.number}, branch {pr.headRefName} at {pr.headRefOid}. Use an isolated worktree for this branch before editing. Do not switch or edit the current checkout. If you cannot verify the PR head, stop and explain.\n\n{prompt}`
	end

	-- (Written through a copy kept here: the store's set goes round the
	-- host, so a second change in the same tick would start from the old.)
	local mirror: { any }? = nil
	local function list_now(): { any }
		return mirror or kept:peek() or {}
	end
	local function put(list: { any })
		while #list > MAX_KEPT do
			table.remove(list, 1)
		end
		mirror = list
		kept:set(list)
	end
	local function update(id: string, change: (e: any) -> ())
		local list = table.clone(list_now())
		for i, e in list do
			if e.id == id then
				local c = table.clone(e)
				change(c)
				list[i] = c
			end
		end
		put(list)
	end

	-- The answer stays in the chat: GitHub is yours to write to.
	local HERE = "Answer here in the chat; don't post, reply to or resolve anything on GitHub."
	local FIX = "Make the change it asks for on this branch. If it doesn't make sense, or it's a question with a simple answer rather than a change, change nothing and just answer it here. Either way, reply only in this chat: don't post, reply to or resolve anything on GitHub."

	-- A question's parts: where in the pull request, the lines, the words.
	local function parts_of(q: any): { string }
		local parts: { string } = {}
		if q.where then
			table.insert(parts, `\`{q.where}\``)
		end
		if q.snippet and q.snippet ~= "" then
			local fence = if string.find(q.snippet, "```", 1, true) then "````" else "```"
			table.insert(parts, `{fence}{q.lang or ""}\n{q.snippet}\n{fence}`)
		end
		if q.question and string.match(q.question, "%S") then
			table.insert(parts, q.question)
		end
		return parts
	end

	local NOWHERE = "Reply only in this chat: don't post, reply to or resolve anything on GitHub."
	local function quoted(comments: { any }?): { string }
		local out: { string } = {}
		for _, c in comments or {} do
			local body = string.gsub(c.body or "", "\n", "\n> ")
			table.insert(out, `> **@{c.login}:** {body}`)
		end
		return out
	end
	local function fence(text: string, lang: string?): string
		local f = if string.find(text, "```", 1, true) then "````" else "```"
		return `{f}{lang or ""}\n{text}\n{f}`
	end

	local FINDINGS = 'Reply with your findings as one JSON array in a ```json block, the most important first, at most 12, then one line saying how it looks overall. Each finding: {"path": "dir/file.ts", "line": 12, "side": "new", "severity": "bug" | "risk" | "nit", "title": "a short line", "body": "what\'s wrong and what to do"}. `line` is a line the diff shows: its number in the new file ("side": "new"), or in the old one for a removed line ("side": "old"). None: [].'

	-- (The kinds asked of the chat for the whole pull request: an overview
	-- for its Summary, a review of its own, its failed checks fixed, every
	-- thread still open dealt with, a reviewer's suggestion applied.)
	local function whole(pr: any, q: any, about: string): string?
		if q.kind == "overview" then
			return table.concat({
				`Write a short overview of {about} for someone about to review it.`,
				"Use three bold labels, each with one to three short bullets: **Changes** (what it changes), **Risk** (what could break or needs care), **Look first** (the files or places to review first). Keep it under 120 words, and don't change any code.",
				HERE,
			}, "\n\n")
		elseif q.kind == "review" then
			local range = if pr.baseRefName and pr.headRefName then ` (\`{pr.headRefName}\` into \`{pr.baseRefName}\`; e.g. \`git diff origin/{pr.baseRefName}...HEAD\`)` else ""
			return table.concat({
				`Review {about}{range} as a careful reviewer would: bugs, edge cases it misses, things it breaks, missing tests. Read the change itself.`,
				FINDINGS,
				"Don't change any code. " .. NOWHERE,
			}, "\n\n")
		elseif q.kind == "checks" then
			local parts = { `Checks failed on {about}:` }
			for i, c in q.checks or {} do
				local each = { `**{i}. {c.name or "check"}**{if c.url then ` ({c.url})` else ""}` }
				if c.line and c.line ~= "" then
					table.insert(each, c.line)
				end
				if c.log and c.log ~= "" then
					table.insert(each, "The end of its log:\n\n" .. fence(c.log, "text"))
				end
				table.insert(parts, table.concat(each, "\n\n"))
			end
			table.insert(parts, "Find out why each failed and fix it on this branch. If one didn't fail because of this change (a flaky test, the runner, a missing secret), change nothing for it and say so. " .. NOWHERE)
			return table.concat(parts, "\n\n")
		elseif q.kind == "fix_all" then
			local items = q.items or {}
			local parts = { `The review threads still open on {about}: {#items}. Deal with each in turn, by its number.` }
			for i, it in items do
				local each = parts_of({ where = it.where, snippet = it.snippet, lang = it.lang })
				each[1] = `**{i}.** {each[1] or ""}`
				for _, line in quoted(it.comments) do
					table.insert(each, line)
				end
				table.insert(parts, table.concat(each, "\n\n"))
			end
			table.insert(parts, "Make the changes they ask for on this branch. One that doesn't make sense, or is a question with a simple answer rather than a change: change nothing for it and just answer it here. " .. NOWHERE)
			return table.concat(parts, "\n\n")
		elseif q.kind == "apply" then
			local parts = { `A suggested change from the review of {about}, to apply at \`{q.where or "?"}\`.` }
			if q.snippet and q.snippet ~= "" then
				table.insert(parts, "The lines now:\n\n" .. fence(q.snippet, q.lang))
			end
			table.insert(parts, "Replace them with:\n\n" .. fence(q.suggestion or "", q.lang))
			for _, line in quoted(q.comments) do
				table.insert(parts, line)
			end
			table.insert(parts, "Apply it on this branch as suggested, changing nothing else. If it doesn't apply cleanly or looks wrong, change nothing and say why. " .. NOWHERE)
			return table.concat(parts, "\n\n")
		end
		return nil
	end

	-- The message: which pull request, then the question; the questions,
	-- numbered, and a note to all; or the thread to deal with and how.
	local function message(pr: any, q: any): string
		local about = `pull request #{pr.number} "{pr.title or ""}" ({pr.url})`
		local asked_whole = whole(pr, q, about)
		if asked_whole then
			return asked_whole
		end
		if q.kind == "fix" then
			local parts = { `A review comment on {about}, to deal with:` }
			for _, p in parts_of({ where = q.where, snippet = q.snippet, lang = q.lang }) do
				table.insert(parts, p)
			end
			for _, c in q.comments or {} do
				local body = string.gsub(c.body or "", "\n", "\n> ")
				table.insert(parts, `> **@{c.login}:** {body}`)
			end
			table.insert(parts, FIX)
			return table.concat(parts, "\n\n")
		end
		local items = q.items or {}
		if #items == 0 then
			local parts = { `About {about}, from its review:` }
			for _, p in parts_of(q) do
				table.insert(parts, p)
			end
			return table.concat(parts, "\n\n")
		end
		local parts = { `About {about}, from its review: {#items} questions on its code. Answer each in turn, by its number.` }
		for i, it in items do
			local each = parts_of(it)
			each[1] = `**{i}.** {each[1] or ""}`
			table.insert(parts, table.concat(each, "\n\n"))
		end
		local note = parts_of({ snippet = q.snippet, lang = q.lang, question = q.question })
		if #note > 0 then
			table.insert(parts, "Also:\n\n" .. table.concat(note, "\n\n"))
		end
		table.insert(parts, HERE)
		return table.concat(parts, "\n\n")
	end
	M.message = message

	-- What an exchange is doing: waiting here for its chat to be free
	-- ("held"), sent and its turn not begun ("sent"), being answered
	-- ("answering"), answered ("done"), refused ("failed"), or no answer
	-- ever came back ("lost": it finished while Zeron was closed, or never
	-- ran).
	function M.status(e: any): string
		if e.failed then
			return "failed"
		elseif e.posted then
			return "posted"
		elseif e.post_failed then
			return "post_failed"
		elseif e.state == "starting" or e.state == "posting" then
			return e.state
		elseif e.reply ~= nil then
			return "done"
		elseif e.state == "held" or e.state == "sent" or e.state == "answering" then
			return e.state
		end
		return "lost"
	end
	local function open(e: any): boolean
		local s = M.status(e)
		return s == "held" or s == "sent" or s == "answering"
	end

	-- A chat's turn says only which plugin set it off, not which message;
	-- and a message queued behind a running turn lends its plugin to
	-- whatever turn runs next. So a question waits here until its chat is
	-- free, and a chat has one of ours at a time: the turn that follows is
	-- that one's.
	-- (Busy is any live turn: "waiting" is one waiting on other chats or
	-- background work, and a message sent then is queued behind it.)
	local BUSY = { working = true, input = true, waiting = true, connecting = true }
	local sent_done: { [string]: (why: string?) -> () } = {}
	local polling: { [string]: boolean } = {}
	local last_busy: { [string]: number } = {}
	local function pump(chat: string)
		local s = zeron.sessions()[chat]
		if s == nil then
			return
		end
		local free = not BUSY[s.status]
		if not free then
			last_busy[chat] = os.time()
		end
		local next_one: any, in_flight = nil, false
		for _, e in list_now() do
			if e.chat == chat and open(e) then
				if e.state == "held" then
					next_one = next_one or e
				elseif free and os.time() - math.max(tonumber(e.sent_at) or 0, last_busy[chat] or 0) > 60 then
					-- (Its chat idle a whole minute since: the turn came and
					-- went unheard, or never began.)
					update(e.id, function(c)
						c.state = nil
					end)
				else
					in_flight = true
				end
			end
		end
		if next_one and free and not in_flight then
			local id = next_one.id
			update(id, function(c)
				c.state = "sent"
				c.sent_at = os.time()
			end)
			local function tell(why: string?)
				local done = sent_done[id]
				sent_done[id] = nil
				if done then
					done(why)
				end
			end
			zeron.send_message({ chat = chat, text = next_one.prompt }):after(function(r: any)
				update(id, function(c)
					c.delivery = if type(r) == "table" then r.delivery else nil
				end)
				tell(nil)
			end, function(err: any)
				local why = tostring(if type(err) == "table" and err.message then err.message else err)
				update(id, function(c)
					c.failed = why
					c.state = nil
				end)
				tell(why)
				pump(chat)
			end)
		end
		-- (Looked at again while any is on its way: a chat's status can
		-- trail its turn's end.)
		if (next_one or in_flight) and not polling[chat] then
			polling[chat] = true
			ui.after(5000, function()
				polling[chat] = nil
				pump(chat)
			end)
		end
	end

	-- Asks: kept with the exact words sent (`prompt`), then sent when its
	-- chat is free. False when the same is already on its way.
	function M.send(pr: any, chat: string?, q: any, done: ((why: string?) -> ())?, checkout: any?): boolean
		local prompt = message(pr, q)
		if not chat then
			if starting[pr.url] or not checkout then return false end
			-- Creation can finish before the session list catches up.
			local last = recent(pr.url, checkout)
			if last and not zeron.sessions()[last.id] and os.time() - last.at < 60 then return false end
			local best = M.chats(pr.url, checkout)[1]
			if best then chat = best.id end
		end
		for _, e in list_now() do
			if e.chat == chat and e.prompt == prompt and open(e) then
				return false
			end
		end
		local entry: any = { id = `{os.time()}-{math.random(1, 1000000)}`, pr = pr.url, chat = chat, question = q.question or "", where = q.where, snippet = q.snippet, lang = q.lang, items = q.items, kind = q.kind, comments = q.comments, checks = q.checks, at = os.time(), prompt = prompt, state = "held" }
		if not chat then
			starting[pr.url] = true
			local function failed(err: any)
				starting[pr.url] = nil
				if done then done(zeron.reason(err)) end
			end
			zeron.new_chat({ project = checkout.project, device = checkout.device, cwd = checkout.cwd,
				prompt = first_prompt(pr, checkout, prompt) }):after(function(r: any)
				if type(r) ~= "table" or type(r.chat) ~= "string" then
					failed(zeron.s("ask.no_chat"))
					return
				end
				starting[pr.url] = nil
				created[pr.url] = { id = r.chat, at = os.time(), project = checkout.project, cwd = checkout.cwd, branch = checkout.branch }
				entry.chat = r.chat
				entry.state = "sent"
				entry.sent_at = os.time()
				local list = table.clone(list_now())
				table.insert(list, entry)
				put(list)
				if done then done(nil) end
			end, failed)
			return true
		end
		local list = table.clone(list_now())
		table.insert(list, entry)
		put(list)
		if done then
			sent_done[entry.id] = done
		end
		pump(chat)
		return true
	end

	-- Not sent yet: taken back.
	function M.cancel(id: string)
		local list: { any } = {}
		for _, e in list_now() do
			if not (e.id == id and e.state == "held") then
				table.insert(list, e)
			end
		end
		put(list)
	end

	-- No answer came back, or it failed: the same words again.
	function M.again(id: string)
		for _, e in list_now() do
			if e.id == id and e.prompt and not open(e) then
				update(id, function(c)
					c.state = "held"
					c.sent_at = nil
					c.failed = nil
					c.reply = nil
					c.outcome = nil
					c.at = os.time()
				end)
				pump(e.chat)
				return
			end
		end
	end

	-- (An AI review's chat isn't the one asked: it shows in its own section.)
	function M.of(url: string): { any }
		local out = {}
		for _, e in kept:get() or {} do
			if e.pr == url and e.kind ~= "ai_review" then
				table.insert(out, e)
			end
		end
		return out
	end

	-- (In a build.) The newest of one kind asked of that pull request.
	function M.latest(url: string, kind: string): any?
		local found = nil
		for _, e in kept:get() or {} do
			if e.pr == url and e.kind == kind then
				found = e
			end
		end
		return found
	end

	-- An agent review's findings, from its answer's JSON: each with where
	-- it stands in the diff (`key`, as a line is keyed there).
	function M.findings(reply: string?): { any }?
		if type(reply) ~= "string" then
			return nil
		end
		local block = string.match(reply, "```json%s*\n(.-)\n%s*```") or string.match(reply, "(%[.*%])")
		if not block then
			return nil
		end
		local ok, list = pcall(ui.json.decode, block)
		if not ok or type(list) ~= "table" then
			return nil
		end
		local out: { any } = {}
		for i, f in list do
			local line = tonumber(type(f) == "table" and f.line)
			if line and type(f.path) == "string" and f.path ~= "" then
				local old = type(f.side) == "string" and string.lower(f.side) == "old"
				table.insert(out, {
					id = `{i}:{f.path}:{line}`,
					path = f.path,
					line = line,
					key = `{if old then "o" else "n"}{line}`,
					severity = if f.severity == "bug" or f.severity == "nit" then f.severity else "risk",
					title = if type(f.title) == "string" then f.title else "",
					body = if type(f.body) == "string" then f.body else "",
				})
			end
		end
		return out
	end

	-- (Fork.) An AI review: a model you choose reads the change in a chat of
	-- its own (the checkout of the chat it's started from), and what it finds
	-- is posted on the pull request as one review, each finding on its line.
	local function ai_prompt(pr: any): string
		local owner, name = string.match(pr.url or "", "github%.com/([^/]+)/([^/]+)/pull/")
		local head = pr.headRefOid or `origin/{pr.headRefName}`
		local base = pr.baseRefOid or `origin/{pr.baseRefName}`
		return table.concat({
			`Review pull request #{pr.number} "{pr.title or ""}" ({pr.url}): \`{pr.headRefName}\` into \`{pr.baseRefName}\`, at commit {head}.`,
			`Read the change itself: \`git fetch origin {pr.baseRefName} pull/{pr.number}/head\`, then \`git diff {base}...{head}\`; \`git show {head}:<path>\` gives a whole file as it is in the change. If this checkout isn't {owner or "?"}/{name or "?"}, find its clone here (a submodule, say) and run them there. Don't check out, change or commit anything.`,
			"Review it as a careful reviewer would: bugs, edge cases it misses, things it breaks, missing tests.",
			FINDINGS,
			"Each finding is posted on the pull request as a review comment on its line, so write it for the author. Don't post anything on GitHub yourself.",
		}, "\n\n")
	end

	-- Where a diff lets a comment stand: each file's lines by side ("R12",
	-- line 12 of the new file; "L12", of the old one).
	local function commentable(diff: string): { [string]: { [string]: boolean } }
		local out: { [string]: { [string]: boolean } } = {}
		local lines: { [string]: boolean }? = nil
		local old, new = 0, 0
		for line in string.gmatch(diff .. "\n", "([^\n]*)\n") do
			local named = string.match(line, "^diff %-%-git a/.- b/(.+)$")
			if named then
				local each: { [string]: boolean } = {}
				out[named] = each
				lines = each
				-- (Its header, ---, +++ and modes, isn't lines: they start at its first @@.)
				old, new = -1, -1
			elseif lines then
				local o, n = string.match(line, "^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
				local c = string.sub(line, 1, 1)
				if o then
					old, new = tonumber(o) :: number, tonumber(n) :: number
				elseif old < 0 then
					continue
				elseif c == "+" then
					lines[`R{new}`] = true
					new += 1
				elseif c == "-" then
					lines[`L{old}`] = true
					old += 1
				elseif c == " " then
					lines[`R{new}`] = true
					lines[`L{old}`] = true
					old += 1
					new += 1
				end
			end
		end
		return out
	end
	M.commentable = commentable

	local SEVERITY = { bug = "Bug", risk = "Risk", nit = "Nit" }
	-- (Started or posting in this run: not one Zeron closed on.)
	local here: { [string]: boolean } = {}
	local function post(id: string)
		local e: any = nil
		for _, a in list_now() do
			if a.id == id then
				e = a
			end
		end
		if not e or e.posted or e.state == "posting" then
			return
		end
		local function failed(why: string)
			update(id, function(c)
				c.state = nil
				c.post_failed = why
			end)
		end
		local found = M.findings(e.reply)
		if not found then
			failed(zeron.s(if e.reply == nil or e.reply == "" then "ai.no_answer" else "ai.no_findings"))
			return
		end
		here[id] = true
		update(id, function(c)
			c.state = "posting"
			c.post_failed = nil
		end)
		local by = `<sub>AI review · {e.model or "a model"}</sub>`
		local overall = string.match(e.reply, "```json.-\n%s*```%s*(.-)%s*$") or ""
		local function send(threads: { any }, off: { string }, fallback: boolean)
			local head = { `**AI review** by {e.model or "a model"}` }
			if overall ~= "" then
				table.insert(head, overall)
			end
			if #found == 0 then
				table.insert(head, "No findings.")
			end
			if #off > 0 then
				table.insert(head, (if fallback then "Findings:" else "Not on a line of the diff:") .. "\n\n" .. table.concat(off, "\n"))
			end
			pulls.submit_review(e.pr_id, e.head, "COMMENT", table.concat(head, "\n\n"), threads):after(function()
				update(id, function(c)
					c.state = nil
					c.posted = { n = #threads, off = #off, at = os.time() }
				end)
			end, function(why: any)
				-- (A line GitHub wouldn't take: every finding in the review's
				-- own words instead, once.)
				if #threads > 0 and not fallback then
					local all: { string } = {}
					for _, f in found do
						table.insert(all, `- **{SEVERITY[f.severity]}: {f.title}** (\`{f.path}:{f.line}\`) {f.body}`)
					end
					send({}, all, true)
					return
				end
				failed(zeron.reason(why))
			end)
		end
		pulls.diff(e.pr, { head = e.head, base = e.base }):after(function(text: any)
			local can = commentable(if type(text) == "string" then text else "")
			local threads: { any } = {}
			local off: { string } = {}
			for _, f in found do
				local side = if string.sub(f.key, 1, 1) == "o" then "LEFT" else "RIGHT"
				local file = can[f.path]
				if file and file[`{string.sub(side, 1, 1)}{f.line}`] then
					table.insert(threads, { path = f.path, line = f.line, side = side, body = `**{SEVERITY[f.severity]}: {f.title}**\n\n{f.body}\n\n{by}` })
				else
					table.insert(off, `- **{SEVERITY[f.severity]}: {f.title}** (\`{f.path}:{f.line}\`) {f.body}`)
				end
			end
			send(threads, off, false)
		end, function(why: any)
			failed(zeron.reason(why))
		end)
	end

	-- Starts one: `o` { harness, model (its id), effort?, label, from (the
	-- chat whose checkout it reads) }. False when one is already going.
	function M.ai_review(pr: any, o: any): boolean
		for _, e in list_now() do
			local s = M.status(e)
			if e.pr == pr.url and e.kind == "ai_review" and (s == "starting" or s == "posting" or open(e)) then
				return false
			end
		end
		local s = o.checkout or zeron.sessions()[o.from] or {}
		local prompt = first_prompt(pr, s, ai_prompt(pr))
		local id = `{os.time()}-{math.random(1, 1000000)}`
		here[id] = true
		local list = table.clone(list_now())
		table.insert(list, { id = id, pr = pr.url, kind = "ai_review", question = "", at = os.time(), prompt = prompt, state = "starting", model = o.label, pr_id = pr.id, head = pr.headRefOid, base = pr.baseRefOid })
		put(list)
		zeron.new_chat({ prompt = prompt, harness = o.harness, model = o.model, effort = o.effort, project = s.project, cwd = s.cwd, device = s.device }):after(function(r: any)
			update(id, function(c)
				c.chat = if type(r) == "table" then r.chat else nil
				c.state = "sent"
				c.sent_at = os.time()
			end)
		end, function(err: any)
			update(id, function(c)
				c.state = nil
				c.failed = zeron.reason(err)
			end)
		end)
		return true
	end

	function M.post_again(id: string)
		update(id, function(c)
			c.post_failed = nil
		end)
		post(id)
	end

	-- Our turn began; our turn ended: its answer is our one on its way in
	-- that chat. Any turn ending frees its chat for the next one waiting.
	-- (turn.errored isn't heard: an errored turn is told as finished too.)
	local function ours(e: any): boolean
		return type(e) == "table" and type(e.chat) == "string" and type(e.by) == "table" and e.by.plugin == "pr-review"
	end
	zeron.on("turn.started", function(e)
		if not ours(e) then
			return
		end
		for _, a in list_now() do
			if a.chat == e.chat and a.state == "sent" and open(a) then
				update(a.id, function(c)
					c.state = "answering"
				end)
				return
			end
		end
	end)
	zeron.on("turn.finished", function(e)
		if type(e) ~= "table" or type(e.chat) ~= "string" then
			return
		end
		if ours(e) then
			-- (Ours on its way; else the last one sent there, if it was given
			-- up on before its answer came.)
			local found: any, found_at = nil, -1
			for _, a in list_now() do
				local at = tonumber(a.sent_at)
				if a.chat == e.chat and at then
					if a.state == "sent" or a.state == "answering" then
						found = a
						break
					elseif at >= found_at then
						found, found_at = a, at
					end
				end
			end
			if found and (open(found) or M.status(found) == "lost") then
				update(found.id, function(c)
					c.reply = if type(e.reply) == "string" then string.sub(e.reply, -MAX_REPLY) else ""
					c.outcome = e.outcome
					c.state = nil
				end)
				if found.kind == "ai_review" then
					post(found.id)
				end
			end
		end
		pump(e.chat)
	end)
	-- (Once the chats are known: what waited, sent; what was on its way
	-- while Zeron was closed, settled.)
	ui.after(4000, function()
		local chats: { [string]: boolean } = {}
		for _, e in list_now() do
			if open(e) and e.chat then
				chats[e.chat] = true
			elseif (e.state == "starting" or e.state == "posting") and not here[e.id] then
				-- (Zeron closed partway: said so, to try again.)
				update(e.id, function(c)
					c.state = nil
					if e.state == "starting" then
						c.failed = zeron.s("ai.stopped")
					else
						c.post_failed = zeron.s("ai.stopped")
					end
				end)
			end
		end
		for chat in chats do
			pump(chat)
		end
	end)

	function M.clear(url: string)
		local now = {}
		for _, e in list_now() do
			if e.pr ~= url then
				table.insert(now, e)
			end
		end
		put(now)
	end

	return M
end
