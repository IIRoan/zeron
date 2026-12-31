-- The worktree screens over an engine that answers from a table.
ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local data = require("@app/screens/worktrees/data")
local actions = require("@app/screens/worktrees/actions")
local pane = require("@app/screens/worktrees/pane")
local setup = require("@app/screens/worktrees/setup")
local sessions: any = require("@account/sessions")

local calls = ui.state("calls", {} :: { string })
local function note(text: string)
	local all = table.clone(calls:peek())
	table.insert(all, text)
	calls:set(all)
end

local now = os.time()
local function chat(id: string, title: string, cwd: string, status: string?): any
	return { id = id, title = title, project = "atlas", device = "here", cwd = cwd, branch = "b", status = status, updated = now - 120, created = now }
end
local away = chat("c9", "Tide tables", "/trees/warm-harbour", "working")
away.project, away.device = "harbour", "box"
ui.shared("sessions", {}):set {
	state = "ready",
	here = "here",
	devices = { { id = "here", name = "Workstation", platform = "linux", here = true }, { id = "box", name = "Build box", platform = "linux", here = false, online = true } },
	projects = {
		{ id = "atlas", name = "Atlas", device = "here", path = "/work/atlas", git = true, github = "acme/atlas" },
		{ id = "harbour", name = "Harbour", device = "box", path = "/work/harbour", git = true },
	},
	chats = { chat("c1", "Rate limit uploads", "/trees/keen-falcon"), chat("c2", "Passkeys", "/trees/cobalt-lynx"), chat("c3", "Side question", "/trees/cobalt-lynx"), away },
	archived = { chat("c7", "Old uploads", "/trees/warm-aspen"), chat("c8", "Old drafts", "/trees/quiet-otter") },
	places = { pinned = {}, sections = {} },
	places_ready = true,
}

local function row(path: string, more: { [string]: any }?): any
	local out: { [string]: any } = {
		path = path, name = string.match(path, "[^/]+$"), branch = `zeron/{string.match(path, "[^/]+$")}`, main = false, managed = true, missing = false,
		state = { phase = "ready" }, base = "main", ahead = 0, behind = 0, upstreamAhead = 0, upstreamBehind = 0, changes = 0, conflicts = 0, unpushed = 0, merged = false,
		committedAt = now - 20 * 86400,
	}
	for k, v in more or {} do
		out[k] = v
	end
	return out
end
local rows = ui.state("rows", {
	row("/work/atlas", { main = true, managed = false, branch = "main" }),
	row("/trees/keen-falcon", { ahead = 2, unpushed = 2, changes = 4, files = { "a.ts", "b.ts", "c.ts", "d.ts" } }),
	row("/trees/cobalt-lynx", { ahead = 1, behind = 3 }),
	row("/trees/warm-aspen", { merged = true }),
	row("/trees/bold-delta", { missing = true }),
	row("/trees/quiet-otter", { changes = 1 }),
	row("/trees/still-heron", { ahead = 1, unpushed = 1 }),
})
local defaults = ui.state("defaults", {} :: { [string]: any })
local snapshot = ui.state("snapshot", { worktrees = {}, databases = {}, settings = {} } :: any)
local restore_branch = ui.state("restore_branch", "")
local merge_answer = ui.state("merge_answer", { state = "merged", base = "main", pushed = false, commits = 2 } :: any)
local refuses = ui.state("refuses", "")
-- How long the engine takes to list the checkouts.
local list_ms = ui.state("list_ms", 0)

