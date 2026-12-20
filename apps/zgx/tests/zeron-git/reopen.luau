-- Closing the first tab disposes its view. The next comparison reuses the same chat.
local z = {
    sessions = function() return {chat = {device = "local", cwd = "/repo"}} end,
    store = function() return {} end,
    service = function()
        return {call = function(_, method)
            assert(method == "diff")
            return {after = function(_, done) done({text = ""}) end}
        end}
    end,
    s = function(key) return key end,
    slot = function() return ui.div {} end,
    composed = function() return {} end,
}
z.t = z.s
local Repo = require("./repo")(z)
local Changes = require("./changes")(z, Repo, function() return {} end)
local tab = ui.state("comparison.tab", "branch")
local Tab = ui.component(function(p)
    local model = Repo.get("chat")
    model.changes:set({scope = p.scope, files = {{path = p.scope .. ".txt", status = "added", binary = true}}})
    return ui.column {
        w_full = true, h_full = true,
        ui.button {id = "close-tab", on_click = function() tab:set("closed") end, ui.text {"Close"}},
        Changes {model = model, wide = true},
    }
end)
return ui.presence(function() return tab:get() end, function(scope)
    if scope == "closed" then
        return ui.button {id = "open-tab", on_click = function() tab:set("turn") end, ui.text {"Open"}}
    end
    return Tab {scope = scope}
end, {w_full = true, h_full = true})
