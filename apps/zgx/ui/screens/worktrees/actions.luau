-- What can be done with a checkout, wherever it is shown: the page's header,
-- the chat list, the Worktrees tab. Every question that could lose work is
-- asked here, once, over what the engine reads at that moment.

local ds = require("@ds")
local Radio = require("@ds/radio")
local Checkbox = require("@ds/checkbox")
local TextField = require("@ds/text_field")
local Banner = require("@ds/banner")
local sessions = require("@account/sessions")
local route = require("@app/screens/shell/route")
local data = require("@app/screens/worktrees/data")

local M = {}

type Project = sessions.Project
type Row = data.Row
export type Target = { project: Project, path: string, name: string, row: Row?, chat: string? }

local function t(key: string, args: { [string]: any }?): Message
	return ui.t(`worktrees.{key}`, args)
end
local function s(key: string, args: { [string]: any }?): string
	return t(key, args):get()
end
local function complain(title: string, why: string, key: string?)
	ds.toast.show { title = title, body = why, tone = "danger", key = key }
end

local function chat_of(id: string): sessions.Chat?
	local now = sessions.now:peek()
	for _, list in { now.chats, now.archived or {} } do
		for _, c in list do
			if c.id == id then
				return c
			end
		end
	end
	return nil
end
local function title_of(c: any?): string
	return if c and c.title ~= "" then (string.gsub(c.title, "%s+", " ")) else s("untitled")
end

-- Words for the engine's snapshot of a checkout's place among others.
local function target(project: Project, path: string, row: Row?, chat: string?): Target
	return { project = project, path = path, name = data.folder(path), row = row, chat = chat }
end

local function read(project: Project, path: string, done: (row: Row?) -> ())
	data.ask(project, "status", { path = path }, function(row: any)
		done(row)
	end, function()
		done(nil)
	end)
end

-- With no chat open there is no panel to hold the tab: a window has it then.
local overview = ui.state("worktrees_overview", nil :: string?)
local overview_open = ui.state("worktrees_overview_open", false)
local function overview_dialog(): Node
	return ds.Dialog {
		open = overview_open,
		size = "lg",
		icon = "worktree",
		title = t("tab"),
		cancel = ui.t("common.close"),
		build = function(): Node
			local id = overview:peek()
			return ui.div {
				w_full = true,
				h = 480,
				if id then require("@app/screens/worktrees/pane").View { project = id } else nil,
			}
		end,
	}
end
function M.show(chat: any, project: string?)
	if not chat then
		local id = project or route.new_chat_project:peek()
		if not data.project(id) then
			for _, p in sessions.projects:peek() do
				if p.git then
					id = p.id
					break
				end
			end
		end
		if data.project(id) then
			overview:set(id)
			overview_open:set(true)
		else
			ds.toast.show { title = s("no_project") }
		end
		return
	end
	local panel: any = require("@app/screens/panel")
	panel.open_plugin_tab(chat, { plugin = "zeron", kind = "worktrees", title = s("tab"), icon = "worktree", data = { project = project or chat.project } })
end

function M.open_chat(id: string)
	-- (From its window, which would stay over the chat.)
	overview_open:set(false)
	route.open_session(id)
end

-- What needs a chat in a checkout: the one asked from, the newest there, or
-- a new one.
local function in_checkout(p: Project, path: string, chat: string?, run: (chat: any) -> ())
	local newest = data.chats_in(p.device, path)[1]
	local id = chat or (newest and newest.id)
	local function go(it: string)
		M.open_chat(it)
		ui.after(80, function()
			run(data.chat(it) or { id = it, project = p.id, device = p.device, cwd = path })
		end)
	end
	if id then
		go(id)
		return
	end
	local row = data.row(p.id, path)
	sessions.create({ project = p.id, device = p.device, cwd = path, branch = row and row.branch }):after(go, function(err: any)
		complain(s("couldnt_create"), tostring(if type(err) == "table" then err.message else err))
	end)
end
-- Its uncommitted changes, where they are committed.
function M.commit(p: Project, path: string, chat: string?)
	in_checkout(p, path, chat, function(c: any)
		local panel: any = require("@app/screens/panel")
		panel.open_plugin_tab(c, { plugin = "zeron-git", kind = "git-changes", title = "Source control", icon = "git-branch" })
	end)
end

function M.new_chat(p: Project, path: string, branch: string?)
	sessions.create({ project = p.id, device = p.device, cwd = path, branch = branch }):after(function(id: string)
		route.open_session(id)
	end, function(err: any)
		complain(s("couldnt_create"), tostring(if type(err) == "table" then err.message else err))
	end)
end

-- Words put in a chat's message box for the person to read, change and send.
function M.draft(chat: string, text: string)
	route.open_session(chat)
	ui.after(50, function()
		local shared: any = require("@app/screens/chat/shared")
		local before = shared.peek_text_of(chat)
		shared.set_draft_of(chat, "text", if before == "" then text else `{before}\n\n{text}`)
	end)
end

-- ── Archiving ─────────────────────────────────────────────────────────────

local archiving = ui.state("worktrees_archiving", nil :: Target?)
local archive_open = ui.state("worktrees_archive_open", false)
local archive_choice = ui.state("worktrees_archive_choice", "keep")
local archive_always = ui.state("worktrees_archive_always", false)
local discard = ui.state("worktrees_discard", false)

local function changes_of(at: Target?): number
	return if at and at.row then at.row.changes else 0
end