data.host.call = function(name: string, arg: any): any
	if name == "sessions.move" then
		note(`move:{arg.id}:{arg.cwd}:{arg.branch}`)
		return { after = function(_: any, ok: () -> ()) ok() end }
	end
	local p, method = arg.params, arg.method
	local what = if method == "ProjectWorktrees" then p.op else method
	if what ~= "list" and what ~= "size" and what ~= "status" and what ~= "GetWorktreeSettings" and what ~= "GetWorktreeSetupLog" and what ~= "GetProjectTerminals" then
		note(`{what}:{p.path or p.worktreePath or p.checkoutPath or ""}:{if p.force ~= nil then `force={p.force}` else ""}:{if p.archiveSessions ~= nil then `chats={p.archiveSessions}` else ""}`)
	end
	local answer: any, err: string? = {}, nil
	if refuses:peek() == what or refuses:peek() == "all" then
		err = if refuses:peek() == "all" then "outdated" else `{what} was refused`
	elseif what == "list" then
		answer = if p.spaceId == "atlas" then rows:peek() else { row("/work/harbour", { main = true, managed = false, branch = "main" }), row("/trees/warm-harbour") }
	elseif what == "status" then
		for _, r in rows:peek() do
			if r.path == p.path then
				answer = r
			end
		end
	elseif what == "size" then
		answer = 12000000
	elseif what == "GetWorktreeSettings" then
		answer = table.clone(snapshot:peek())
		answer.defaults = defaults:peek()
	elseif what == "resolveSetup" then
		note(`decide:{p.chatId}:{p.attempt}:{p.choice}`)
	elseif what == "SaveWorktreeSettings" then
		note(`require:{p.spaceId}:{p.changes.requireSuccessfulSetup}`)
		defaults:set(p.changes)
	elseif what == "GetWorktreeSetupLog" then
		answer = "one\ntwo\nthree\nfour\nfive\n\27[1;36msix\27[0m\n\27]0;title\7\27[32mseven\27[39m 10%\r\27[2K\27[32mseven\27[39m 100%\r\n"
	elseif what == "GetProjectTerminals" then
		-- (A database is the project's: it says nothing of a checkout.)
		local runs: { any } = { { serviceId = "db", status = "failed" } }
		if p.checkoutPath == "/trees/keen-falcon" then
			table.insert(runs, { serviceId = "web", status = "running" })
			table.insert(runs, { serviceId = "worker", status = "failed" })
		elseif p.checkoutPath == "/trees/cobalt-lynx" then
			table.insert(runs, { serviceId = "web", status = "running" })
		end
		answer = { config = { services = { { id = "web" }, { id = "worker" }, { id = "db", setupPrerequisite = {} } } }, runs = runs }
	elseif what == "merge" then
		answer = merge_answer:peek()
	elseif what == "pullRequest" then
		local expected = p.expected
		note(`confirmed:{expected.branch}:{expected.head}:{expected.base}:{expected.repository}`)
		answer = { state = "pullRequest", url = "https://github.com/acme/atlas/pull/1" }
	elseif what == "restore" then
		note(`restore-branch:{p.branch}`)
	elseif what == "DeleteWorktree" then
		answer = { ok = true, restoreBranch = restore_branch:peek() }
		local left = {}
		for _, r in rows:peek() do
			if r.path ~= p.worktreePath then
				table.insert(left, r)
			end
		end
		rows:set(left)
	end
	return {
		after = function(_: any, ok: (any) -> (), bad: (any) -> ())
			ui.after(if what == "list" then list_ms:peek() else 0, function()
				if err then
					bad({ message = err })
				else
					ok(answer)
				end
			end)
		end,
	}
end
sessions.delete = function(id: string, worktree: string?): any
	note(`delete:{id}:{worktree or "none"}`)
	return nil
end
sessions.unarchive = function(id: string)
	note(`back:{id}`)
end
actions.archives_with(function(id: string)
	note(`archive:{id}`)
end)
local function by_archive(id: string): () -> ()
	return function()
		actions.archive(id, function()
			note(`archive:{id}`)
		end)
	end
end
ui.command { id = "archive_c1", title = "a", run = by_archive("c1") }
ui.command { id = "archive_c2", title = "b", run = by_archive("c2") }
local delete_open = ui.state("delete_open", false)
ui.command { id = "delete_c1", title = "c", run = function()
	actions.deleting({ "c1" })
	delete_open:set(true)
end }
ui.command { id = "delete_c9", title = "h", run = function()
	actions.deleting({ "c9" })
	delete_open:set(true)
end }
-- c2 at work, and with it c3 or a side chat of its own.
ui.command { id = "work_together", title = "i", run = function()
	local all = ui.shared("sessions", {})
	local now_all = table.clone(all:peek() :: any)
	local chats = table.clone(now_all.chats)
	local function status(i: number, what: string?, side: number)
		chats[i] = table.clone(chats[i])
		chats[i].status, chats[i].working_side_chats = what, side
	end
	local function say()
		now_all.chats = chats
		all:set(now_all)
		note(data.shared_work(data.chat("c2")) or "alone")
	end
	status(2, "working", 0)
	say()
	chats, now_all = table.clone(chats), table.clone(now_all)
	status(3, "working", 0)
	say()
	chats, now_all = table.clone(chats), table.clone(now_all)
	status(3, nil, 0)
	status(2, "working", 1)
	say()
	note(data.where_line(data.chat("c2")) or "")
	note(data.place_name(data.chat("c2")) or "")
end }
ui.command { id = "homeless", title = "l", run = function()
	local none = data.homeless(data.chat("c1"))
	note(`homeless:{if none then `{none.name}:{none.branch}` else "none"}`)
end }
ui.command { id = "look", title = "m", run = function()
	data.look(data.project("atlas") :: any, "/trees/keen-falcon")
end }
require("@app/screens/panel").open_plugin_tab = function(c: any, tab: any)
	note(`tab:{c.id}:{tab.kind}`)
end
ui.command { id = "standing", title = "p", run = function()
	local c = table.clone(data.chat("c1") :: any)
	note(`standing:{data.standing(c) or "none"}`)
	c.unplaced = "The branch loose exists already."
	note(`unplaced:{data.standing(c) or "none"}`)
end }
ui.command { id = "show_no_chat", title = "o", run = function()
	actions.show(nil, "atlas")
end }
ui.command { id = "menu_c1", title = "n", run = function()
	for _, entry in actions.menu(data.project("atlas") :: any, "/trees/keen-falcon", "c1") do
		note(`menu:{entry.label or entry.heading or ""}`)
	end
end }
ui.command { id = "put_away", title = "j", run = function()
	actions.archived_toast({ "c1" }, nil)
	actions.archived_toast({ "c2" }, nil)
end }
ui.command { id = "delete_choice", title = "d", run = function()
	note(`choice:{actions.delete_choice("c1") or "none"}`)
end }
ui.command { id = "remove_heron", title = "q", run = function()
	actions.ask_remove(data.project("atlas") :: any, "/trees/still-heron")
end }
ui.command { id = "merge_c1", title = "e", run = function()
	actions.open_chat = function(id: string)
		note(`open:{id}`)
	end
	actions.ask_merge(data.project("atlas") :: any, "/trees/cobalt-lynx", "c2")
end }
ui.command { id = "pr_c2", title = "pr", run = function()
	actions.ask_pull_request(data.project("atlas") :: any, "/trees/cobalt-lynx", "c2")
end }
ui.command { id = "merge_dirty", title = "f", run = function()
	actions.ask_merge(data.project("atlas") :: any, "/trees/keen-falcon", "c1")
end }
local store: any = require("@app/screens/chat/store")
store.interrupt = function(id: string)
	note(`interrupt:{id}`)
end
ui.command { id = "answered", title = "k", run = function()
	store.messages:set({ { id = "m1", role = "user", text = "Go" }, { id = "a1", role = "assistant", text = "Done" } })
end }
ui.command { id = "send", title = "g", run = function()
	store.messages:set({ { id = "m1", role = "user", text = "Go", waiting = "sending" } })
	setup.waiting({ id = "c1", project = "atlas", device = "here", cwd = "/trees/keen-falcon" }, "m1")
end }

return ui.row {
	w_full = true,
	h_full = true,
	bg = "$zeron.sheet",
	ui.column {
		w = 700,
		h_full = true,
		ui.show(ui.state("show_pane", false), function(): Node
			return pane.Tab { data = { project = "atlas" } }
		end),
		ui.show(ui.state("show_settings", false), function(): Node
			return require("@app/screens/worktrees/settings") { project = "atlas" }
		end),
		ui.show(ui.state("show_archived", false), function(): Node
			return require("@app/screens/settings/archived").view()
		end),
	},
	ui.column {
		w = 460,
		setup.under(function(): string?
			return "c1"
		end)("m1"),
		ui.show(delete_open, function(): Node
			return actions.delete_notes()
		end),
	},
	actions.Dialogs(),
	ds.toast.Host {},
}
