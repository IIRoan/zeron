local z = { s = function(k) return k end }
local repo = require("./repo")(z)
local View = require("./view")(z, repo, function() return {} end)
local opened = {}
local panel = { open_tab = function(tab) table.insert(opened, tab) end }
repo.open_tab(panel, "s", "history")
repo.open_tab(panel, "s", "changes")
repo.open_commit(panel, "s", { sha = "abc", subject = "Commit" })
assert(#opened == 2 and opened[1].kind == "git-changes")
assert(opened[2].kind == "git-commit" and opened[2].data.commit.sha == "abc")
return View { view = "history", tab = { data = { session = "s" } } }