-- On no branch, with commits only it has: the engine refuses to remove those,
-- forced or not. (It has the last word: they may be on a branch after all.)
local function adrift(at: Target?): number
	local row = at and at.row
	return if row and not row.missing and row.branch == "" then row.unpushed else 0
end
-- What else the engine won't remove it for, in its words: commits only its
-- submodule has, another checkout inside it.
local function kept(at: Target?): string?
	local row = at and at.row
	return if row and adrift(at) == 0 then row.kept else nil
end

-- A merge requests branch deletion. The engine tells us what survived.
local function remove(at: Target, forced: boolean, failed: ((why: string) -> ())?, merged: boolean?)
	local here = route.current:peek()
	local ids: { string }, opened = {}, nil :: string?
	for _, c in data.chats_in(at.project.device, at.path) do
		table.insert(ids, c.id)
		if here.name == "session" and c.id == here.session then
			opened = c.id
		end
	end
	data.call(at.project.device, "DeleteWorktree", {
		spaceId = at.project.id,
		repoPath = at.project.path,
		worktreePath = at.path,
		force = forced,
		deleteBranch = merged == true,
		archiveSessions = true,
	}, function(result: any)
		if opened then
			route.new_chat()
		end
		data.refresh(at.project.id)
		if #ids > 0 then
			-- Older engines never reported whether a merged branch survived.
			local branch = result and result.restoreBranch
			if branch == nil and not merged and at.row then
				branch = at.row.branch
			end
			M.archived_toast(ids, opened, s("archived_removed", { name = at.name }), at, branch)
		elseif not merged then
			ds.toast.show { title = s("removed", { name = at.name }), tone = "success" }
		end
	end, function(why: string)
		data.refresh(at.project.id)
		if failed then
			failed(why)
		else
			complain(s("couldnt_remove", { name = at.name }), why)
		end
	end)
end

