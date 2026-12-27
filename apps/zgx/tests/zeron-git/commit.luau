-- A commit's tab: opened from Git's menus, read once, its parent a click away.
local answers = {
    status = {branch = "main", oid = "abc1234", changes = 0, tree = "t", index = "i"},
    commit_info = {sha = "abc1234", author = "Ada", email = "", at = 0, committer = "Ada", subject = "Raise the tide", body = "Second line", files = 1, adds = 1, dels = 0},
    changes = {scope = "commit", files = {{path = "tides.txt", status = "added", binary = true, adds = 0, dels = 0}}},
}
local z = {
    sessions = function() return {s = {device = "local", cwd = "/repo"}} end,
    store = function() return {} end,
    service = function()
        return {call = function(_, method)
            return {after = function(_, done) if answers[method] and done then done(answers[method]) end end}
        end}
    end,
    s = function(key) return key end,
    slot = function() return ui.div {} end,
    composed = function() return {} end,
    context = function() return nil end,
}
z.t = z.s
local Repo = require("./repo")(z)
local opened = ui.state("commit.opened", "")
local panel = {open_tab = function(tab) opened:set(tab.kind == "git-commit" and tab.title or tab.kind) end}
Repo.open_tab(panel, "s", "changes")
assert(opened:peek() == "git-changes")
Repo.open_commit(panel, "s", {sha = "abc1234", subject = " Commit "})
assert(opened:peek() == "Commit")
local Commit = require("./commit")(z, Repo, function() return {} end)
return ui.column {
    w_full = true, h_full = true,
    ui.text {id = "opened", function() return opened:get() end},
    Commit {model = Repo.get("s"), wide = true, panel = panel,
        c = {sha = "abc1234", subject = "Raise the tide", author = "Ada", email = "", at = 0, parents = {"fed4321"}, refs = {"HEAD -> main"}}},
}
