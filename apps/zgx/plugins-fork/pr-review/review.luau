--!strict
-- A pull request reviewed: full screen (the plugin's page) or beside a chat
-- (its panel tab), the viewer (viewer.luau) with what PR Review adds to it:
--   - Ask: code you highlight in it, or a range of lines, asked of the chat
--     that wrote it (the chat on the pull request's branch; ask.luau). Full
--     screen, the questions and answers stand beside the review; beside a
--     chat, a bar under it asks, the answer coming in that chat.
--   - Its header: full screen from the panel, the Ask pane and back to the
--     list on the page.
-- And the page's home: signing in, a pull request by its link or a search,
-- your chats' pull requests, your own open ones in your projects'
-- repositories (their submodules' too), the ones you opened last, and which
-- repositories it shows.

local Button = require("@ds/button")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local TextArea = require("@ds/text_area")
local TextField = require("@ds/text_field")
local Text = require("@ds/text")
local Select = require("@ds/select")
local Switch = require("@ds/switch")
local SearchField = require("@ds/search_field")
local control = require("@ds/control")
local Markdown = require("@ds/markdown")
local PanelHome = require("@ds/panel_home")
local EmptyState = require("@ds/empty_state")
local banner = require("@ds/banner")
local progress = require("@ds/progress")
local git = require("@ds/git")
local Badge = require("@ds/badge")
local Settings = require("@ds/settings")
local ModelPicker = require("@ds/model_picker")

local MAX_RECENT = 12
-- A highlight longer than this is cut (a message, not a file).
local MAX_PICK = 8000
local PANE_W = 380

return function(zeron: any, auth: any, pulls: any, ask: any, Viewer: any)
	local M = {}
	-- What the page shows: a pull request (its link, the chat it came from),
	-- or nothing (its home).
	local current = zeron.store("current", {} :: any)
	local recent = zeron.store("recent", {} :: { any })
	local pane_open = zeron.store("pane", true)
	-- Questions written under lines, waiting to go to the chat together
	-- (by pull request).
	local queued = zeron.store("queue", {} :: { [string]: { any } })
	local function queue_of(url: string): { any }
		return (queued:get() or {})[url] or {}
	end
	local function set_queue(url: string, list: { any })
		local next = table.clone(queued:peek() or {})
		next[url] = if #list > 0 then list else nil
		queued:set(next)
	end

	-- An agent review's findings you put away (`<ask id>|<finding id>`).
	local dismissed = zeron.store("dismissed", {} :: { [string]: boolean })
	-- (Fork.) The model an AI review last ran with: `{ model, effort }`.
	local ai_choice = zeron.store("ai_model", {} :: any)

	-- How long ago a time in seconds since the epoch was, in words.
	local function ago_at(at: number?): string
		local s = math.max(0, os.time() - (at or os.time()))
		if s < 60 then
			return zeron.s("time.just_now")
		elseif s < 3600 then
			return zeron.s("time.minutes", { n = s // 60 })
		elseif s < 86400 then
			return zeron.s("time.hours", { n = s // 3600 })
		end
		return zeron.s("time.days", { n = s // 86400 })
	end

	local function remember(d: any)
		local list = { { url = d.url, number = d.number, title = d.title, state = if d.isDraft then "draft" else string.lower(d.state or "open") } }
		for _, r in recent:peek() or {} do
			if r.url ~= d.url and #list < MAX_RECENT then
				table.insert(list, r)
			end
		end
		recent:set(list)
	end

	-- A pull request full screen, from wherever.
	function M.open(url: string, chat: string?)
		current:set({ url = url, chat = chat })
		zeron.open({ page = "pr-review/review" })
	end

	-- A pull request beside a chat, in its panel.
	function M.open_tab(panel: any, pr: any, chat: string?)
		panel.open_tab {
			kind = "pr-review",
			title = if pr.title and pr.title ~= "" then pr.title else `#{pr.number}`,
			icon = "pull-request",
			data = { key = pr.url, url = pr.url, number = pr.number, session = chat },
		}
	end

	-- A chat's branch: its record's, else its checkout's as git says now (a
	-- chat that hasn't run has none recorded). Read in a build, it rebuilds
	-- once git answers.
	local function head(cwd: string, done: (branch: string?) -> ())
		zeron.run("git", { "rev-parse", "--abbrev-ref", "HEAD" }, { cwd = cwd, timeout = 10 }):after(function(r: any)
			local b = if type(r) == "table" and r.status == 0 then string.match(r.stdout or "", "^%s*(.-)%s*$") else nil
			done(if b and b ~= "" and b ~= "HEAD" then b else nil)
		end, function()
			done(nil)
		end)
	end
	local live = ui.state("pr-review.live_branch", {} :: { [string]: string })
	local asked: { [string]: boolean } = {}
	function M.branch_of(s: any): string?
		if type(s.branch) == "string" and s.branch ~= "" then
			return s.branch
		end
		local cwd = s.cwd
		if type(cwd) ~= "string" or cwd == "" then
			return nil
		end
		if not asked[cwd] then
			asked[cwd] = true
			head(cwd, function(b: string?)
				if b then
					local next = table.clone(live:peek())
					next[cwd] = b
					live:set(next)
				end
			end)
		end
		return live:get()[cwd]
	end

	-- The pull request a chat's branch is in (its checkout on this device;
	-- its branch there now when none is given): in the repository gh would
	-- choose (a fork's upstream), else in the one you push to.
	function M.pr_of_chat(cwd: string?, branch: string?): any
		return pulls.task(function(resolve, reject)
			local function find(b: string?)
				if not cwd or not b or b == "" or b == "main" or b == "master" then
					resolve(nil)
					return
				end
				pulls.repository(cwd):after(function(repo: string)
					pulls.for_branch(repo, b):after(function(pr: any)
						if pr then
							resolve(pr)
							return
						end
						pulls.repositories(cwd):after(function(list: { string })
							if list[1] and list[1] ~= repo then
								pulls.for_branch(list[1], b):after(resolve, reject)
							else
								resolve(nil)
							end
						end, function()
							resolve(nil)
						end)
					end, reject)
				end, reject)
			end
			if cwd and (not branch or branch == "") then
				head(cwd, find)
			else
				find(branch)
			end
		end)
	end

	-- A chat's pull requests: its own repository's, then each submodule's
	-- whose checkout is on a branch of its own (the same change made across
	-- repositories), each once.
	local BASES = { main = true, master = true, dev = true, develop = true, trunk = true }
	function M.prs_of_chat(cwd: string, branch: string): any
		return pulls.task(function(resolve, reject)
			local found: { [number]: any } = {}
			local last = 0
			local waiting = 2
			local failed: any = nil
			local function settle()
				waiting -= 1
				if waiting > 0 then
					return
				end
				if failed ~= nil then
					reject(failed)
					return
				end
				local out: { any } = {}
				local seen: { [string]: boolean } = {}
				for i = 0, last do
					local pr = found[i]
					if pr and pr.url and not seen[pr.url] then
						seen[pr.url] = true
						table.insert(out, pr)
					end
				end
				resolve(out)
			end
			M.pr_of_chat(cwd, branch):after(function(pr: any)
				found[0] = pr
				settle()
			end, function(why: any)
				failed = why or "failed"
				settle()
			end)
			pulls.submodules(cwd):after(function(subs: { any })
				last = #subs
				for i, sub in subs do
					waiting += 1
					head(`{cwd}/{sub.path}`, function(b: string?)
						if not b or BASES[b] then
							settle()
							return
						end
						pulls.for_branch(sub.repo, b):after(function(pr: any)
							found[i] = pr
							settle()
						end, settle)
					end)
				end
				settle()
			end, settle)
		end)
	end

	-- The text highlighted in the window, as the app reads it (the fork's
	-- `plugin.<id>.selection`, with "clipboard"); nil on an app without it.
	local function read_selection(done: (text: string?) -> ())
		local ok, task = pcall(ui.call, "plugin.pr-review.selection")
		if not ok or not task then
			done(nil)
			return
		end
		task:after(function(sel: any)
			local text = if type(sel) == "table" and type(sel.text) == "string" then sel.text else nil
			done(if text and string.match(text, "%S") then string.sub(text, 1, MAX_PICK) else nil)
		end, function()
			done(nil)
		end)
	end

	-- What an exchange asked for, over it: a fix, an overview, a review…
	local ASKED: { [string]: string } = { fix = "ask.fix_asked", overview = "ask.overview_asked", review = "ask.review_asked", checks = "ask.checks_asked", fix_all = "ask.fix_all_asked", apply = "ask.apply_asked" }

	-- What an exchange is doing, under it: waiting for its chat, on its
	-- way, being answered, the answer, or why there is none.
	local function exchange_status(e: any, chat_title: (id: string) -> string): Node
		local status = ask.status(e)
		-- (Its chat's name as the chats are known: it can be built before.)
		local function line(key: string, args: { [string]: any }?, color: string?): Node
			return ui.text {
				function(): string
					local all = table.clone(args or {})
					all.chat = chat_title(e.chat)
					return zeron.s(key, all)
				end,
				literal = true,
				wrap = true,
				grow = 1,
				min_w = 0,
				text_size = "$font.size.sm",
				color = color or "$text.tertiary",
			}
		end
		local function again(): Node?
			return if e.prompt
				then Button {
					zeron.t("ask.again"),
					tone = "ghost",
					size = "sm",
					on_click = function()
						ask.again(e.id)
					end,
				}
				else nil
		end
		if status == "done" then
			local ended = if e.outcome == "interrupted" then "ask.stopped" elseif e.outcome == "errored" or e.outcome == "limited" then "ask.errored" else nil
			-- (An agent review's answer is its findings, shown in the code.)
			local findings = if e.kind == "review" then ask.findings(e.reply) else nil
			return ui.column {
				w_full = true,
				gap = "$space.1",
				if findings then ui.text { zeron.s("ask.review_found", { n = #findings }), literal = true, wrap = true, text_size = "$font.size.sm", color = "$text.secondary" } else nil,
				ui.text {
					function(): string
						return chat_title(e.chat)
					end,
					literal = true,
					text_size = "$font.size.xs",
					color = "$text.tertiary",
				},
				if e.reply == "" then ui.text { zeron.t("ask.no_words"), text_size = "$font.size.sm", color = "$text.tertiary" } elseif findings then nil else Markdown { text = e.reply },
				if ended then ui.text { zeron.t(ended), text_size = "$font.size.xs", color = "$warning" } else nil,
			}
		elseif status == "failed" then
			return ui.row { w_full = true, gap = "$space.2", items = "center", line("ask.failed", { why = e.failed }, "$danger"), again() }
		elseif status == "lost" then
			return ui.row { w_full = true, gap = "$space.2", items = "center", line("ask.lost"), again() }
		elseif status == "held" then
			return ui.row {
				w_full = true,
				gap = "$space.2",
				items = "center",
				ui.div { color = "$text.tertiary", Icon { name = "clock-circle", size = 12 } },
				line("ask.held"),
				Button {
					zeron.t("ask.cancel"),
					tone = "ghost",
					size = "sm",
					on_click = function()
						ask.cancel(e.id)
					end,
				},
			}
		end
		local key = if status == "sent" then "ask.sending" else "ask.waiting"
		return ui.row { w_full = true, gap = "$space.2", items = "center", progress.ProgressRing { size = 12, tone = "neutral", label = zeron.s(key, { chat = chat_title(e.chat) }) }, line(key) }
	end

	-- One question and its answer, in the Ask pane (`now`: it as it
	-- changes); the words it sent, on asking (`shown`: the exchanges showing
	-- theirs, by id). (Built once: only what it's doing is built again, so a
	-- control focused in the pane stays, and the pane where it was.)
	local function Exchange(now: any, chat_title: (id: string) -> string, shown: any): Node
		local e = now:peek()
		local function showing(): boolean
			return (shown:get() or {})[e.id] == true
		end
		return ui.column {
			w_full = true,
			gap = "$space.2",
			py = "$space.3",
			border_sides = { 0, 0, 1, 0 },
			border_color = "$border.subtle",
			if e.kind and ASKED[e.kind] then ui.row { gap = "$space.1", items = "center", ui.div { color = "$accent", Icon { name = "magic-stick", size = 12 } }, ui.text { zeron.t(ASKED[e.kind]), text_size = "$font.size.xs", color = "$accent" } } else nil,
			if e.checks
				then ui.column {
					w_full = true,
					gap = "$zeron.space.hair",
					table.unpack((function(): { Node }
						local out: { Node } = {}
						for i, c in e.checks do
							table.insert(out, ui.text { `{i}. {c.name or ""}`, literal = true, text_size = "$font.size.sm", weight = "$font.weight.medium", truncate = true })
						end
						return out
					end)()),
				}
				else nil,
			if e.items
				then (function(): Node
					local col: { any } = { w_full = true, gap = "$space.2" }
					for i, it in e.items do
						table.insert(col, ui.column {
							w_full = true,
							gap = "$zeron.space.hair",
							ui.text { `{i}. {it.where or ""}`, literal = true, text_size = "$font.size.xs", color = "$text.tertiary", truncate = true },
							ui.text { it.question or "", literal = true, wrap = true, text_size = "$font.size.sm", weight = "$font.weight.medium" },
						})
					end
					return ui.column(col)
				end)()
				else nil,
			if e.where then ui.text { e.where, literal = true, text_size = "$font.size.xs", color = "$text.tertiary", truncate = true } else nil,
			if e.snippet and e.snippet ~= ""
				then ui.div {
					w_full = true,
					p = "$space.2",
					rounded = "$radius.md",
					bg = "$zeron.code.wash",
					max_h = 140,
					overflow = "hidden",
					ui.text { e.snippet, literal = true, font = "$font.mono", text_size = "$font.size.xs", color = "$text.secondary", wrap = true },
				}
				else nil,
			if e.question and e.question ~= "" then ui.text { e.question, literal = true, wrap = true, text_size = "$font.size.sm", weight = "$font.weight.medium" } else nil,
			ui.show(function(): boolean
				return showing() and e.prompt ~= nil
			end, function(): Node
				return ui.div {
					w_full = true,
					p = "$space.2",
					rounded = "$radius.md",
					bg = "$zeron.code.wash",
					ui.text { e.prompt, literal = true, selectable = true, font = "$font.mono", text_size = "$font.size.xs", color = "$text.secondary", wrap = true },
				}
			end),
			ui.presence(function(): string
				return ask.status(now:get())
			end, function(): Node
				return exchange_status(now:peek(), chat_title)
			end, { w_full = true }),
			ui.row {
				gap = "$space.1",
				if e.prompt
					then Button {
						function(): string
							return zeron.s(if showing() then "ask.prompt_hide" else "ask.prompt_show")
						end,
						tone = "ghost",
						size = "sm",
						on_click = function()
							local now = table.clone(shown:peek() or {})
							now[e.id] = if now[e.id] then nil else true
							shown:set(now)
						end,
					}
					else nil,
				Button {
					zeron.t("ask.open_chat"),
					tone = "ghost",
					size = "sm",
					on_click = function()
						zeron.open({ session = e.chat })
					end,
				},
			},
		}
	end

	-- The review: the viewer, Ask beside it (full) or under it (a panel).
	M.Review = ui.component(function(props: { url: string, chat: string?, full: boolean, on_close: (() -> ())? }): Node
		local url, from, full = props.url, props.chat, props.full
		local pr = ui.use_state(nil :: any)
		local target = ui.use_state(nil :: string?)
		local picked = ui.use_state(nil :: string?)
		local draft = ui.use_state("")
		local note = ui.use_state(nil :: string?)
		-- (The Ask pane's scroll: at its end once something is asked, where
		-- the newest exchange is.)
		local pane_scroll = ui.use_state(0)
		local prompts_shown = ui.use_state({} :: { [string]: boolean })
		-- (What the viewer lends the pane: the threads still open, and
		-- sending them all to be fixed. Functions, which a state can't hold:
		-- kept here, a state counting each lending.)
		local lent: any = nil
		local lent_n = ui.use_state(0)
		local bridge = {
			get = function(): any
				lent_n:get()
				return lent
			end,
			peek = function(): any
				return lent
			end,
		}
		pulls.pr(url, false, function(d: any)
			if not pr:peek() then
				pr:set(d)
			end
		end):after(function(d: any)
			pr:set(d)
			remember(d)
		end, function() end)

		local checkout = ui.use_state(nil :: any)
		local locating = ui.use_state(true)
		local starting = ui.use_state(false)
		local generation = 0
		local previous: string? = nil
		ui.effect(function()
			local d = pr:get()
			if not d then return end
			-- Session updates share the projects signal. Only repeat Git
			-- discovery when the PR or local project folders change.
			local folders = {}
			for id, project in zeron.projects() do
				if project.here then table.insert(folders, `{id}:{project.path}`) end
			end
			table.sort(folders)
			local key = `{d.headRepo}:{d.headRefName}:{d.headRefOid}:` .. table.concat(folders, "\0")
			if previous == key then return end
			previous = key
			generation += 1
			local mine = generation
			locating:set(true)
			ask.checkout(d, function(found: any)
				if generation == mine then
					checkout:set(found)
					locating:set(false)
				end
			end)
		end)
		local function available(): boolean
			return not locating:get() and checkout:get() ~= nil and not starting:get()
		end
		local function hint(): string
			if locating:get() then return zeron.s("ask.locating") end
			if starting:get() then return zeron.s("ask.starting") end
			local found = checkout:get()
			return if found then zeron.s("ask.none_on_branch", { branch = found.branch }) else zeron.s("ask.no_chat")
		end
		local function chats(): { any }
			return ask.chats(url, checkout:get())
		end
		local function chat(): { id: string, title: string }?
			local list = chats()
			local want = target:get()
			for _, c in list do
				if c.id == want then
					return c
				end
			end
			return list[1]
		end
		local function title_of(id: string): string
			local s = zeron.sessions()[id]
			return if s and s.title and s.title ~= "" then s.title else zeron.s("ask.a_chat")
		end

		-- Asks the chat: the Ask box (with the questions waiting), or Fix.
		-- (`quiet`: what's asked shows where it was asked, not in the pane:
		-- the Summary's overview.)
		local function send(q: any, quiet: boolean?, delivered: (() -> ())?): boolean
			local d, c = pr:peek(), chat()
			if not d or not available() then
				zeron.toast(hint())
				return false
			end
			note:set(nil)
			-- (The same already on its way: that one, shown.)
			local title = if c then c.title else zeron.s("ask.a_chat")
			if not c then starting:set(true) end
			local fresh = ask.send(d, c and c.id, q, function(why: string?)
				if not c then starting:set(false) end
				if why then
					note:set(why)
					zeron.toast(why)
					return
				end
				if not c and delivered then delivered() end
				if not full then
					local fixing = q.kind == "fix" or q.kind == "fix_all" or q.kind == "checks" or q.kind == "apply"
					zeron.toast(zeron.s(if fixing then "ask.fix_sent" else "ask.sent", { chat = title }))
				end
			end, checkout:peek())
			if not fresh then
				if not c then starting:set(false) end
				zeron.toast(zeron.s("ask.already", { chat = title }))
				return false
			end
			if c and delivered then delivered() end
			if quiet then
				return true
			end
			if full and not pane_open:peek() then
				pane_open:set(true)
			end
			-- (Clamped to the end, then kept there as it lays out.)
			pane_scroll:set(1e9)
			return true
		end

		-- An agent review's findings (the newest review asked for), less
		-- those you dismissed.
		local function review_state(): string
			local e = ask.latest(url, "review")
			if not e then
				return "none"
			end
			local status = ask.status(e)
			return if status == "done" then "done" elseif status == "failed" or status == "lost" then "failed" else "waiting"
		end
		local function findings(): { any }
			local e = ask.latest(url, "review")
			local gone = dismissed:get() or {}
			local out: { any } = {}
			for _, f in (e and ask.findings(e.reply)) or {} do
				f.uid = `{e.id}|{f.id}`
				if not gone[f.uid] then
					table.insert(out, f)
				end
			end
			return out
		end

		-- The Summary's overview, written by the chat on its branch: asked
		-- for once, then kept with what was asked of it.
		local function overview(): Node
			local function write()
				send({ kind = "overview", question = "" }, true)
			end
			local body = ui.presence(function(): string
				local e = ask.latest(url, "overview")
				if not e then
					return "none"
				end
				return `{e.id}:{ask.status(e)}`
			end, function(key: string): Node
				local e = ask.latest(url, "overview")
				local what = string.match(key, ":(%a+)$") or key
				if what == "none" or not e then
					return ui.row {
						w_full = true,
						gap = "$space.3",
						items = "center",
						ui.text {
							function(): string
								local c = chat()
								return if c then zeron.s("overview.ask", { chat = c.title }) else hint()
							end,
							literal = true,
							wrap = true,
							grow = 1,
							min_w = 0,
							text_size = "$font.size.md",
							color = "$text.secondary",
						},
						Button {
							zeron.t("overview.write"),
							tone = "secondary",
							size = "sm",
							disabled = function(): boolean
								return not available()
							end,
							on_click = write,
							Icon { name = "magic-stick", size = 14 },
						},
					}
				elseif what == "held" then
					return ui.row {
						w_full = true,
						gap = "$space.2",
						items = "center",
						ui.div { color = "$text.tertiary", Icon { name = "clock-circle", size = 14 } },
						ui.text { zeron.s("ask.held", { chat = title_of(e.chat) }), literal = true, wrap = true, grow = 1, min_w = 0, text_size = "$font.size.md", color = "$text.tertiary" },
						Button {
							zeron.t("ask.cancel"),
							tone = "ghost",
							size = "sm",
							on_click = function()
								ask.cancel(e.id)
							end,
						},
					}
				elseif what == "sent" or what == "answering" then
					local text = zeron.s(if what == "sent" then "ask.sending" else "overview.writing", { chat = title_of(e.chat) })
					return ui.row {
						gap = "$space.2",
						items = "center",
						progress.ProgressRing { size = 14, tone = "neutral", label = text },
						ui.text { text, literal = true, text_size = "$font.size.md", color = "$text.tertiary" },
					}
				elseif what == "failed" or what == "lost" then
					local text = if what == "failed" then zeron.s("ask.failed", { why = e.failed or "" }) else zeron.s("ask.lost", { chat = title_of(e.chat) })
					return ui.row {
						w_full = true,
						gap = "$space.3",
						items = "center",
						ui.text { text, literal = true, wrap = true, grow = 1, min_w = 0, text_size = "$font.size.md", color = if what == "failed" then "$danger" else "$text.tertiary" },
						Button { zeron.t("overview.again"), tone = "ghost", size = "sm", on_click = write },
					}
				end
				return ui.column {
					w_full = true,
					gap = "$space.3",
					if e.reply == "" then ui.text { zeron.t("ask.no_words"), text_size = "$font.size.md", color = "$text.tertiary" } else Markdown { text = e.reply },
					ui.row {
						w_full = true,
						gap = "$space.2",
						items = "center",
						ui.text { zeron.s("overview.by", { chat = title_of(e.chat), when = ago_at(e.at) }), literal = true, truncate = true, grow = 1, min_w = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
						Button { zeron.t("overview.again"), tone = "ghost", size = "sm", on_click = write },
					},
				}
			end, { w_full = true })
			return Settings.Section { title = zeron.s("overview.title"), git.frame { id = "pr-review-overview", padded = true, body } }
		end
		-- (Fork.) An AI review: a model you choose with the composer's picker
		-- reviews the change in a chat of its own (started in the checkout of
		-- the chat asked here), and what it finds is posted on GitHub as one
		-- review of line comments. `reload`: the page again, once posted.
		local catalog: any = nil
		local function ai_review(reload: () -> ()): Node
			-- (An app without the fork's grant has no list: an empty picker,
			-- not the plugin withdrawn.)
			if not catalog then
				local ok, shared = pcall(ui.shared, "chat.catalog", nil :: any)
				catalog = if ok then shared else false
			end
			local function listed(): any
				return (catalog and catalog:get()) or {}
			end
			local model = ui.state("pr-review.ai_model", nil :: string?)
			local effort = ui.state("pr-review.ai_effort", nil :: string?)
			-- (The last choice, kept: put back once the store has it, and
			-- each new one written.)
			ui.effect(function()
				local kept = ai_choice:get() or {}
				if model:peek() == nil and type(kept.model) == "string" then
					model:set(kept.model)
					effort:set(kept.effort)
				end
			end)
			ui.effect(function()
				local m, e = model:get(), effort:get()
				local kept = ai_choice:peek() or {}
				if m and (m ~= kept.model or e ~= kept.effort) then
					ai_choice:set({ model = m, effort = e })
				end
			end)
			local function default_model(): string?
				local c = listed()
				local first = c.harnesses and c.harnesses[1]
				for _, m in c.models or {} do
					if m.default and (first == nil or m.harness == first.id) then
						return m.value
					end
				end
				local m = (c.models or {})[1]
				return m and m.value
			end
			local function chosen(): any?
				local v = model:peek() or default_model()
				for _, m in listed().models or {} do
					if m.value == v then
						return m
					end
				end
				return nil
			end
			local function latest(): any?
				return ask.latest(url, "ai_review")
			end
			local function status(): string
				local e = latest()
				return if e then ask.status(e) else "none"
			end
			local function busy(): boolean
				local s = status()
				return s == "starting" or s == "sent" or s == "answering" or s == "held" or s == "posting"
			end
			-- (Posted while you look: the page again, its comments in it.)
			local last: string? = nil
			ui.effect(function()
				local s = status()
				if s == "posted" and last ~= nil and last ~= "posted" then
					reload()
				end
				last = s
			end)
			local function start()
				local d, c, m = pr:peek(), chat(), chosen()
				if not d or not available() then
					zeron.toast(hint())
					return
				end
				if not m then
					zeron.toast(zeron.s("ai.no_model"))
					return
				end
				-- (Its effort, if that model has it; else the model's own.)
				local e = effort:peek()
				local fits = false
				for _, l in m.efforts or {} do
					fits = fits or l.value == e
				end
				local fresh = ask.ai_review(d, {
					harness = m.harness,
					model = string.match(m.value, "^[^/]+/(.+)$") or m.value,
					effort = if fits then e else nil,
					label = m.label,
					from = c and c.id,
					checkout = checkout:peek(),
				})
				if not fresh then
					zeron.toast(zeron.s("ai.already"))
				end
			end
			local line = ui.presence(function(): string
				local e = latest()
				return if e then `{e.id}:{ask.status(e)}` else "none"
			end, function(key: string): Node
				local e = latest()
				local what = string.match(key, ":([%a_]+)$") or key
				if what == "none" or not e then
					return ui.text { zeron.t("ai.about"), wrap = true, text_size = "$font.size.md", color = "$text.secondary" }
				end
				local who = e.model or zeron.s("ai.a_model")
				local open_chat = if e.chat
					then Button {
						zeron.t("ask.open_chat"),
						tone = "ghost",
						size = "sm",
						on_click = function()
							zeron.open({ session = e.chat })
						end,
					}
					else nil
				local function row(lead: Node?, text: string, color: string, extra: Node?): Node
					return ui.row {
						w_full = true,
						gap = "$space.2",
						items = "center",
						lead,
						ui.text { text, literal = true, wrap = true, grow = 1, min_w = 0, text_size = "$font.size.md", color = color },
						extra,
						open_chat,
					}
				end
				local function ring(text: string): Node
					return progress.ProgressRing { size = 14, tone = "neutral", label = text }
				end
				if what == "starting" then
					local text = zeron.s("ai.starting", { model = who })
					return row(ring(text), text, "$text.tertiary")
				elseif what == "held" or what == "sent" or what == "answering" then
					local text = zeron.s("ai.reviewing", { model = who })
					return row(ring(text), text, "$text.tertiary")
				elseif what == "posting" or what == "done" then
					-- ("done": answered, its posting about to begin.)
					local text = zeron.s("ai.posting", { model = who })
					return row(ring(text), text, "$text.tertiary")
				elseif what == "posted" then
					local p = e.posted or {}
					return row(
						ui.div { color = "$success", Icon { name = "check-circle", size = 14 } },
						zeron.s("ai.posted", { model = who, n = p.n or 0, off = p.off or 0, when = ago_at(p.at) }),
						"$text.secondary"
					)
				elseif what == "post_failed" then
					return row(nil, zeron.s("ai.post_failed", { why = e.post_failed or "" }), "$danger", Button {
						zeron.t("ai.post_again"),
						tone = "ghost",
						size = "sm",
						on_click = function()
							ask.post_again(e.id)
						end,
					})
				elseif what == "failed" then
					return row(nil, zeron.s("ai.failed", { why = e.failed or "" }), "$danger")
				end
				return row(nil, zeron.s("ai.lost", { model = who }), "$text.tertiary")
			end, { w_full = true })
			local controls = ui.row {
				w_full = true,
				gap = "$space.2",
				items = "center",
				ModelPicker {
					model = model,
					effort = effort,
					harnesses = function(): { any }
						return listed().harnesses or {}
					end,
					models = function(): { any }
						return listed().models or {}
					end,
					default_model = default_model,
					loading = function(): boolean
						return listed().complete ~= true
					end,
				},
				ui.div { grow = 1 },
				Button {
					function(): string
						return zeron.s(if status() == "none" then "ai.start" else "ai.again")
					end,
					tone = "secondary",
					size = "sm",
					disabled = function(): boolean
						return busy() or not available()
					end,
					on_click = start,
					Icon { name = "magic-stick", size = 14 },
				},
			}
			return Settings.Section {
				title = zeron.s("ai.title"),
				git.frame { id = "pr-review-ai", padded = true, ui.column { w_full = true, gap = "$space.3", line, controls } },
			}
		end

		local function ask_box()
			local q = draft:peek()
			local items = queue_of(url)
			if string.match(q, "%S") == nil and #items == 0 then
				return
			end
			local selection = picked:peek()
			send({ question = q, snippet = selection, items = if #items > 0 then items else nil }, false, function()
				if draft:peek() == q then draft:set("") end
				if picked:peek() == selection then picked:set(nil) end
				local sent, left = {}, {}
				for _, item in items do sent[item.id] = true end
				for _, item in queue_of(url) do
					if not sent[item.id] then table.insert(left, item) end
				end
				set_queue(url, left)
			end)
		end

		local hooks = {
			-- (A question under lines: it waits with the others.)
			queue = function(q: any)
				local list = table.clone(queue_of(url))
				local item = table.clone(q)
				item.id = `{os.time()}-{math.random(1, 1000000)}`
				table.insert(list, item)
				set_queue(url, list)
				if full and not pane_open:peek() then
					pane_open:set(true)
				end
			end,
			-- (A review thread: the chat deals with it now.)
			fix = function(f: any)
				send({ kind = "fix", where = f.where, snippet = f.snippet, lang = f.lang, comments = f.comments, question = (f.comments[1] and f.comments[1].body) or "" })
			end,
			-- (Every thread still open, at once.)
			fix_all = function(items: { any })
				send({ kind = "fix_all", items = items, question = "" })
			end,
			-- (Checks that failed, with what their logs said.)
			fix_checks = function(list: { any })
				send({ kind = "checks", checks = list, question = "" })
			end,
			-- (A reviewer's suggested change, made by the chat.)
			apply = function(a: any)
				send({ kind = "apply", where = a.where, snippet = a.snippet, suggestion = a.suggestion, lang = a.lang, comments = a.comments, question = "" })
			end,
			-- (The chat reviews its own change; its findings stand in the code.)
			review_code = function()
				send({ kind = "review", question = "" })
			end,
			review_state = review_state,
			findings = findings,
			dismiss = function(uid: string)
				local next = table.clone(dismissed:peek() or {})
				next[uid] = true
				dismissed:set(next)
			end,
			overview = overview,
			ai_review = ai_review,
			-- (Another pull request, in its place: its stack's, a revert.)
			open = function(link: string)
				M.open(link, from)
			end,
			attach = function(b: any)
				if lent ~= b then
					lent = b
					lent_n:set(lent_n:peek() + 1)
				end
			end,
			ask_label = function(): string?
				local c = chat()
				return c and c.title
			end,
			actions = function(_d: any): Node
				if not full then
					return IconButton {
						icon = "expand-arrows",
						label = zeron.s("review.full_screen"),
						size = "sm",
						tone = "quiet",
						on_click = function()
							M.open(url, from)
						end,
					}
				end
				return IconButton {
					icon = "side-chat",
					label = zeron.s("review.ask_pane"),
					size = "sm",
					tone = "quiet",
					lit = function(): boolean
						return pane_open:get() == true
					end,
					on_click = function()
						pane_open:set(not pane_open:peek())
					end,
				}
			end,
		}

		-- Which chat is asked: the branch's (newest first), chosen among them.
		local function who(): Node
			return ui.presence(function(): string
				return if #chats() > 1 then "pick" else "one"
			end, function(key: string): Node
				if key == "pick" then
					return Select {
						value = target,
						options = function(): { any }
							local out = {}
							for _, c in chats() do
								table.insert(out, { value = c.id, label = c.title, icon = "chat-round-line" })
							end
							return out
						end,
					}
				end
				return ui.text {
					function(): string
						local c = chat()
						if c then
							return zeron.s("ask.to", { chat = c.title })
						end
						return hint()
					end,
					literal = true,
					text_size = "$font.size.sm",
					color = "$text.secondary",
					truncate = true,
				}
			end, { w_full = true })
		end

		-- What you highlighted, to be asked about (put away with its ×).
		local function chip(): Node
			return ui.show(function(): boolean
				return picked:get() ~= nil
			end, ui.row {
				w_full = true,
				gap = "$space.2",
				items = "start",
				p = "$space.2",
				rounded = "$radius.md",
				bg = "$zeron.code.wash",
				ui.text {
					function(): string
						local t = picked:get() or ""
						return if #t > 400 then string.sub(t, 1, 400) .. "…" else t
					end,
					literal = true,
					font = "$font.mono",
					text_size = "$font.size.xs",
					color = "$text.secondary",
					wrap = true,
					grow = 1,
					min_w = 0,
					max_h = 96,
					overflow = "hidden",
				},
				IconButton {
					icon = "close",
					label = zeron.s("ask.drop_selection"),
					size = "sm",
					tone = "quiet",
					on_click = function()
						picked:set(nil)
					end,
				},
			})
		end

		-- The questions waiting, each to take back with its ×.
		local function waiting(): Node
			return ui.presence(function(): string
				local ids: { string } = {}
				for _, it in queue_of(url) do
					table.insert(ids, it.id or "")
				end
				return table.concat(ids, ",")
			end, function(): Node
				local list = queue_of(url)
				if #list == 0 then
					return ui.div { hidden = true }
				end
				local col: { any } = {
					w_full = true,
					gap = "$space.1",
					ui.text { zeron.s("ask.waiting_n", { n = #list }), literal = true, text_size = "$font.size.xs", weight = "$font.weight.medium", color = "$text.secondary" },
				}
				for _, it in list do
					local id = it.id
					table.insert(col, ui.row {
						w_full = true,
						gap = "$space.2",
						items = "start",
						pl = "$space.2",
						py = "$space.1",
						rounded = "$radius.md",
						bg = "$zeron.code.wash",
						ui.column {
							grow = 1,
							min_w = 0,
							gap = "$zeron.space.hair",
							pt = "$space.1",
							ui.text { it.where or "", literal = true, truncate = true, font = "$font.mono", text_size = "$font.size.xs", color = "$text.tertiary" },
							ui.text { it.question or "", literal = true, wrap = true, text_size = "$font.size.sm", max_h = 60, overflow = "hidden" },
						},
						IconButton {
							icon = "close",
							label = zeron.s("ask.drop_question"),
							size = "sm",
							tone = "quiet",
							on_click = function()
								local next: { any } = {}
								for _, x in queue_of(url) do
									if x.id ~= id then
										table.insert(next, x)
									end
								end
								set_queue(url, next)
							end,
						},
					})
				end
				return ui.column(col)
			end, { w_full = true })
		end

		-- Questions worth asking of most pull requests, one press each (while
		-- nothing's written, highlighted or waiting).
		local function prompts(): { string }
			local d = pr:get()
			local out = { zeron.s("prompt.first"), zeron.s("prompt.break") }
			for _, c in (d and d.statusCheckRollup) or {} do
				local s = string.upper(c.conclusion or c.state or "")
				if s == "FAILURE" or s == "ERROR" or s == "TIMED_OUT" then
					table.insert(out, zeron.s("prompt.check", { name = c.name or c.context or "" }))
					break
				end
			end
			for _, t in (d and d.reviewThreads) or {} do
				if not t.isResolved then
					table.insert(out, zeron.s("prompt.threads"))
					break
				end
			end
			table.insert(out, zeron.s("prompt.tests"))
			return out
		end
		local function suggested(): Node
			return ui.show(function(): boolean
				return string.match(draft:get(), "%S") == nil and picked:get() == nil and #queue_of(url) == 0 and available()
			end, ui.presence(function(): string
				return table.concat(prompts(), "\n")
			end, function(key: string): Node
				local row: { any } = { w_full = true, flex_wrap = true, gap = "$space.1" }
				for text in string.gmatch(key, "[^\n]+") do
					table.insert(row, Button {
						text,
						tone = "secondary",
						size = "sm",
						on_click = function()
							send({ question = text })
						end,
					})
				end
				return ui.row(row)
			end, { w_full = true }))
		end

		-- Every thread still open, to the chat in one message (what the
		-- viewer counts, once it's here).
		local function fix_all(): Node
			return ui.show(function(): boolean
				local b = bridge:get()
				return b ~= nil and b.unresolved() > 0 and available()
			end, Button {
				function(): string
					local b = bridge:get()
					return zeron.s("ask.fix_all", { n = if b then b.unresolved() else 0 })
				end,
				tone = "secondary",
				size = "sm",
				w_full = true,
				on_click = function()
					local b = bridge:peek()
					if b then
						b.fix_all()
					end
				end,
				Icon { name = "magic-stick", size = 14 },
			})
		end

		local function composer(rows: number): Node
			return ui.column {
				w_full = true,
				gap = "$space.2",
				fix_all(),
				suggested(),
				waiting(),
				chip(),
				TextArea {
					value = draft,
					placeholder = function(): string
						if #queue_of(url) > 0 then
							return zeron.s("ask.placeholder_queue")
						end
						return zeron.s(if picked:get() then "ask.placeholder_selection" else "ask.placeholder")
					end,
					name = zeron.s("ask.question"),
					rows = rows,
					max_rows = 10,
					w_full = true,
					on_submit = function()
						ask_box()
					end,
				},
				ui.row {
					w_full = true,
					gap = "$space.2",
					items = "center",
					ui.div { grow = 1, min_w = 0, who() },
					Button {
						function(): string
							local n = #queue_of(url)
							return if n > 0 then zeron.s("ask.send_n", { n = n }) else zeron.s("ask.ask")
						end,
						size = "sm",
						disabled = function(): boolean
							return not available() or (string.match(draft:get(), "%S") == nil and #queue_of(url) == 0)
						end,
						on_click = ask_box,
					},
				},
				ui.show(function(): boolean
					return note:get() ~= nil
				end, ui.text {
					function(): string
						return zeron.s("ask.failed", { why = note:get() or "" })
					end,
					literal = true,
					wrap = true,
					text_size = "$font.size.sm",
					color = "$danger",
				}),
			}
		end

		local viewer = ui.column {
			grow = 1,
			min_w = 0,
			min_h = 0,
			h_full = true,
			-- (Let go over the review: what's highlighted now, to ask about.)
			on_release = function()
				ui.after(30, function()
					read_selection(function(text: string?)
						if text then
							picked:set(text)
						end
					end)
				end)
			end,
			-- (Full screen: back to the page's list, above the review.)
			if props.on_close
				then ui.row {
					w_full = true,
					shrink = 0,
					px = "$space.4",
					pt = "$space.3",
					Button {
						tone = "ghost",
						size = "sm",
						Icon { name = "alt-arrow-left", size = 14 },
						zeron.t("review.back"),
						on_click = props.on_close,
					},
				}
				else nil,
			ui.div { w_full = true, grow = 1, min_h = 0, Viewer { tab = { data = { url = url } }, review = hooks } },
		}

		if not full then
			return ui.column {
				w_full = true,
				h_full = true,
				viewer,
				ui.show(function(): boolean
					return picked:get() ~= nil or #queue_of(url) > 0
				end, ui.column {
					w_full = true,
					shrink = 0,
					p = "$space.3",
					border_sides = { 1, 0, 0, 0 },
					border_color = "$border.subtle",
					composer(2),
				}),
			}
		end

		local pane = ui.show(function(): boolean
			return pane_open:get() == true
		end, ui.column {
			id = "pr-review-ask",
			w = ui.raw(PANE_W, "the Ask pane beside the review"),
			shrink = 0,
			h_full = true,
			min_h = 0,
			border_sides = { 0, 0, 0, 1 },
			border_color = "$border.subtle",
			ui.row {
				w_full = true,
				h = 48,
				shrink = 0,
				px = "$space.4",
				items = "center",
				gap = "$space.2",
				Text { zeron.t("ask.title"), style = "heading", grow = 1 },
				Button {
					zeron.t("ask.clear"),
					tone = "ghost",
					size = "sm",
					on_click = function()
						ask.clear(url)
					end,
				},
			},
			ui.scroll {
				w_full = true,
				grow = 1,
				min_h = 0,
				px = "$space.4",
				offset = pane_scroll,
				follow = true,
				ui.presence(function(): string
					return if #ask.of(url) == 0 then "empty" else "list"
				end, function(key: string): Node
					if key == "empty" then
						return ui.column {
							w_full = true,
							py = "$space.6",
							gap = "$space.2",
							ui.text { zeron.t("ask.empty"), wrap = true, text_size = "$font.size.sm", color = "$text.tertiary" },
						}
					end
					return ui.each(
						ui.computed(function(): { any }
							return ask.of(url)
						end),
						function(_e: any, _i: number, now: any): Node
							return Exchange(now, title_of, prompts_shown)
						end,
						{
							key = function(e: any): string
								return e.id
							end,
							w_full = true,
						}
					)
				end, { w_full = true }),
			},
			ui.column {
				w_full = true,
				shrink = 0,
				p = "$space.4",
				border_sides = { 1, 0, 0, 0 },
				border_color = "$border.subtle",
				composer(3),
			},
		})

		return ui.row {
			w_full = true,
			h_full = true,
			items = "stretch",
			viewer,
			pane,
		}
	end)

	local STATE_ICON: { [string]: string } = { open = "pull-request", draft = "pull-request-draft", merged = "git-merge", closed = "pull-request-closed" }

	local function state_of(pr: any): string
		return if pr.isDraft or pr.state == "draft" then "draft" else string.lower(pr.state or "open")
	end
	local function repo_of(url: string?): string?
		local owner, name = pulls.parse(url or "")
		return if owner then `{owner}/{name}` else nil
	end

	-- When GitHub last saw a change (`2026-11-01T10:00:00Z`), in words.
	local UTC_OFFSET = os.time() - os.time(os.date("!*t") :: any)
	local function ago(iso: string?): string?
		local y, mo, d, h, mi, se = string.match(iso or "", "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
		if not y then
			return nil
		end
		local at = os.time({ year = tonumber(y) :: number, month = tonumber(mo) :: number, day = tonumber(d) :: number, hour = tonumber(h) :: number, min = tonumber(mi) :: number, sec = tonumber(se) :: number }) + UTC_OFFSET
		local s = math.max(0, os.time() - at)
		if s < 60 then
			return zeron.s("time.just_now")
		elseif s < 3600 then
			return zeron.s("time.minutes", { n = s // 60 })
		elseif s < 86400 then
			return zeron.s("time.hours", { n = s // 3600 })
		end
		return zeron.s("time.days", { n = s // 86400 })
	end

	local function on_enter(go: () -> ()): (e: any) -> boolean?
		return function(e: any): boolean?
			if (e.key == "Enter" or e.key == " ") and not (e.cmd or e.ctrl or e.alt) then
				go()
				return true
			end
			return nil
		end
	end

	-- A pull request as a row of the home: its state's mark and title, then
	-- its repository and number, state, (who opened it) and last change;
	-- where its review and checks stand, while it's open.
	local function pr_row(pr: any, o: { chat: string?, who: boolean? }?): Node
		local opts = o or {}
		local state = state_of(pr)
		local repo = repo_of(pr.url) or pr.repository or ""
		local meta: { string } = { `{string.match(repo, "[^/]+$") or repo} #{pr.number}` }
		if state ~= "open" then
			table.insert(meta, zeron.s(`panel_row.state.{state}`))
		end
		if opts.who and pr.author and pr.author.login then
			table.insert(meta, zeron.s("home.by", { login = pr.author.login }))
		end
		local when = ago(pr.updatedAt)
		if when then
			table.insert(meta, zeron.s("home.updated", { when = when }))
		end
		local live = state == "open" or state == "draft"
		local chips: { any } = { gap = "$space.1", items = "center", shrink = 0 }
		if live then
			if pr.reviewDecision == "approved" then
				table.insert(chips, Badge.Review { state = "approved", size = "sm" })
			elseif pr.reviewDecision == "changesRequested" then
				table.insert(chips, Badge.Review { state = "changes", size = "sm" })
			end
			local ci = pr.ci and pr.ci.state
			local checks = if ci == "failed" then "failing" elseif ci == "pending" then "running" elseif ci == "passed" then "passing" else nil
			if checks then
				table.insert(chips, Badge.Checks { state = checks :: any, size = "sm" })
			end
		end
		local function open()
			M.open(pr.url, opts.chat)
		end
		return ui.row {
			role = "button",
			focusable = true,
			cursor = "pointer",
			label = zeron.s("home.pr_label", { number = pr.number, title = pr.title or "", repository = repo, state = zeron.s(`panel_row.state.{state}`) }),
			w_full = true,
			gap = "$space.3",
			items = "center",
			px = "$space.3",
			py = "$space.2",
			rounded = "$radius.md",
			hover = { bg = "$hover" },
			focus = control.ring,
			on_click = open,
			on_key = on_enter(open),
			ui.div { shrink = 0, color = `$zeron.pr.{state}`, Icon { name = (STATE_ICON[state] or "pull-request") :: any, size = 16 } },
			ui.column {
				grow = 1,
				min_w = 0,
				gap = "$zeron.space.hair",
				ui.text { pr.title or "", literal = true, truncate = true, text_size = "$font.size.md", color = if live then "$text.primary" else "$text.secondary" },
				ui.text { table.concat(meta, " · "), literal = true, truncate = true, text_size = "$font.size.xs", color = "$text.tertiary" },
			},
			if #chips > 0 then ui.row(chips) else nil,
		}
	end

	-- A section of the home: its name and how many, over a card of rows.
	local function block(title: () -> string, count: (() -> number)?, children: { any }): Node
		local box: { any } = { w_full = true, p = "$space.1", rounded = "$radius.lg", border = 1, border_color = "$border.subtle" }
		for _, c in children do
			table.insert(box, c)
		end
		return ui.column {
			w_full = true,
			gap = "$space.2",
			pb = "$space.6",
			ui.row {
				w_full = true,
				items = "center",
				gap = "$space.2",
				px = "$space.1",
				Text { title, style = "label", tone = "secondary" },
				if count
					then ui.text {
						function(): string
							return tostring(count())
						end,
						tabular = true,
						text_size = "$font.size.xs",
						color = "$text.tertiary",
					}
					else nil,
			},
			ui.column(box),
		}
	end

	-- A chat and its pull requests (one in each repository it changed: its
	-- own and its submodules').
	local function chat_group(c: any): Node
		local col: { any } = {
			w_full = true,
			ui.row {
				w_full = true,
				items = "center",
				gap = "$space.2",
				pl = "$space.3",
				pr = "$space.1",
				pt = "$space.2",
				pb = "$space.1",
				ui.div { shrink = 0, color = "$text.tertiary", Icon { name = "chat-round-line", size = 14 } },
				ui.text { if c.title ~= "" then c.title else zeron.s("ask.a_chat"), literal = true, truncate = true, grow = 1, min_w = 0, text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.secondary" },
				Button {
					zeron.t("ask.open_chat"),
					tone = "ghost",
					size = "xs",
					on_click = function()
						zeron.open({ session = c.id })
					end,
				},
			},
		}
		for _, pr in c.prs do
			table.insert(col, pr_row(pr, { chat = c.id }))
		end
		return ui.column(col)
	end

	-- Repositories Home leaves out (its settings), and whether your chats'
	-- closed and merged pull requests are unfolded.
	local hidden = zeron.store("hidden_repos", {} :: { [string]: boolean })
	local show_done = zeron.store("show_done", false)
	local function shown(repo: string?): boolean
		return repo == nil or not (hidden:get() or {})[repo]
	end

	-- Home's lists as last seen, kept across visits and restarts: it opens
	-- with them and freshens them behind, each at most once a minute. (A
	-- copy here is what's read and changed: the store's own writes come
	-- back a moment later, and two at once would lose one.)
	local function kept_map(key: string): any
		local saved = zeron.store(key, {} :: { [string]: any })
		local now = ui.state(`pr-review.{key}`, nil :: { [string]: any }?)
		local box = {}
		-- (In an effect: again once the store has come in, if it hadn't.)
		function box.load()
			local kept = saved:get() or {}
			local have = now:peek()
			if have == nil or (next(have) == nil and next(kept) ~= nil) then
				now:set(table.clone(kept))
			end
		end
		function box.get(): { [string]: any }
			return now:get() or {}
		end
		function box.peek(): { [string]: any }
			return now:peek() or {}
		end
		function box.replace(map: { [string]: any })
			now:set(map)
			saved:set(map)
		end
		function box.put(k: string, v: any)
			local next = table.clone(box.peek())
			next[k] = v
			box.replace(next)
		end
		return box
	end
	local seen_prs = kept_map("home_prs")
	local seen_open = kept_map("home_open")
	local seen_repos = kept_map("home_repos")
	local seen_asked = kept_map("home_review")

	-- Word of your pull requests while Zeron runs: a review landing, checks
	-- failing, one merged, your review asked for. GitHub is asked every two
	-- minutes (two searches over Home's repositories); its first answer is
	-- only remembered, so nothing old is told.
	local notify_on = zeron.store("notify", true)
	local watched = zeron.store("watched", {} :: any)
	local repos_kept = zeron.store("home_repos", {} :: any)
	local function tell(title: string, pr: any)
		local body = `{pr.title or ""} · {repo_of(pr.url) or pr.repository or ""}`
		zeron.notify({ title = title, body = body }):after(function() end, function()
			zeron.toast(`{title}: {pr.title or ""}`)
		end)
	end
	local function watch()
		if not auth.who() or notify_on:peek() == false then
			return
		end
		local scope: { string } = {}
		for _, r in (repos_kept:peek() or {}).list or {} do
			if not (hidden:peek() or {})[r] then
				table.insert(scope, r)
			end
		end
		if #scope == 0 then
			return
		end
		pulls.search(scope, "author:@me"):after(function(mine: { any })
			pulls.search(scope, "is:open review-requested:@me"):after(function(asked: { any })
				local before = watched:peek() or {}
				local now_prs: { [string]: string } = {}
				local now_asked: { [string]: boolean } = {}
				for _, pr in mine do
					now_prs[pr.url] = `{pr.state or ""}|{pr.reviewDecision or ""}|{(pr.ci and pr.ci.state) or ""}`
				end
				for _, pr in asked do
					now_asked[pr.url] = true
				end
				if before.at then
					for _, pr in mine do
						local was = (before.prs or {})[pr.url]
						if was then
							local state, review, ci = string.match(was, "^(.-)|(.-)|(.*)$")
							local ci_now = (pr.ci and pr.ci.state) or ""
							local args = { number = pr.number }
							if pr.state == "MERGED" and state ~= "MERGED" then
								tell(zeron.s("notify.merged", args), pr)
							elseif pr.reviewDecision ~= review and pr.reviewDecision == "approved" then
								tell(zeron.s("notify.approved", args), pr)
							elseif pr.reviewDecision ~= review and pr.reviewDecision == "changesRequested" then
								tell(zeron.s("notify.changes", args), pr)
							elseif ci_now == "failed" and ci ~= "failed" and pr.state == "OPEN" then
								tell(zeron.s("notify.failed", args), pr)
							end
						end
					end
					for _, pr in asked do
						if not (before.asked or {})[pr.url] then
							tell(zeron.s("notify.asked", { number = pr.number }), pr)
						end
					end
				end
				watched:set({ at = os.time(), prs = now_prs, asked = now_asked })
			end, function() end)
		end, function() end)
	end
	zeron.every(120, watch)
	ui.after(20000, watch)

	-- Its switch in Home's settings.
	local NotifySwitch = ui.component(function(_props: {}): Node
		local on = ui.use_state(notify_on:peek() ~= false)
		return ui.row {
			w_full = true,
			items = "center",
			gap = "$space.3",
			ui.column {
				grow = 1,
				min_w = 0,
				gap = "$zeron.space.hair",
				ui.text { zeron.t("settings.notify"), text_size = "$font.size.sm" },
				ui.text { zeron.t("settings.notify_body"), wrap = true, text_size = "$font.size.xs", color = "$text.tertiary" },
			},
			Switch {
				value = on,
				label = zeron.s("settings.notify"),
				on_change = function(v: boolean)
					notify_on:set(v)
				end,
			},
		}
	end)
	local asked_at: { [string]: number } = {}
	local function due(key: string): boolean
		local now = os.time()
		if (asked_at[key] or 0) > now - 60 then
			return false
		end
		asked_at[key] = now
		return true
	end

	-- A repository's switch in Home's settings.
	local RepoSwitch = ui.component(function(props: { repo: string }): Node
		local on = ui.use_state(not (hidden:peek() or {})[props.repo])
		return ui.row {
			w_full = true,
			items = "center",
			gap = "$space.3",
			ui.text { props.repo, literal = true, text_size = "$font.size.sm", grow = 1, min_w = 0, truncate = true },
			Switch {
				value = on,
				label = zeron.s("settings.show_repo", { repository = props.repo }),
				on_change = function(v: boolean)
					local next = table.clone(hidden:peek() or {})
					next[props.repo] = if v then nil else true
					hidden:set(next)
				end,
			},
		}
	end)

	-- The page's home: who you're signed in as; one field that searches your
	-- repositories' pull requests (anyone's, open or not, as you type) or
	-- opens a pull request's link; your chats with their pull requests
	-- (closed and merged ones folded away); your own other open ones in
	-- your projects' repositories; the ones you looked at last. Settings:
	-- which repositories it shows.
	local Home = ui.component(function(_props: {}): Node
		local field = ui.use_state("")
		local query = ui.use_state("")
		local results = ui.use_state(nil :: { any }?)
		local failed = ui.use_state(nil :: string?)
		local settings_open = ui.use_state(false)
		ui.effect(function()
			seen_prs.load()
			seen_open.load()
			seen_repos.load()
			seen_asked.load()
		end)

		-- Your chats with a branch of their own (newest first) and, once
		-- GitHub says, each one's pull requests (as last seen till then).
		local chats = ui.computed(function(): { any }
			local list: { any } = {}
			for id, s in zeron.sessions() do
				local branch = M.branch_of(s)
				if branch and s.cwd then
					table.insert(list, { id = id, s = s, key = `{id}|{branch}`, branch = branch })
				end
			end
			table.sort(list, function(a, b): boolean
				return (tonumber(a.s.updated) or 0) > (tonumber(b.s.updated) or 0)
			end)
			return { table.unpack(list, 1, math.min(#list, 12)) }
		end)
		local prs = seen_prs
		ui.effect(function()
			for _, c in chats:get() do
				if due(`chat:{c.key}`) then
					M.prs_of_chat(c.s.cwd, c.branch):after(function(list: { any })
						-- (Kept for the chats shown, no others.)
						local next: { [string]: any } = {}
						for _, x in chats:peek() do
							next[x.key] = prs.peek()[x.key]
						end
						next[c.key] = list
						prs.replace(next)
					end, function() end)
				end
			end
		end)
		local function chats_where(open: boolean): { any }
			local out: { any } = {}
			local have = prs.get()
			for _, c in chats:get() do
				local list: { any } = {}
				local live = false
				for _, pr in have[c.key] or {} do
					if shown(repo_of(pr.url)) then
						table.insert(list, pr)
						live = live or not (pr.state == "CLOSED" or pr.state == "MERGED")
					end
				end
				if #list > 0 and live == open then
					local urls: { string } = {}
					for _, pr in list do
						table.insert(urls, `{pr.url}:{state_of(pr)}`)
					end
					table.insert(out, { id = c.id, key = `{c.key}|{table.concat(urls, ",")}`, title = c.s.title or "", prs = list })
				end
			end
			return out
		end
		local chats_open = ui.computed(function(): { any }
			return chats_where(true)
		end)
		local chats_done = ui.computed(function(): { any }
			return chats_where(false)
		end)

		-- Your projects on this computer (the one you chatted in last first)
		-- and their repositories on GitHub (each one's submodules' after its
		-- own).
		local folders = ui.computed(function(): string
			local last: { [string]: number } = {}
			for _, s in zeron.sessions() do
				if type(s.project) == "string" then
					last[s.project] = math.max(last[s.project] or 0, tonumber(s.updated) or 0)
				end
			end
			local list: { any } = {}
			for id, p in zeron.projects() do
				if p.here and type(p.path) == "string" and p.path ~= "" then
					table.insert(list, { path = p.path, at = last[id] or 0 })
				end
			end
			table.sort(list, function(a, b): boolean
				return if a.at ~= b.at then a.at > b.at else a.path < b.path
			end)
			local paths: { string } = {}
			for _, f in list do
				table.insert(paths, f.path)
			end
			return table.concat(paths, "\n")
		end)
		-- (As last seen till git has answered for every project.)
		local repos = {
			get = function(): { string }
				return seen_repos.get().list or {}
			end,
			peek = function(): { string }
				return seen_repos.peek().list or {}
			end,
		}
		ui.effect(function()
			local order: { string } = {}
			for path in string.gmatch(folders:get(), "[^\n]+") do
				table.insert(order, path)
			end
			-- (In the projects' order, whichever git answers first.)
			local of: { [string]: { string } } = {}
			local waiting = #order
			local function publish()
				waiting -= 1
				if waiting > 0 then
					return
				end
				local out: { string } = {}
				for _, path in order do
					for _, r in of[path] or {} do
						if not table.find(out, r) then
							table.insert(out, r)
						end
					end
				end
				if table.concat(out, "\n") ~= table.concat(repos.peek(), "\n") then
					seen_repos.replace({ list = out })
				end
			end
			for _, path in order do
				pulls.repositories(path):after(function(list: { string })
					of[path] = list
					publish()
				end, publish)
			end
		end)

		-- Each shown repository's open pull requests that are yours, once
		-- GitHub says (what was kept shows first).
		local open = seen_open
		ui.effect(function()
			for _, r in repos.get() do
				if shown(r) and due(`open:{r}`) then
					local function got(page: any)
						open.put(r, page.items or {})
					end
					-- (GitHub not answering: what was seen stays.)
					local function refresh()
						pulls.list(r, { filter = "authored", refresh = true }):after(got, function()
							if open.peek()[r] == nil then
								got({ items = {} })
							end
						end)
					end
					if open.peek()[r] ~= nil then
						refresh()
					else
						pulls.list(r, { filter = "authored", cached = true }):after(function(page: any)
							got(page)
							refresh()
						end, refresh)
					end
				end
			end
		end)
		-- (The ones a chat of yours is on show with the chat.)
		local function in_chats(): { [string]: boolean }
			local seen: { [string]: boolean } = {}
			local have = prs.get()
			for _, c in chats:get() do
				for _, pr in have[c.key] or {} do
					seen[pr.url] = true
				end
			end
			return seen
		end
		local function yours(): { any }
			local seen = in_chats()
			local out: { any } = {}
			local have = open.get()
			for _, r in repos.get() do
				if shown(r) then
					for _, pr in have[r] or {} do
						if not seen[pr.url] then
							seen[pr.url] = true
							table.insert(out, pr)
						end
					end
				end
			end
			table.sort(out, function(a, b): boolean
				return (a.updatedAt or "") > (b.updatedAt or "")
			end)
			return out
		end
		-- Yours sorted as an inbox: what needs you (checks failing, changes
		-- asked for), what can go in, what waits on others, drafts.
		local function category(pr: any): string
			if pr.isDraft then
				return "drafts"
			end
			local ci = pr.ci and pr.ci.state
			if ci == "failed" then
				return "failing"
			elseif pr.reviewDecision == "changesRequested" then
				return "changes"
			elseif pr.reviewDecision == "approved" and ci ~= "pending" then
				return "ready"
			end
			return "waiting"
		end
		local function yours_in(cat: string): () -> { any }
			return function(): { any }
				local out: { any } = {}
				for _, pr in yours() do
					if category(pr) == cat then
						table.insert(out, pr)
					end
				end
				return out
			end
		end
		-- Others' open pull requests that ask for your review, in the shown
		-- repositories (one search for all; as last seen till it answers).
		ui.effect(function()
			local scope: { string } = {}
			for _, r in repos.get() do
				if shown(r) then
					table.insert(scope, r)
				end
			end
			if #scope > 0 and due("asked") then
				pulls.search(scope, "is:open review-requested:@me"):after(function(items: { any })
					seen_asked.replace({ list = items })
				end, function() end)
			end
		end)
		local function asked_of_you(): { any }
			local out: { any } = {}
			local seen = in_chats()
			for _, pr in seen_asked.get().list or {} do
				if shown(repo_of(pr.url)) and not seen[pr.url] then
					table.insert(out, pr)
				end
			end
			return out
		end

		local function recents(): { any }
			local seen = in_chats()
			for _, pr in yours() do
				seen[pr.url] = true
			end
			for _, pr in asked_of_you() do
				seen[pr.url] = true
			end
			local out: { any } = {}
			for _, r in recent:get() or {} do
				if #out < 5 and not seen[r.url] and shown(repo_of(r.url)) then
					table.insert(out, r)
				end
			end
			return out
		end
		local function rows_of(list: () -> { any }, o: { who: boolean? }?): Node
			return ui.presence(function(): string
				local parts: { string } = {}
				for _, pr in list() do
					table.insert(parts, `{pr.url}:{state_of(pr)}:{pr.title or ""}:{pr.updatedAt or ""}:{pr.reviewDecision or ""}:{pr.ci and pr.ci.state or ""}`)
				end
				return table.concat(parts, "\n")
			end, function(): Node
				local col: { any } = { w_full = true }
				for _, pr in list() do
					table.insert(col, pr_row(pr, o))
				end
				return ui.column(col)
			end, { w_full = true })
		end
		local loading = ui.computed(function(): boolean
			return folders:get() ~= "" and next(open.get()) == nil
		end)

		-- The field: words are searched for as you type (in the shown
		-- repositories); a link opens its pull request on Enter; emptied,
		-- the lists come back.
		local function trim(text: string): string
			return string.match(text, "^%s*(.-)%s*$") or ""
		end
		local function search(text: string)
			query:set(text)
			results:set(nil)
			failed:set(nil)
			if text == "" then
				return
			end
			local scope: { string } = {}
			for _, r in repos.peek() do
				if not (hidden:peek() or {})[r] then
					table.insert(scope, r)
				end
			end
			pulls.search(scope, text):after(function(items: { any })
				if query:peek() == text then
					results:set(items)
				end
			end, function(why: any)
				if query:peek() == text then
					failed:set(tostring(why))
				end
			end)
		end
		local function commit()
			local text = trim(field:peek())
			if pulls.parse(text) then
				field:set("")
				search("")
				M.open(text, nil)
			elseif text ~= query:peek() then
				search(text)
			end
		end
		ui.effect(function()
			local text = trim(field:get())
			if text == "" then
				if query:peek() ~= "" then
					search("")
				end
				return
			end
			if pulls.parse(text) or #text < 2 then
				return
			end
			ui.after(400, function()
				if trim(field:peek()) == text and query:peek() ~= text then
					search(text)
				end
			end)
		end)
		local link_hint = ui.show(function(): boolean
			return pulls.parse(trim(field:get())) ~= nil
		end, ui.row {
			gap = "$space.2",
			items = "center",
			px = "$space.1",
			ui.text {
				function(): string
					local owner, name, number = pulls.parse(trim(field:get()))
					return if owner then zeron.s("home.enter_to_open", { number = number or "", repository = `{owner}/{name}` }) else ""
				end,
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			},
		})
		local found_now = ui.presence(function(): string
			if failed:get() then
				return "failed"
			end
			local list = results:get()
			if list == nil then
				return "searching"
			end
			local parts: { string } = { "list" }
			for _, pr in list do
				table.insert(parts, `{pr.url}:{pr.state}:{pr.isDraft == true}`)
			end
			return table.concat(parts, "\n")
		end, function(key: string): Node
			local q = query:peek()
			if key == "failed" then
				return ui.text { zeron.s("home.search_failed", { why = failed:peek() or "" }), literal = true, wrap = true, text_size = "$font.size.sm", color = "$danger" }
			elseif key == "searching" then
				return ui.row {
					gap = "$space.2",
					items = "center",
					px = "$space.1",
					progress.ProgressRing { size = 12, tone = "neutral", label = zeron.s("home.searching") },
					ui.text { zeron.s("home.searching"), literal = true, text_size = "$font.size.sm", color = "$text.tertiary" },
				}
			end
			local list = results:peek() or {}
			if #list == 0 then
				return EmptyState { icon = "search", title = zeron.s("home.no_results", { q = q }), body = zeron.s("home.no_results_body"), size = "sm" }
			end
			return block(function(): string
				return zeron.s("home.results", { q = q })
			end, function(): number
				return #list
			end, { rows_of(function(): { any }
				return list
			end, { who = true }) })
		end, { w_full = true })

		-- Settings: a switch for each repository Home could show.
		local settings = ui.column {
			w_full = true,
			gap = "$space.3",
			p = "$space.4",
			rounded = "$radius.lg",
			border = 1,
			border_color = "$border.subtle",
			Text { zeron.t("settings.title"), style = "label", tone = "secondary" },
			ui.text { zeron.t("settings.body"), wrap = true, text_size = "$font.size.sm", color = "$text.tertiary" },
			ui.presence(function(): string
				local all: { string } = table.clone(repos.get())
				for _, list in prs.get() do
					for _, pr in list do
						local r = repo_of(pr.url)
						if r and not table.find(all, r) then
							table.insert(all, r)
						end
					end
				end
				return table.concat(all, "\n")
			end, function(key: string): Node
				local col: { any } = { w_full = true, gap = "$space.2" }
				for r in string.gmatch(key, "[^\n]+") do
					table.insert(col, RepoSwitch { repo = r })
				end
				if #col == 0 then
					table.insert(col, ui.text { zeron.t("settings.none"), text_size = "$font.size.sm", color = "$text.tertiary" })
				end
				return ui.column(col)
			end, { w_full = true }),
			ui.div { h = 1, w_full = true, bg = "$border.subtle" },
			NotifySwitch {},
		}

		local function toggle_done()
			show_done:set(not show_done:peek())
		end
		local lists = ui.column {
			w_full = true,
			ui.show(function(): boolean
				return #chats_open:get() > 0 or #chats_done:get() > 0
			end, block(zeron.t("home.chats"), function(): number
				return #chats_open:get()
			end, {
				ui.column {
					w_full = true,
					gap = "$space.1",
					ui.each(chats_open, chat_group, { key = function(c: any): string
						return c.key
					end }),
				},
				ui.show(function(): boolean
					return #chats_open:get() == 0
				end, ui.text { zeron.t("home.no_open_chats"), px = "$space.3", py = "$space.2", text_size = "$font.size.sm", color = "$text.tertiary" }),
				ui.show(function(): boolean
					return #chats_done:get() > 0
				end, ui.row {
					role = "button",
					focusable = true,
					cursor = "pointer",
					expanded = function(): boolean
						return show_done:get() == true
					end,
					label = function(): string
						return zeron.s("home.done", { n = #chats_done:get() })
					end,
					w_full = true,
					items = "center",
					gap = "$space.2",
					px = "$space.3",
					py = "$space.2",
					rounded = "$radius.md",
					hover = { bg = "$hover" },
					focus = control.ring,
					on_click = toggle_done,
					on_key = on_enter(toggle_done),
					ui.div {
						shrink = 0,
						color = "$text.tertiary",
						ui.show(function(): boolean
							return show_done:get() == true
						end, Icon { name = "alt-arrow-down", size = 14 }),
						ui.show(function(): boolean
							return show_done:get() ~= true
						end, Icon { name = "alt-arrow-right", size = 14 }),
					},
					ui.text {
						function(): string
							return zeron.s("home.done", { n = #chats_done:get() })
						end,
						text_size = "$font.size.sm",
						color = "$text.secondary",
					},
				}),
				ui.show(function(): boolean
					return show_done:get() == true and #chats_done:get() > 0
				end, ui.column {
					w_full = true,
					gap = "$space.1",
					ui.each(chats_done, chat_group, { key = function(c: any): string
						return c.key
					end }),
				}),
			})),
			ui.show(function(): boolean
				return #asked_of_you() > 0
			end, block(zeron.t("home.inbox.review"), function(): number
				return #asked_of_you()
			end, { rows_of(asked_of_you, { who = true }) })),
			ui.column((function(): { any }
				local out: { any } = { w_full = true }
				for _, cat in { "failing", "changes", "ready", "waiting", "drafts" } do
					local list = yours_in(cat)
					table.insert(out, ui.show(function(): boolean
						return #list() > 0
					end, block(zeron.t(`home.inbox.{cat}`), function(): number
						return #list()
					end, { rows_of(list) })))
				end
				return out
			end)()),
			ui.show(function(): boolean
				return loading:get()
			end, ui.row {
				gap = "$space.2",
				items = "center",
				px = "$space.1",
				pb = "$space.6",
				progress.ProgressRing { size = 12, tone = "neutral", label = zeron.s("home.loading") },
				ui.text { zeron.t("home.loading"), text_size = "$font.size.sm", color = "$text.tertiary" },
			}),
			ui.show(function(): boolean
				return #recents() > 0
			end, block(zeron.t("home.recent"), nil, { rows_of(recents) })),
			ui.show(function(): boolean
				return not loading:get() and #chats_open:get() == 0 and #chats_done:get() == 0 and #yours() == 0 and #asked_of_you() == 0 and #recents() == 0
			end, EmptyState { icon = "pull-request", title = zeron.s("home.empty_title"), body = zeron.s("home.empty_body"), size = "sm" }),
		}

		return ui.scroll {
			w_full = true,
			h_full = true,
			ui.column { w_full = true, items = "center", px = "$space.6", pt = "$space.6", pb = "$space.8", ui.column {
				w_full = true,
				max_w = 760,
				gap = "$space.6",
				ui.row {
					w_full = true,
					items = "center",
					gap = "$space.2",
					Text { zeron.t("page.title"), style = "title", grow = 1 },
					ui.text {
						function(): string
							local me = auth.who()
							return if me then zeron.s("home.signed_in", { login = me.login }) else ""
						end,
						literal = true,
						text_size = "$font.size.sm",
						color = "$text.tertiary",
						pr = "$space.1",
					},
					IconButton {
						icon = "settings",
						label = zeron.s("settings.title"),
						size = "sm",
						tone = "quiet",
						lit = function(): boolean
							return settings_open:get()
						end,
						on_click = function()
							settings_open:set(not settings_open:peek())
						end,
					},
					Button { zeron.t("home.sign_out"), tone = "ghost", size = "sm", on_click = auth.sign_out },
				},
				ui.show(function(): boolean
					return settings_open:get()
				end, settings),
				ui.column {
					w_full = true,
					gap = "$space.2",
					SearchField {
						value = field,
						placeholder = zeron.s("home.field_placeholder"),
						name = zeron.s("home.field"),
						size = "lg",
						w_full = true,
						on_commit = function()
							commit()
						end,
					},
					link_hint,
				},
				ui.show(function(): boolean
					return query:get() ~= ""
				end, found_now),
				ui.show(function(): boolean
					return query:get() == ""
				end, lists),
			} },
		}
	end)

	-- The page: signed out, the sign-in; else the pull request, or the home.
	M.Page = ui.component(function(_props: {}): Node
		return ui.presence(function(): string
			if not auth.who() then
				return "signed-out"
			end
			local now = current:get() or {}
			return if type(now.url) == "string" then `pr:{now.url}:{now.chat or ""}` else "home"
		end, function(key: string): Node
			if key == "signed-out" then
				return ui.column { w_full = true, h_full = true, items = "center", justify = "center", p = "$space.6", auth.Card {} }
			elseif key == "home" then
				return Home {}
			end
			local now = current:peek()
			return M.Review {
				url = now.url,
				chat = now.chat,
				full = true,
				on_close = function()
					current:set({})
				end,
			}
		end, { w_full = true, h_full = true })
	end)

	-- The panel's tab: signed out, the sign-in; else the review.
	M.Tab = ui.component(function(props: { url: string, chat: string? }): Node
		return ui.presence(function(): string
			return if auth.who() then "in" else "out"
		end, function(key: string): Node
			if key == "out" then
				return ui.scroll { w_full = true, h_full = true, ui.column { w_full = true, p = "$space.4", auth.Card {} } }
			end
			return M.Review { url = props.url, chat = props.chat, full = false }
		end, { w_full = true, h_full = true })
	end)

	return M
end
