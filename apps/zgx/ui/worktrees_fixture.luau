-- The worktree screens over an engine that answers from a table.
ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local data = require("@app/screens/worktrees/data")
local actions = require("@app/screens/worktrees/actions")
local pane = require("@app/screens/worktrees/pane")
local setup = require("@app/screens/worktrees/setup")
local route = require("@app/screens/shell/route")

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
ui.shared("sessions", {}):set {
	state = "ready",
	here = "here",
	devices = { { id = "here", name = "Workstation", platform = "linux", here = true } },
	projects = { { id = "atlas", name = "Atlas", device = "here", path = "/work/atlas", git = true, github = "acme/atlas" } },
	chats = { chat("c1", "Rate limit uploads", "/trees/keen-falcon"), chat("c2", "Passkeys", "/trees/cobalt-lynx"), chat("c3", "Side question", "/trees/cobalt-lynx") },
	archived = {},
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
local merge_answer = ui.state("merge_answer", { state = "merged", base = "main", pushed = false, commits = 2 } :: any)
local refuses = ui.state("refuses", "")

data.host.call = function(name: string, arg: any): any
	local p, method = arg.params, arg.method
	local what = if method == "ProjectWorktrees" then p.op else method
	if what ~= "list" and what ~= "size" and what ~= "status" and what ~= "GetWorktreeSettings" and what ~= "GetWorktreeSetupLog" then
		note(`{what}:{p.path or p.worktreePath or p.checkoutPath or ""}:{if p.force ~= nil then `force={p.force}` else ""}:{if p.archiveSessions ~= nil then `chats={p.archiveSessions}` else ""}`)
	end
	local answer: any, err: string? = {}, nil
	if refuses:peek() == what or refuses:peek() == "all" then
		err = if refuses:peek() == "all" then "outdated" else `{what} was refused`
	elseif what == "list" then
		answer = rows:peek()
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
	elseif what == "GetWorktreeSetupLog" then
		answer = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"
	elseif what == "merge" then
		answer = merge_answer:peek()
	end
	return {
		after = function(_: any, ok: (any) -> (), bad: (any) -> ())
			ui.after(0, function()
				if err then
					bad({ message = err })
				else
					ok(answer)
				end
			end)
		end,
	}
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
ui.command { id = "delete_choice", title = "d", run = function()
	note(`choice:{actions.delete_choice("c1") or "none"}`)
end }
ui.command { id = "merge_c1", title = "e", run = function()
	actions.ask_merge(data.project("atlas") :: any, "/trees/cobalt-lynx", "c2")
end }
ui.command { id = "merge_dirty", title = "f", run = function()
	actions.ask_merge(data.project("atlas") :: any, "/trees/keen-falcon", "c1")
end }
ui.command { id = "send", title = "g", run = function()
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
}
