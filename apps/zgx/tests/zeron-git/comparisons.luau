local reads = {}
local function record(method, args)
    local call = {method = method, args = args}
    table.insert(reads, call)
    return {after = function(_, ok, bad) call.ok, call.bad = ok, bad end}
end
local z = {
    sessions = function() return {chat = {device = "local", cwd = "/repo"}} end,
    context_of = function() return {device = "local", cwd = "/repo"} end,
    store = function() return {} end,
    reason = function() return "failed" end,
    workbench = function(method, _, params) return record(method, params) end,
    service = function() return {call = function(_, method, args) return record(method, args) end} end,
}
local Repo = require("./repo")(z)
local m = Repo.get("chat")
m.refresh(true)
assert(reads[1].method == "GetCheckoutChanges" and reads[2].method == "status")
reads[1].ok({repositories = {}})
reads[2].ok({tree = "tree", index = "index"})
assert(#reads == 2, "working files already came from the checkout")

m.set_scope("branch", "main")
assert(reads[3].args.scope == "branch" and reads[3].args.base == "main")
m.set_scope("turn")
reads[3].ok({files = {{path = "old"}}})
assert(not m.changes:peek() and reads[4].args.scope == "turn")
reads[4].ok({files = {{path = "new", old = "src/original", status = "renamed"}}})
local renamed = Repo.to_files(m.changes:peek().files)[1]
assert(renamed.path == "new" and renamed.name == "original → new")
m.set_scope("branch", "main")
m.set_scope("working")
reads[5].bad("late failure")
assert(#reads == 5 and not m.changes_problem:peek() and not m.changes:peek())

local result
m.commit_changes("abc", function(c) result = c end, error)
assert(reads[6].args.scope == "commit" and reads[6].args.sha == "abc")
reads[6].ok({files = {}})
assert(result and #result.files == 0)
local w = m.workbench
w.verified:set(false)
m.act({kind = "pull"})
assert(#reads == 6 and m.act_problem:peek().what == "pull")
w.verified:set(true)
w.baseline = {{path = "", complete = true, git = {head = "pinned", branch = "main"}, files = {}}}
w.publish()
m.act({kind = "pull"})
assert(reads[7].method == "RunCheckoutGitAction" and reads[7].args.action.kind == "pull")
assert(reads[7].args.expectedHead == "pinned" and reads[7].args.expectedBranch == "main")
reads[7].ok({})
assert(reads[8].method == "GetCheckoutChanges" and reads[9].method == "status")
reads[8].ok({repositories = w.baseline})
reads[9].ok({tree = "new", index = "index"})
assert(#reads == 9, "a completed action only needs one checkout refresh")
w.action({kind = "fetch"})
assert(reads[10].method == "RunCheckoutGitAction")
reads[10].ok({})
assert(reads[11].method == "GetCheckoutChanges" and reads[12].method == "status")
assert(reads[13].method == "GetCheckoutGitDetails")
reads[11].ok({repositories = w.baseline})
reads[12].ok({tree = "new", index = "index"})
reads[13].ok({})
assert(#reads == 13, "native actions must not queue a second checkout read")

-- Mount the comparison panel with a real file and a working-tree selection.
-- Its chosen path must never replace the native row object.
w.chosen:set({key = "unstaged:local.txt"})
m.set_scope("branch", "main")
reads[14].ok({scope = "branch", files = {{path = "src/change.txt", status = "modified", binary = true}}})
z.s = function(key) return key end
z.t = z.s
z.slot = function() return ui.div {} end
z.composed = function() return {} end
local Changes = require("./changes")(z, Repo, function() return {} end)
ui.after(0, function() assert(w.chosen:peek().key == "unstaged:local.txt") end)
return ui.column {
    w_full = true, h_full = true,
    ui.text { id = "passed", "passed" },
    Changes {model = m, wide = true},
}
