-- The working tree's view as it ships, with the checkout answered here.
-- `ui.state("working.case")`: "changes", "many", "clean", "error", "incomplete" or "unread".
require("@ds").setup()
ui.shared("plugin.zeron-git.locales", { en = require("./catalog") })
local zeron = require("./fork_sdk")(require("./zeron")("zeron-git"), "zeron-git")
local case = ui.state("working.case", "changes")
local asked = ui.state("working.asked", {} :: { [string]: number })
local function count(name: string)
    local next = table.clone(asked:peek()); next[name] = (next[name] or 0) + 1; asked:set(next)
end
local function done(value: any): any
    return { after = function(self: any, good: any) if good then good(value) end; return self end }
end
local function failed(why: string): any
    return { after = function(self: any, _good: any, bad: any) if bad then bad({ message = why }) end; return self end }
end
local kept = {}
zeron.store = function(key: string, default: any): any
    kept[key] = kept[key] or ui.state(`working.store.{key}`, default); return kept[key]
end
local session = { id = "chat", cwd = "/trees/keen-falcon", device = "local", project = "p" }
zeron.sessions = function(): any return { chat = session } end
zeron.context_of = function(kind: string): any return if kind == "project" then { id = "p", path = "/atlas" } else session end
zeron.window = function(): any return { shown = true, active = true } end
zeron.composed = function(): any return {} end
zeron.slot = function(): Node return ui.div {} end
local git = { head = "abc1234", branch = "fix/sync", upstream = "origin/fix/sync", ahead = 2, behind = 1 }
zeron.service = function(): any
    return {
        on = function() end,
        call = function(_self: any, method: string): any
            count(method)
            if method == "status" then
                return done({ oid = git.head, branch = git.branch, upstream = git.upstream, ahead = 2, behind = 1, tree = "t", index = "i", changes = 6 })
            end
            return done({ text = "", files = {} })
        end,
    }
end
local function file(path: string, index: string, worktree: string): any return { path = path, index = index, worktree = worktree } end
local function repositories(): { any }
    local which = case:peek()
    local files = {}
    if which == "many" then
        for i = 1, 380 do table.insert(files, file(string.format("src/module_%03d/file_%03d.ts", i // 10, i), "unchanged", "modified")) end
    elseif which == "partial" then
        files = { file("partial.ts", "modified", "modified"), file("other.ts", "added", "unchanged") }
    elseif which ~= "clean" then
        files = {
            file("src/sync/queue.ts", "modified", "unchanged"), file("src/sync/offline.ts", "added", "unchanged"),
            file("README.md", "unchanged", "modified"), file("src/sync/socket.ts", "unchanged", "modified"),
            file("src/legacy/poll.ts", "unchanged", "deleted"), file("notes/retry plan.md", "untracked", "untracked"),
        }
    end
    return { { path = "", name = "atlas", complete = which ~= "incomplete", files = files, submodules = {}, git = git } }
end
zeron.workbench = function(method: string, _context: any, params: any): any
    count(method)
    if method == "GetCheckoutChanges" and case:peek() == "unread" then return failed("fatal: index file corrupt")
    elseif method == "GetCheckoutChanges" then return done({ repositories = repositories() })
    elseif method == "PreviewCheckoutDiscard" then
        return done({ paths = params.paths, fileCount = #params.paths, includeStaged = params.includeStaged })
    elseif method == "SetCheckoutStaged" then
        assert(not params.staged and #params.paths == 1 and params.paths[1] == "partial.ts")
        local repos = repositories()
        repos[1].files[1].index = "unchanged"
        return done({ repositories = repos })
    elseif method == "GetCheckoutGitDetails" then return done({ state = git, remotes = { "origin" }, publishRemote = "origin", incoming = {}, outgoing = {}, recent = {} })
    elseif method == "GetCheckoutChangeDiff" then
        return done({ checksum = "1", patch = "@@ -10,4 +10,6 @@ export class Queue {\n   private items: Edit[] = [];\n-  push(edit: Edit) {\n-    this.items.push(edit);\n+  push(edit: Edit): number {\n+    // Kept while offline: sent once the socket is back.\n+    this.items.push(edit);\n+    return this.items.length;\n   }\n" })
    end
    return done({})
end
-- Hold successive reads of the second staged row, including a return to
-- the same path and revision before its first read has finished.
local read = zeron.workbench
local pending = {}
zeron.workbench = function(method: string, context: any, params: any): any
    if case:peek() ~= "slow" or method ~= "GetCheckoutChangeDiff" then return read(method, context, params) end
    if params.path == "src/sync/offline.ts" then return done({ patch = "@@ -0,0 +1 @@\n+offline line\n", truncated = true }) end
    assert(params.path == "src/sync/queue.ts" and params.staged)
    return { after = function(_, ok, bad) table.insert(pending, { ok = ok, bad = bad }) end }
end
local reply = ui.state("working.reply", "")
ui.effect(function()
    local step = reply:get()
    if step == "fail" then pending[2].bad({ message = "Cannot read queue.ts" })
    elseif step == "late" then pending[1].ok({ patch = "@@ -0,0 +1 @@\n+obsolete line\n" })
    elseif step == "retry" then pending[3].ok({ patch = "@@ -0,0 +1 @@\n+queue line\n" }) end
end)
-- `working.select_all` selects every row, and `working.walked` says how
-- many times the selection was then walked.
local Selection = require("./selection")
local walks, walk = 0, Selection.paths
Selection.paths = function(...) walks += 1; return walk(...) end
local Repo = require("./repo")(zeron)
local View = require("./view")(zeron, Repo, require("./words")(zeron))
local opened = ui.state("working.opened", "")
local walked = ui.state("working.walked", -1)
local theme = ui.state("working.theme", "zeron-dark")
local m = Repo.get("chat")
ui.effect(function() local c = case:get(); ui.after(0, function()
    if c == "unread" then m.workbench.repositories:set({}) end
    m.workbench.signature = nil; m.workbench.refresh()
    if c ~= "unread" then m.workbench.error:set(if c == "error" then "Another git process seems to be running in this repository. Remove .git/index.lock and try again." else "") end
end) end)
local select_all = ui.state("working.select_all", false)
ui.effect(function()
    if not select_all:get() then return end
    local all = {}
    for _, f in m.workbench.repo().files do all[`unstaged:{f.path}`] = true end
    walks = 0
    m.workbench.selected:set(all)
    ui.after(0, function() walked:set(walks) end)
end)
return ui.column { id = "root", w_full = true, h_full = true, px = "$space.3", bg = "$zeron.window", theme = function(): string return theme:get() end,
    View { tab = { data = { session = "chat" } }, view = "changes", panel = { open_tab = function(tab: any) opened:set(tab.kind) end } } }
