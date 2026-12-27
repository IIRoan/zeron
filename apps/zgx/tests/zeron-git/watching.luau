-- Changes heard from the checkout's watcher: the first is read at once, a
-- build's stream of them takes at most a fifth of the time.
local reads = {}
local function record(method)
    local call = {method = method}
    table.insert(reads, call)
    return {after = function(_, ok, bad) call.ok, call.bad = ok, bad end}
end
local shown = true
local z = {
    sessions = function() return {chat = {device = "local", cwd = "/repo"}} end,
    context_of = function() return {device = "local", cwd = "/repo"} end,
    store = function() return {} end,
    reason = function() return "failed" end,
    window = function() return {shown = shown, active = shown} end,
    workbench = function(method) return record(method) end,
    service = function() return {call = function(_, method) return record(method) end} end,
}
local m = require("./repo")(z).get("chat")
local function wait(seconds) local at = os.clock(); while os.clock() - at < seconds do end end
m.showing[m] = true
m.heard()
assert(#reads == 2 and reads[2].method == "status", "a change is read at once")
m.heard(); m.heard()
assert(#reads == 2, "one read at a time")
wait(0.05)
reads[1].ok({repositories = {}}); reads[2].ok({tree = "a", index = "a", watched = true})
local after = #reads
m.heard()
assert(#reads == after, "the next one waits")
local passed = ui.state("test.passed", "waiting")
ui.after(1000, function()
    assert(#reads > after, "and is read by itself")
    shown = false
    local quiet = #reads
    m.heard()
    assert(#reads == quiet and m.stale, "nothing is read for a hidden panel")
    passed:set("passed")
end)
return ui.text { id = "passed", function() return passed:get() end }