-- Archives a chat. When it is the last open one in a worktree Zeron made, the
-- project says what becomes of that: asked, kept or removed. `plain` only
-- archives, which keeps it.
function M.archive(id: string, plain: () -> ())
	local c = chat_of(id)
	local at = data.checkout_of(c)
	if not c or not at or at.main or not data.supports(c.device) then
		plain()
		return
	end
	for _, other in data.chats_in(c.device, at.path) do
		if other.id ~= id then
			plain()
			return
		end
	end
	local p = at.project
	data.call(p.device, "GetWorktreeSettings", { spaceId = p.id }, function(snapshot: any)
		local wanted = (snapshot.defaults or {}).onLastArchive or "ask"
		if wanted == "keep" then
			plain()
			return
		end
		read(p, at.path, function(row: Row?)
			if not row or row.missing or not row.managed then
				plain()
				return
			end
			local to = target(p, at.path, row, id)
			if wanted == "remove" and row.changes == 0 then
				-- (Nobody was asked, so nothing may stand in its way: what
				-- can't be removed is kept.)
				remove(to, false, function(why: string)
					plain()
					ds.toast.show { title = s("archived_kept", { name = to.name }), body = why, tone = "warning", duration = 0 }
				end)
				return
			end
			ui.batch(function()
				archiving:set(to)
				-- (Keep, whatever the project's setting: this one has something
				-- to lose, so removing it is picked on purpose.)
				archive_choice:set("keep")
				archive_always:set(false)
				discard:set(false)
				archive_open:set(true)
			end)
		end)
	end, function()
		plain()
	end)
end

local function reopen_in_project(p: Project, chat: string)
	local function failed(err: any)
		complain(s("couldnt_move"), tostring(if type(err) == "table" then err.message else err))
	end
	data.ask(p, "status", { path = p.path }, function(row: Row)
		if not row.main or row.missing then
			failed(s("unread"))
			return
		end
		local branch = if row.branch ~= "" then row.branch else "HEAD"
		data.host.call("sessions.move", { id = chat, cwd = p.path, branch = branch }):after(function()
			sessions.unarchive(chat)
			M.open_chat(chat)
		end, failed)
	end, failed)
end

-- Said once chats are put away, with the way back. `opened`: the one that was
-- on screen, which comes back there. Put away one after another (a section's
-- Archive all), they are one toast's.
local just_archived: { ids: { string }, opened: string?, at: number } = { ids = {}, at = 0 }
function M.archived_toast(ids: { string }, opened: string?, title: string?, gone: Target?, branch: string?)
	if #ids == 0 then
		return
	end
	-- A removed checkout has its own recovery action. Never fold it into
	-- an unrelated group of chats whose folders still exist.
	if not title and os.clock() - just_archived.at < 1 then
		ids = table.move(ids, 1, #ids, #just_archived.ids + 1, table.clone(just_archived.ids))
		opened = opened or just_archived.opened
	end
	just_archived = if gone then { ids = {}, at = 0 } else { ids = ids, opened = opened, at = os.clock() }
	local one = chat_of(ids[1])
	local chat = opened
	if gone and not chat then
		chat = if gone.chat and table.find(ids, gone.chat) then gone.chat else ids[1]
	end
	local function undo()
		for _, id in ids do
			sessions.unarchive(id)
		end
		if chat then
			M.open_chat(chat)
		end
	end
	local in_project = gone ~= nil and (not branch or branch == "")
	ds.toast.show {
		title = title or (if #ids == 1 then s("archived_one", { title = title_of(one) }) else s("archived_some", { n = #ids })),
		key = "archived",
		tone = "success",
		action = { label = s(if in_project then "reopen_in_project" else "undo_archive"), run = function()
			if gone and in_project then
				reopen_in_project(gone.project, chat or ids[1])
			elseif gone and branch then
				M.restore(gone.project, gone.path, branch, undo)
			else
				undo()
			end
		end },
	}
end

local plain_archive: (id: string) -> () = sessions.archive
function M.archives_with(archive: (id: string) -> ())
	plain_archive = archive
end

local function text(words: Message | () -> string, ink: string?): Node
	return ui.text { words, literal = if type(words) == "function" then true else nil, w_full = true, wrap = true, text_size = "$font.size.md", line_height = "$font.line.md", color = ink or "$text.secondary" }
end

-- What a removal takes with it, and the tick that allows it.
local function losses(at: () -> Target?, asked: () -> boolean, open: State<boolean>): Node
	return ui.show(function(): boolean
		return asked() and changes_of(at()) > 0
	end, function(): Node
		return ui.column {
			w_full = true,
			gap = "$space.2",
			Banner.Callout {
				tone = "warning",
				title = function(): string
					return s("losing", { n = changes_of(at()) })
				end,
				body = function(): string
					local now = at()
					local files = if now and now.row and now.row.files then now.row.files else {}
					local shown = {}
					for i = 1, math.min(3, #files) do
						table.insert(shown, files[i])
					end
					local n = changes_of(now) - #shown
					return table.concat(shown, ", ") .. (if n > 0 then s("and_more", { n = n }) else "")
				end,
				action = { label = t("commit_instead"), on_click = function()
					local now = at()
					open:set(false)
					if now then
						M.commit(now.project, now.path, now.chat)
					end
				end },
			},
			ui.show(function(): boolean
				return adrift(at()) == 0
			end, Checkbox {
				value = discard,
				label = function(): string
					return s("discard", { n = changes_of(at()) })
				end,
			}),
		}
	end)
end

local function commits(at: () -> Target?, open: State<boolean>): Node
	local function finish(run: (p: Project, path: string, chat: string?) -> ()): () -> ()
		return function()
			local now = at()
			open:set(false)
			if now then
				run(now.project, now.path, now.chat)
			end
		end
	end
	local ways = ui.show(function(): boolean
		return adrift(at()) == 0
	end, ui.row {
		gap = "$space.2",
		ds.Button { t("merge_do_ask"), size = "sm", tone = "secondary", on_click = finish(function(p, path, chat)
			M.ask_merge(p, path, chat)
		end) },
		ui.show(function(): boolean
			local now = at()
			return now ~= nil and now.project.github ~= nil
		end, ds.Button { t("pull_request"), size = "sm", tone = "ghost", on_click = finish(function(p, path, chat)
			M.ask_pull_request(p, path, chat)
		end) }),
	})
	return ui.show(function(): boolean
		local now = at()
		return adrift(now) > 0 or (now ~= nil and now.row ~= nil and now.row.ahead > 0 and now.row.branch ~= "")
	end, ui.column { w_full = true, gap = "$space.2", text(function(): string
		local now = at()
		local row = now and now.row
		return if adrift(now) > 0 then s("adrift", { n = adrift(now) }) elseif row then s("not_in_base", { n = row.ahead, base = row.base, branch = row.branch }) else ""
	end), ways })
end

local function archive_dialog(): Node
	local function at(): Target?
		return archiving:get()
	end
	local function removing(): boolean
		return archive_choice:get() == "remove"
	end
	return ds.Dialog {
		open = archive_open,
		size = "md",
		icon = "archive-minimalistic",
		title = function(): string
			local now = at()
			return s("archive_title", { title = title_of(if now and now.chat then chat_of(now.chat) else nil) })
		end,
		confirm = {
			label = function(): string
				return s(if removing() then "archive_and_remove" else "archive_and_keep")
			end,
			disabled = function(): boolean
				return removing() and changes_of(at()) > 0 and not discard:get()
			end,
			on_click = function()
				local now = archiving:peek()
				if not now or not now.chat then
					return
				end
				local choice = archive_choice:peek()
				if archive_always:peek() then
					data.change_settings(now.project, { onLastArchive = choice }, function(why: string)
						complain(s("couldnt_save"), why)
					end)
				end
				if choice == "remove" then
					remove(now, discard:peek())
				else
					plain_archive(now.chat)
				end
			end,
		},
		text(function(): string
			local now = at()
			return if now then s("last_chat", { name = now.name }) else ""
		end),
		Radio {
			value = archive_choice,
			label = t("what_happens"),
			options = {
				{ value = "keep", label = t("keep"), description = t("keep_hint") },
				{ value = "remove", label = t("remove"), description = t("remove_hint") },
			},
		},
		losses(at, removing, archive_open),
		commits(at, archive_open),
		Checkbox {
			value = archive_always,
			label = function(): string
				local now = at()
				return s("always", { project = if now then now.project.name else "" })
			end,
		},
	}
end

-- ── Deleting chats ────────────────────────────────────────────────────────

-- The worktrees that go with the chats being deleted: those no other chat,
-- open or archived, uses. The dialog that deletes shows `delete_notes`, and
-- tells the engine `delete_choice`.
local deleting = ui.state("worktrees_deleting", {} :: { [string]: Target })
-- Those of chats on another device, which the engine here leaves alone.
local deleting_away = ui.state("worktrees_deleting_away", {} :: { [string]: { name: string, device: string } })
local delete_discard = ui.state("worktrees_delete_discard", false)

function M.deleting(ids: { string })
	deleting:set({})
	deleting_away:set({})
	delete_discard:set(false)
	local gone: { [string]: boolean } = {}
	for _, id in ids do
		gone[id] = true
	end
	local seen: { [string]: boolean } = {}
	for _, id in ids do
		local c = chat_of(id)
		local at = data.checkout_of(c)
		if not c or not at or at.main then
			continue
		end
		if c.device ~= sessions.here:peek() then
			for _, d in sessions.devices:peek() do
				if d.id == c.device then
					deleting_away:set_key(at.path, { name = at.name or "", device = d.name })
				end
			end
			continue
		end
		if not data.supports(c.device) then
			continue
		end
		local used = false
		for _, archived in { false, true } do
			for _, other in data.chats_in(c.device, at.path, archived) do
				used = used or not gone[other.id]
			end
		end
		if used or seen[at.path] then
			continue
		end
		seen[at.path] = true
		read(at.project, at.path, function(row: Row?)
			if row and row.managed and not row.missing then
				deleting:set_key(at.path, target(at.project, at.path, row, id))
			end
		end)
	end
end

-- What becomes of one: only a clean worktree goes with its chats unasked.
local function fate(at: Target): string
	return if adrift(at) > 0 then "adrift" elseif kept(at) then "kept" elseif changes_of(at) > 0 then "changes" else "clean"
end
-- Those of one fate: their names, their changes, and why they are kept (in
-- the names' order).
local function those(what: string): ({ string }, number, { string })
	local names, n, why = {}, 0, {}
	for _, at in deleting:get() do
		if fate(at) == what then
			table.insert(names, at.name)
			table.insert(why, kept(at) or "")
			n += changes_of(at)
		end
	end
	if what ~= "kept" then
		table.sort(names)
	end
	return names, n, why
end

function M.delete_choice(id: string): string?
	local at = data.checkout_of(chat_of(id))
	local known = if at then deleting:peek()[at.path] else nil
	if known and (adrift(known) > 0 or kept(known)) then
		return "keep"
	elseif known and changes_of(known) > 0 then
		return if delete_discard:peek() then "discard" else "keep"
	end
	return nil
end

function M.delete_notes(): Node
	return ui.column {
		w_full = true,
		gap = "$space.3",
		ui.show(function(): boolean
			return #those("clean") > 0
		end, text(function(): string
			local names = those("clean")
			return s("delete_removes", { n = #names, names = table.concat(names, ", ") })
		end)),
		ui.show(function(): boolean
			return #those("adrift") > 0
		end, function(): Node
			return Banner.Callout {
				tone = "warning",
				title = function(): string
					local names = those("adrift")
					return s("delete_adrift", { n = #names, names = table.concat(names, ", ") })
				end,
			}
		end),
		ui.show(function(): boolean
			return #those("kept") > 0
		end, function(): Node
			return Banner.Callout {
				tone = "warning",
				title = function(): string
					local names = those("kept")
					return s("delete_kept", { n = #names, names = table.concat(names, ", ") })
				end,
				body = function(): string
					local _, _, why = those("kept")
					return table.concat(why, "\n")
				end,
			}
		end),
		ui.show(function(): boolean
			return next(deleting_away:get()) ~= nil
		end, text(function(): string
			local by: { [string]: { string } } = {}
			for _, away in deleting_away:get() do
				by[away.device] = by[away.device] or {}
				table.insert(by[away.device], away.name)
			end
			local said = {}
			for device, names in by do
				table.sort(names)
				table.insert(said, s("delete_away", { n = #names, names = table.concat(names, ", "), device = device }))
			end
			table.sort(said)
			return table.concat(said, " ")
		end)),
		ui.show(function(): boolean
			return #those("changes") > 0
		end, function(): Node
			return ui.column {
				w_full = true,
				gap = "$space.2",
				Banner.Callout {
					tone = "warning",
					title = function(): string
						local names, n = those("changes")
						return s("delete_keeps", { n = n, names = table.concat(names, ", ") })
					end,
				},
				Checkbox {
					value = delete_discard,
					label = function(): string
						local _, n = those("changes")
						return s("delete_discard", { n = n })
					end,
					description = t("ignored_too"),
				},
			}
		end),
	}
end

-- ── Removing, by itself ───────────────────────────────────────────────────

local removing = ui.state("worktrees_removing", nil :: Target?)
local remove_open = ui.state("worktrees_remove_open", false)
function M.ask_remove(p: Project, path: string)
	read(p, path, function(row: Row?)
		ui.batch(function()
			removing:set(target(p, path, row))
			discard:set(false)
			remove_open:set(true)
		end)
	end)
end
local function remove_dialog(): Node
	local function at(): Target?
		return removing:get()
	end
	return ds.Dialog {
		open = remove_open,
		icon = "trash-bin-minimalistic",
		tone = "danger",
		title = function(): string
			local now = at()
			return s("remove_title", { name = if now then now.name else "" })
		end,
		confirm = {
			label = t("remove_do"),
			disabled = function(): boolean
				return changes_of(at()) > 0 and not discard:get()
			end,
			on_click = function()
				local now = removing:peek()
				if now then
					remove(now, discard:peek())
				end
			end,
		},
		text(function(): string
			local now = at()
			local n = if now then #data.chats_in(now.project.device, now.path) else 0
			return s("remove_body", { path = if now then now.path else "" }) .. (if n > 0 then ` {s("remove_chats", { n = n })}` else "")
		end),
		losses(at, function(): boolean
			return true
		end, remove_open),
		commits(at, remove_open),
	}
end

-- A missing one leaves the list. Its branch stays.
function M.forget(p: Project, path: string)
	data.call(p.device, "DeleteWorktree", { spaceId = p.id, repoPath = p.path, worktreePath = path, force = false, deleteBranch = false }, function()
		data.refresh(p.id)
	end, function(why: string)
		complain(s("couldnt_forget"), why)
	end)
end
function M.restore(p: Project, path: string, branch: string, done: (() -> ())?)
	-- (One toast: what came of it takes the place of the one that said so.)
	local key = `recreate:{path}`
	ds.toast.show { title = s("recreating", { name = data.folder(path) }), key = key, duration = 0 }
	data.ask(p, "restore", { path = path, branch = branch }, function()
		data.refresh(p.id)
		ds.toast.show { title = s("recreated", { name = data.folder(path) }), tone = "success", key = key }
		if done then
			done()
		end
	end, function(why: string)
		complain(s("couldnt_recreate", { name = data.folder(path) }), why, key)
	end)
end
function M.prepare(p: Project, path: string)
	data.call(p.device, "PrepareWorktree", { spaceId = p.id, checkoutPath = path }, function()
		data.refresh(p.id)
	end, function(why: string)
		data.refresh(p.id)
		complain(s("setup_failed", { name = data.folder(path) }), why)
	end)
	ui.after(300, function()
		data.refresh(p.id)
	end)
end

-- ── Finishing ─────────────────────────────────────────────────────────────

local finishing = ui.state("worktrees_finishing", nil :: Target?)
local merge_open = ui.state("worktrees_merge_open", false)
local merge_push = ui.state("worktrees_merge_push", false)
local merge_after = ui.state("worktrees_merge_after", "remove")
local pr_open = ui.state("worktrees_pr_open", false)
local pr_title = ui.state("worktrees_pr_title", "")
local pr_body = ui.state("worktrees_pr_body", "")
local pr_draft = ui.state("worktrees_pr_draft", false)
local busy = ui.state("worktrees_busy", false)
local problem = ui.state("worktrees_problem", "")
local conflict = ui.state("worktrees_conflict", nil :: { at: Target, base: string, files: { string } }?)
local conflict_open = ui.state("worktrees_conflict_open", false)

local function stopped(at: Target, answer: any)
	conflict:set({ at = at, base = answer.base, files = answer.files or {} })
	conflict_open:set(true)
	data.refresh(at.project.id)
end

local function newest_chat(p: Project, path: string): string?
	local c = data.chats_in(p.device, path)[1]
	return if c then c.id else nil
end

local function begin(p: Project, path: string, chat: string?, open: State<boolean>)
	read(p, path, function(row: Row?)
		ui.batch(function()
			finishing:set(target(p, path, row, chat or newest_chat(p, path)))
			problem:set("")
			busy:set(false)
			open:set(true)
		end)
	end)
end
function M.ask_merge(p: Project, path: string, chat: string?)
	merge_push:set(false)
	merge_after:set("remove")
	begin(p, path, chat, merge_open)
end
-- What the agent said of its work as it ended: a description to begin with.
-- Only of the chat on screen, whose messages are here.
function M.said_last(chat: string): string
	local store = require("@app/screens/chat/store")
	local open = store.session:peek()
	if not open or open.id ~= chat then
		return ""
	end
	for i = store.messages:len(), 1, -1 do
		local m = store.messages:at(i)
		if m.role == "assistant" then
			local words = if type(m.copy) == "string" and m.copy ~= "" then m.copy else m.text
			return if type(words) == "string" then string.sub(words, 1, 4000) else ""
		end
	end
	return ""
end
function M.ask_pull_request(p: Project, path: string, chat: string?)
	local c = if chat then chat_of(chat) else data.chats_in(p.device, path)[1]
	pr_title:set(if c and c.title ~= "" then title_of(c) else "")
	pr_body:set(if c then M.said_last(c.id) else "")
	pr_draft:set(false)
	begin(p, path, chat, pr_open)
end
function M.update(p: Project, path: string, chat: string?)
	data.ask(p, "update", { path = path }, function(answer: any)
		if answer.state == "conflicts" then
			stopped(target(p, path, nil, chat or newest_chat(p, path)), answer)
			return
		end
		data.refresh(p.id)
		ds.toast.show { title = s("updated", { name = data.folder(path), base = answer.base }), tone = "success" }
	end, function(why: string)
		complain(s("couldnt_update", { name = data.folder(path) }), why)
	end)
end
-- Asked first: what is resolved by now goes with the merge.
local aborting = ui.state("worktrees_aborting", nil :: Target?)
local abort_open = ui.state("worktrees_abort_open", false)
function M.abort(p: Project, path: string)
	ui.batch(function()
		aborting:set(target(p, path))
		abort_open:set(true)
	end)
end
local function abort_dialog(): Node
	local function name(): string
		local now = aborting:get()
		return if now then now.name else ""
	end
	return ds.Dialog {
		open = abort_open,
		icon = "danger-triangle",
		tone = "danger",
		title = function(): string
			return s("abort_title", { name = name() })
		end,
		confirm = {
			label = t("abort"),
			on_click = function()
				local now = aborting:peek()
				if not now then
					return
				end
				data.ask(now.project, "abort", { path = now.path }, function()
					data.refresh(now.project.id)
					ds.toast.show { title = s("aborted", { name = now.name }) }
				end, function(why: string)
					complain(s("couldnt_abort"), why)
				end)
			end,
		},
		text(function(): string
			return s("abort_body", { name = name() })
		end),
	}
end
function M.ask_agent(p: Project, path: string, files: { string }, base: string, asked: string?)
	local chat = asked or newest_chat(p, path)
	if chat then
		M.draft(chat, s("resolve_prompt", { base = base, files = table.concat(files, "\n- ") }))
	end
end

-- What stands in the way before anything starts, in words with a way out.
local function in_the_way(at: Target?): string?
	local row = if at then at.row else nil
	if not at or not row then
		return s("unread")
	elseif row.conflicts > 0 then
		return s("in_conflict")
	elseif row.changes > 0 then
		return s("commit_first", { n = row.changes, name = at.name })
	elseif row.ahead == 0 then
		return s("nothing_new", { base = row.base })
	elseif pr_open:get() and not row.head then
		return s("outdated")
	elseif pr_open:get() and not row.repository then
		return s("unread")
	end
	for _, c in data.chats_in(at.project.device, at.path) do
		if c.status == "working" or c.status == "waiting" then
			return s("agent_working")
		end
	end
	return nil
end

local function steps(lines: { () -> string }): Node
	local rows = {}
	for i, line in lines do
		table.insert(rows, ui.row {
			w_full = true,
			gap = "$space.2",
			items = "start",
			ui.text { `{i}`, w = 16, shrink = 0, literal = true, tabular = true, text_size = "$font.size.md", line_height = "$font.line.md", color = "$text.tertiary" },
			ui.text { line, literal = true, grow = 1, min_w = 0, wrap = true, text_size = "$font.size.md", line_height = "$font.line.md", color = "$text.secondary" },
		})
	end
	return ui.column { w_full = true, gap = "$space.1", table.unpack(rows) }
end

-- The way out of what stands in the way: the changes to commit, here or in
-- the main checkout, or the chat that is at work.
local function way_out(): (string?, (() -> ())?)
	local at = finishing:get()
	local row = if at then at.row else nil
	if not at or not row then
		return nil, nil
	elseif problem:get() ~= "" then
		local main = data.row(at.project.id, at.project.path)
		if main and main.changes > 0 then
			return "open_main", function()
				M.commit(at.project, at.project.path)
			end
		end
	elseif row.conflicts > 0 or row.changes > 0 then
		return "commit", function()
			M.commit(at.project, at.path, at.chat)
		end
	end
	for _, c in data.chats_in(at.project.device, at.path) do
		if c.status == "working" or c.status == "waiting" then
			return "open_it", function()
				M.open_chat(c.id)
			end
		end
	end
	return nil, nil
end
local function blocked(open: State<boolean>): Node
	return ui.presence(function(): string
		if problem:get() == "" and in_the_way(finishing:get()) == nil then
			return ""
		end
		return (way_out()) or "stuck"
	end, function(key: string): Node
		if key == "" then
			return ui.div {}
		end
		return Banner.Callout {
			tone = "warning",
			title = function(): string
				return if problem:get() ~= "" then problem:get() else in_the_way(finishing:get()) or ""
			end,
			action = if key ~= "stuck"
				then { label = t(key), on_click = function()
					local _, run = way_out()
					open:set(false)
					if run then
						run()
					end
				end }
				else nil,
		}
	end, { w_full = true })
end

local function merge_dialog(): Node
	local function at(): Target?
		return finishing:get()
	end
	local function base(): string
		local now = at()
		return if now and now.row then now.row.base else ""
	end
	local function name(): string
		local now = at()
		return if now then now.name else ""
	end
	return ds.Dialog {
		open = merge_open,
		size = "md",
		icon = "git-merge",
		title = function(): string
			return s("merge_title", { name = name(), base = base() })
		end,
		hold = function(): boolean
			return busy:peek()
		end,
		confirm = {
			label = t("merge_do"),
			keep_open = true,
			busy = function(): boolean
				return busy:get()
			end,
			disabled = function(): boolean
				return in_the_way(at()) ~= nil
			end,
			on_click = function()
				local now = finishing:peek()
				if not now then
					return
				end
				busy:set(true)
				problem:set("")
				data.ask(now.project, "merge", { path = now.path, push = merge_push:peek() }, function(answer: any)
					busy:set(false)
					merge_open:set(false)
					if answer.state == "conflicts" then
						stopped(now, answer)
						return
					end
					data.refresh(now.project.id)
					ds.toast.show {
						title = s(if answer.pushed then "merged_pushed" else "merged", { name = now.name, base = answer.base }),
						body = if answer.pushError then s("not_pushed", { why = answer.pushError }) else nil,
						tone = if answer.pushError then "warning" else "success",
					}
					if merge_after:peek() == "remove" then
						remove(now, false, nil, true)
					end
				end, function(why: string)
					busy:set(false)
					problem:set(why)
					data.refresh(now.project.id)
				end)
			end,
		},
		steps {
			function(): string
				return s("merge_step_update", { name = name(), base = base() })
			end,
			function(): string
				return s("merge_step_forward", { base = base() })
			end,
		},
		Checkbox {
			value = merge_push,
			label = function(): string
				return s("merge_push", { base = base() })
			end,
		},
		Radio {
			value = merge_after,
			label = t("afterwards"),
			options = {
				{ value = "remove", label = t("after_remove"), description = t("after_remove_hint") },
				{ value = "keep", label = t("after_keep") },
			},
		},
		blocked(merge_open),
	}
end

local function pr_dialog(): Node
	return ds.Dialog {
		open = pr_open,
		size = "md",
		icon = "pull-request",
		title = t("pr_title"),
		hold = function(): boolean
			return busy:peek()
		end,
		confirm = {
			label = t("pr_do"),
			keep_open = true,
			busy = function(): boolean
				return busy:get()
			end,
			disabled = function(): boolean
				return in_the_way(finishing:get()) ~= nil or not string.find(pr_title:get(), "%S")
			end,
			on_click = function()
				local now = finishing:peek()
				local row = now and now.row
				if not now or not row or not row.head or not row.repository then
					return
				end
				busy:set(true)
				problem:set("")
				data.ask(now.project, "pullRequest", {
					path = now.path,
					expected = { branch = row.branch, head = row.head, base = row.base, repository = row.repository },
					title = pr_title:peek(), body = pr_body:peek(), draft = pr_draft:peek(),
				}, function(answer: any)
					busy:set(false)
					pr_open:set(false)
					data.refresh(now.project.id)
					ds.toast.show {
						title = s("pr_opened"),
						body = answer.url,
						tone = "success",
						action = {
							label = s("open"),
							run = function()
								ui.invoke("open_url", answer.url)
							end,
						},
					}
				end, function(why: string)
					busy:set(false)
					problem:set(why)
					data.refresh(now.project.id)
				end)
			end,
		},
		text(function(): string
			local now = finishing:get()
			local row = now and now.row
			return if now and row
				then s("pr_body", { n = row.ahead, branch = row.branch, base = row.base, repo = row.repository or now.project.github or "GitHub" })
				else ""
		end),
		TextField { value = pr_title, label = t("pr_name"), w_full = true, autofocus = true },
		require("@ds/text_area") { value = pr_body, label = t("pr_description"), rows = 4, w_full = true },
		Checkbox { value = pr_draft, label = t("pr_draft") },
		blocked(pr_open),
	}
end

local function conflict_dialog(): Node
	return ds.Dialog {
		open = conflict_open,
		size = "lg",
		icon = "danger-triangle",
		title = function(): string
			local c = conflict:get()
			return if c then s("conflict_title", { n = #c.files }) else ""
		end,
		cancel = t("conflict_later"),
		aside = {
			label = t("abort"),
			on_click = function()
				local c = conflict:peek()
				if c then
					M.abort(c.at.project, c.at.path)
				end
			end,
		},
		confirm = {
			label = t("ask_agent"),
			disabled = function(): boolean
				local c = conflict:get()
				return c == nil or c.at.chat == nil
			end,
			on_click = function()
				local c = conflict:peek()
				if c then
					M.ask_agent(c.at.project, c.at.path, c.files, c.base, c.at.chat)
				end
			end,
		},
		text(function(): string
			local c = conflict:get()
			return if c then s("conflict_body", { name = c.at.name, base = c.base }) else ""
		end),
		ui.text {
			function(): string
				local c = conflict:get()
				return if c then table.concat(c.files, "\n") else ""
			end,
			literal = true,
			w_full = true,
			wrap = true,
			font = "$font.mono",
			text_size = "$font.size.sm",
			line_height = "$font.line.sm",
			color = "$text.primary",
		},
	}
end

-- ── Moving a chat ─────────────────────────────────────────────────────────

local function move(chat: string, path: string, branch: string?, name: string, key: string?)
	ui.call("sessions.move", { id = chat, cwd = path, branch = branch }):after(function()
		ds.toast.show { title = s("moved", { name = name }), body = s("moved_hint"), tone = "success", key = key }
	end, function(err: any)
		complain(s("couldnt_move"), tostring(if type(err) == "table" then err.message else err), key)
	end)
end

local function move_entries(p: Project, path: string, chat: string): { any }
	local out: { any } = {}
	local list = data.list(p.id)
	for _, row in if list then list.rows else {} do
		if row.path ~= path and not row.missing then
			local name = if row.main then ui.t("ds.where.main"):get() else row.name
			table.insert(out, {
				label = `{name} · {row.branch}`,
				icon = if row.main then "folder" else "worktree",
				on_select = function()
					move(chat, row.path, row.branch, name)
				end,
			})
		end
	end
	table.insert(out, { separator = true })
	table.insert(out, {
		label = s("move_new"),
		icon = "plus",
		on_select = function()
			local branch = (data.row(p.id, path) or {} :: any).branch
			local key = `move:{chat}`
			ds.toast.show { title = s("creating"), key = key, duration = 0 }
			data.call(p.device, "CreateWorktree", { spaceId = p.id, repoPath = p.path, branch = branch or "HEAD" }, function(made: any)
				data.refresh(p.id)
				move(chat, made.path, made.branch, made.name, key)
			end, function(why: string)
				complain(s("couldnt_create_worktree"), why, key)
			end)
		end,
	})
	table.insert(out, { heading = s("move_note") })
	return out
end

-- ── The menu every checkout has ───────────────────────────────────────────

-- `chat`: whose menu it is, in its header. Reads what is known already; the
-- header refreshes the list as it opens.
function M.menu(p: Project, path: string, chat: string?): { any }
	local row = data.row(p.id, path)
	local main = path == p.path
	local out: { any } = {}
	local function add(entry: any)
		table.insert(out, entry)
	end
	local function item(key: string, icon: string, run: () -> (), more: { [string]: any }?)
		local entry: { [string]: any } = more or {}
		entry.label, entry.icon, entry.on_select = s(key, entry.args), icon, run
		entry.args = nil
		add(entry)
	end
	-- (Read again for the next look at it: a folder may have gone since.)
	ui.after(0, function()
		data.look(p, path)
	end)
	if row then
		local at = if row.main then ui.t("ds.where.main"):get() else row.name
		-- (The chat hears of a branch's new name before the list is read again.)
		local own = if chat then chat_of(chat) else nil
		local branch = if own and own.cwd == path and (own.branch or "") ~= "" then own.branch else row.branch
		add { heading = if branch ~= "" then `{at} · {branch}` else at }
		if not row.main and not row.missing and not row.error and row.branch ~= "" then
			add { heading = s("against_base", { ahead = row.ahead, behind = row.behind, base = row.base }) }
		end
	end
	local chats = data.chats_in(p.device, path)
	if #chats > 0 and (chat == nil or #chats > 1) then
		add { heading = s("chats_here", { n = #chats }) }
		for i = 1, math.min(6, #chats) do
			local c = chats[i]
			add {
				label = title_of(c),
				icon = "chat-round-line",
				checked = if chat then function(): boolean
					return c.id == chat
				end else nil,
				on_select = function()
					M.open_chat(c.id)
				end,
			}
		end
		add { separator = true }
	end
	if row and row.missing then
		if row.branch ~= "" then
			item("recreate", "refresh", function()
				M.restore(p, path, row.branch)
			end)
		end
		if chat then
			add { label = s("move_to"), icon = "alt-arrow-right", submenu = move_entries(p, path, chat) }
		end
		if not row.removed then
			item("forget", "trash-bin-minimalistic", function()
				M.forget(p, path)
			end)
		end
		return out
	end
	item("new_chat_here", "plus", function()
		M.new_chat(p, path, row and row.branch)
	end)
	if chat then
		item("side_chat_here", "side-chat", function()
			require("@app/screens/chat/lanes").new_side_chat(chat)
		end)
	end
	local panel: any = require("@app/screens/panel")
	if panel.open_dock and (chat or #chats > 0) then
		item("terminal_here", "terminal", function()
			in_checkout(p, path, chat, function(c: any)
				panel.open_dock(c)
			end)
		end)
	end
	item("copy_path", "copy", function()
		ui.clipboard.write(path)
		ds.toast.show { title = s("path_copied"), tone = "success" }
	end)
	if not data.supports(p.device) then
		return out
	end
	if chat then
		local working = false
		for _, c in chats do
			working = working or (c.id == chat and (c.status == "working" or c.status == "waiting"))
		end
		add { label = s("move_to"), icon = "alt-arrow-right", disabled = if working then s("move_working") else nil, submenu = move_entries(p, path, chat) }
	end
	if chat then
		local list = data.list(p.id)
		item(if list and #list.rows > 0 then "all_n" else "all", "worktree", function()
			M.show(route.session:peek(), p.id)
		end, { args = { n = if list then #list.rows else 0 } })
	end
	if main then
		return out
	end
	add { separator = true }
	if row and row.conflicts > 0 then
		item("ask_agent", "chat-round-line", function()
			read(p, path, function(now: Row?)
				M.ask_agent(p, path, if now and now.files then now.files else {}, row.base, chat)
			end)
		end, { disabled = #chats == 0 })
		item("abort", "close", function()
			M.abort(p, path)
		end)
	else
		local base = if row then row.base else ""
		item("update_from", "refresh", function()
			M.update(p, path, chat)
		end, { args = { base = base } })
		item("merge_into", "git-merge", function()
			M.ask_merge(p, path, chat)
		end, { args = { base = base } })
		if p.github then
			item("pull_request", "pull-request", function()
				M.ask_pull_request(p, path, chat)
			end)
		end
	end
	add { separator = true }
	item("prepare", "refresh", function()
		M.prepare(p, path)
	end)
	item("settings", "settings", function()
		route.settings(`project:{p.id}`)
	end)
	item("remove_entry", "trash-bin-minimalistic", function()
		M.ask_remove(p, path)
	end, { danger = true })
	return out
end

-- One of each in a window, mounted by the shell.
function M.Dialogs(): Node
	return ui.div { overview_dialog(), archive_dialog(), remove_dialog(), merge_dialog(), pr_dialog(), conflict_dialog(), abort_dialog() }
end

-- By name, for the open chat.
local function for_open(run: (p: Project, path: string, chat: string) -> ()): () -> ()
	return function()
		local c = route.session:peek()
		local at = data.checkout_of(c)
		if c and at and not at.main and data.supports(c.device) then
			run(at.project, at.path, c.id)
		else
			ds.toast.show { title = s("needs_worktree") }
		end
	end
end
function M.commands()
	-- (Once: the shell can be evaluated again in the same window.)
	pcall(ui.command, { id = "worktrees.show", title = s("command_show"), run = function()
		M.show(route.session:peek())
	end })
	pcall(ui.command, { id = "worktrees.merge", title = s("command_merge"), run = for_open(M.ask_merge) })
	pcall(ui.command, { id = "worktrees.pull_request", title = s("command_pr"), run = for_open(M.ask_pull_request) })
	pcall(ui.command, { id = "worktrees.remove", title = s("command_remove"), run = for_open(function(p, path)
		M.ask_remove(p, path)
	end) })
end

return M
