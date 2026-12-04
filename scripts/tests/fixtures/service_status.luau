local checks = 0
local function check(value, message)
    checks += 1
    assert(value, message)
end
local function deferred(queue, method, params)
    return {after = function(_, ok, fail)
        table.insert(queue, {method = method, params = params, ok = ok, fail = fail})
    end}
end
local requests = {}
local function take(method)
    local request = table.remove(requests, 1)
    check(request ~= nil and request.method == method, `expected {method}`)
    return request
end
local Model = require("./model")({workbench = function(method, _context, params)
    return deferred(requests, method, params)
end})
local function context(chat, path, project, device)
    project = project or "project"; device = device or "device"
    return {key = `{device}:{project}:{path}:{chat}`, session = chat, project = project,
        root = "/project", scope = {device = device, project = project, cwd = path}}
end
local function snapshot(status, marker, waiting)
    return {config = {services = {{id = "db"}, {id = "web"}}},
        runs = {{serviceId = "db", status = "running", readiness = "ready"},
            {serviceId = "web", status = status or "running", terminal = {id = marker or "old"}}},
        startups = if waiting then {{serviceId = "db", message = "Waiting for database"}} else {}}
end
ui.state("services.device:project:/one.pending", {["*"] = true})
local a = Model.get(context("a", "/one"))
check(not a.busy(nil), "an old saved activation flag blocked the upgraded service model")
local b = Model.get(context("b", "/one"))
a.refresh(); b.refresh()
check(#requests == 1, "chat status reads in one checkout must share the in-flight request")
take("GetProjectTerminals").ok(snapshot())
check(b.service_label("db") == "Ready", "another chat in the checkout must reuse the snapshot")
b.refresh()
take("GetProjectTerminals").fail("offline")
check(b.error:peek() == "offline", "poll failures must remain visible")
a.refresh()
take("GetProjectTerminals").ok(snapshot())
check(b.error:peek() == "", "a successful shared refresh left another chat's old poll error")
b.error:set("keep this action error")
a.refresh()
take("GetProjectTerminals").ok(snapshot())
check(b.error:peek() == "keep this action error", "a status refresh cleared an action error")
b.error:set("")
for _, c in {context("other", "/two"), context("other-project", "/one", "other"), context("other-device", "/one", "project", "remote")} do
    check(Model.get(c).snapshot:peek() == nil, "status cache leaked across a checkout, project or device")
end
local activated = false
a.refresh()
take("GetProjectTerminals").ok(snapshot(nil, nil, true))
check(b.service_label("db") == "Ready" and not b.service_busy("db"), "another checkout's shared-database progress hid Ready")
a.activate(function(err) check(err == nil, "activation failed"); activated = true end)
check(b.busy(nil), "activation must still serialize service operations")
check(b.service_label("db") == "Ready" and not b.service_busy("db"), "activation hid a ready service")
take("GetProjectTerminals").ok(snapshot(nil, nil, true))
check(b.service_label("db") == "Ready" and not b.service_busy("db"), "revalidation progress replaced Ready")
take("ControlProjectTerminals").ok(snapshot())
check(activated and not b.busy(nil) and #requests == 0, "activation must accept its returned snapshot without a redundant read")

a.refresh()
local old_poll = take("GetProjectTerminals")
b.control("restart", "web")
check(a.service_busy("web") and a.service_label("web") == "Working…", "an actual service operation must remain visible")
take("ControlProjectTerminals").ok(snapshot("running", "new"))
old_poll.ok(snapshot("stopped", "stale"))
check(Model.run(a.snapshot:peek(), "web").terminal.id == "new", "a stale poll overwrote a newer action from another chat")
take("GetProjectTerminals").ok(snapshot("running", "new"))

a.control("start", "web")
local cancelled_start = take("ControlProjectTerminals")
b.control("stop", "web")
take("ControlProjectTerminals").ok(snapshot("stopped", "stopped"))
local old_stop_poll = take("GetProjectTerminals")
a.control("start", "web")
local new_start = take("ControlProjectTerminals")
cancelled_start.fail("cancelled")
check(a.pending:peek().web == "start", "completion of a cancelled operation cleared a newer pending operation")
check(a.error:peek() == "" and b.error:peek() == "", "a cancelled operation surfaced a stale error")
new_start.ok(snapshot("running", "latest"))
old_stop_poll.ok(snapshot("stopped", "old-stop"))
take("GetProjectTerminals").ok(snapshot("running", "latest"))
check(Model.run(b.snapshot:peek(), "web").terminal.id == "latest", "new service state was lost")
check(Model.label({status = "restarting", readiness = "ready"}) == "Restarting", "a real restart must not show Ready")
check(Model.label({status = "exited", exitCode = 0, readiness = "ready"}) == "Ready", "a detached ready database lost its state")

-- Inventory combines projects and checkouts without ever activating them.
local inventory_requests = {}
local projects = {one = {}, two = {}}
local function inventory_context(_session, project)
    if not projects[project] then return nil end
    return {project = project, name = project, root = "/" .. project,
        scope = {device = "device", project = project, cwd = "/" .. project}}
end
local inventory = require("./running_model")({projects = function() return projects end,
    workbench = function(method, context, params)
        local promise = deferred(inventory_requests, method, params)
        local after = promise.after
        promise.after = function(self, ok, fail)
            after(self, ok, fail); inventory_requests[#inventory_requests].project = context.project
        end
        return promise
    end}, {context = inventory_context, message = Model.message})
local function take_inventory(method, project)
    for i, request in inventory_requests do
        if request.method == method and request.project == project then table.remove(inventory_requests, i);return request end
    end
    error(`missing inventory request {method} for {project}`)
end
local function running(name, checkout, terminal, shared)
    return {name = name, checkoutPath = checkout, shared = shared == true,
        run = {serviceId = name, status = "running", terminal = {id = terminal}}}
end
local one = {running("api", "/one/first", "api-first"), running("api", "/one/second", "api-second"), running("db", "/one", "database", true)}
inventory.refresh()
take_inventory("ListActiveProjectServices", "one").ok(one)
check(not inventory.loaded:peek(), "one answered project must not make the remaining projects look stopped")
take_inventory("ListActiveProjectServices", "two").fail("offline")
check(inventory.count() == 3 and #inventory.groups() == 3, "inventory lost a checkout or duplicated a shared database")
check(string.find(inventory.errors:peek().two, "offline", 1, true) ~= nil, "an unreachable project must not look stopped")
inventory.refresh()
local stale_inventory = take_inventory("ListActiveProjectServices", "one")
take_inventory("ListActiveProjectServices", "two").ok({running("web", "/two", "web-two")})
inventory.stop(inventory_context(nil, "one"), one[1])
local stop_first = take_inventory("StopActiveProjectService", "one")
check(stop_first.params.terminalId == "api-first", "stop must address the listed run rather than the selected checkout")
inventory.stop(inventory_context(nil, "one"), one[2])
local stop_second = take_inventory("StopActiveProjectService", "one")
stop_second.ok({one[1], one[3]})
stop_first.ok({one[2], one[3]})
stale_inventory.ok(one)
check(inventory.count() == 2, "out-of-order stops or an old poll resurrected stopped services")
inventory.refresh()
take_inventory("ListActiveProjectServices", "one").ok({one[3]})
take_inventory("ListActiveProjectServices", "two").ok({running("web", "/two", "web-two")})
check(inventory.errors:peek().two == nil, "a recovered project's poll error stayed visible")
inventory.stop(inventory_context(nil, "one"), one[3])
take_inventory("StopActiveProjectService", "one").fail("permission denied")
check(inventory.count() == 2 and next(inventory.pending:peek()) == nil, "a failed stop must keep its service and allow retry")
projects = {two = {}};inventory.refresh()
take_inventory("ListActiveProjectServices", "two").ok({})
check(inventory.count() == 0 and inventory.errors:peek().one == nil, "removed project state leaked into the running list")

local polls = {}
local progress = require("./setup_wait")(function(request)
    return deferred(polls, request.method, request.params)
end, function() return {{id = "project", path = "/project"}} end)
local chat = {id = "chat-a", device = "device", project = "project", cwd = "/one"}
local function state(path, phase, step)
    return {path = path, state = {phase = phase, step = step}}
end
local preparing = {worktrees = {state("/one", "preparing", "Installing dependencies")}, settings = {installCommand = "bun install"}}
check(progress(chat, "turn-1") == nil, "a new turn must start without a stale label")
ui.after(30, function()
    check(#polls == 1 and polls[1].params.checkoutPath == "/one", "setup was not queried for this checkout")
    table.remove(polls, 1).ok({worktrees = {state("/one", "ready"), state("/unrelated", "preparing", "Installing dependencies")}})
    check(progress(chat, "turn-1") == nil, "another worktree's setup appeared in this chat")
    check(progress(chat, "turn-2") == nil, "a new turn reused preparation from another turn")
    ui.after(30, function()
        local old = table.remove(polls, 1)
        check(old ~= nil, "second turn was not queried")
        check(progress(chat, "turn-3") == nil, "an unresolved previous turn blocked the new turn")
        ui.after(30, function()
            local current = table.remove(polls, 1)
            current.ok({worktrees = {state("/one", "ready")}})
            old.ok(preparing)
            check(progress(chat, "turn-3") == nil, "a late previous-turn reply changed the current turn")
            check(progress(chat, "turn-4") == nil, "a new message inherited an old preparation label")
            ui.after(30, function()
                table.remove(polls, 1).ok(preparing)
                check(string.find(progress(chat, "turn-4") or "", "installing dependencies (bun install)", 1, true) ~= nil,
                    "real preparation stopped being reported")
                local same_project = {id = "chat-b", device = "device", project = "project", cwd = "/two"}
                check(progress(same_project, "turn-b") == nil, "another chat inherited this checkout's progress")
                ui.after(30, function()
                    table.remove(polls, 1).ok(preparing)
                    check(progress(same_project, "turn-b") == nil, "another checkout's preparation leaked into the chat")
                    print(`PASS service status regressions: {checks} checks`)
                end)
            end)
        end)
    end)
end)
return ui.text {"Service status regression fixture"}
