--!strict
return function(zeron: any)
    local M = {}
    local models: {[string]: any} = {}
    local scopes: {[string]: any} = {}
    -- Where Project settings opens (a linked checkout's path) when Services
    -- asks from its own checkout; worktrees.luau takes it once.
    M.landing = ui.state("services.settings_checkout", "")
    function M.clone(value: any): any
        return ui.json.decode(ui.json.encode(value))
    end
    function M.context(session: string?, project: string?, checkout: string?): any?
        local chat = if session then zeron.context_of("session", session) else nil
        project = (chat and chat.project) or project
        local p = if project then zeron.context_of("project", project) else nil
        if not p or not p.path or not p.device then return nil end
        local cwd = (chat and chat.cwd) or p.path
        return { session = session, project = project, name = p.name or "Project", root = p.path,checkoutPath=checkout,
            scope = {device = p.device, project = project, cwd = cwd},
            key = `{p.device}:{project}:{checkout or cwd}:{session or "project"}` }
    end
    function M.message(err: any): string
        return if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
    end
    function M.database(service: any): boolean
        return service.setupPrerequisite ~= nil
    end
    function M.get(context: any): any
        if models[context.key] then return models[context.key] end
        local key = context.key
        local location=context.checkoutPath or context.scope.cwd
        local scope_key = `{context.scope.device}:{context.project}:{location}`
        local scope = scopes[scope_key]
        if not scope then
            scope = {snapshot = ui.state(`services.{scope_key}.snapshot`, nil :: any),
                activating = ui.state(`services.{scope_key}.activating`, false),
                loading = false, epoch = 0, again = nil, serial = 0, operations = {}, cancelled = {}, poll_errors = {}}
            scopes[scope_key] = scope
        end
        local m: any = { context = context, snapshot = scope.snapshot, activating = scope.activating,
            selected = ui.state(`services.{context.scope.device}:{context.project}:{location}.selected`, ""),
            pending = ui.state(`services.{context.scope.device}:{context.project}:{location}.pending`, {} :: {[string]: any}),
            error = ui.state(`services.{key}.error`, ""), editor = ui.state(`services.{key}.editor`, false),
            saving = ui.state(`services.{context.scope.device}:{context.project}:{location}.saving`, false) }
        -- Older versions saved activation as a boolean in the bulk-action
        -- slot. It is not a pending start/stop and must not survive upgrade.
        if m.pending:peek()["*"] == true then
            local pending = table.clone(m.pending:peek()); pending["*"] = nil; m.pending:set(pending)
        end
        models[key] = m
        function m.call(method: string, params: any?): any
            local scoped=table.clone(params or {})
            if context.checkoutPath then scoped.checkoutPath=context.checkoutPath end
            return zeron.workbench(method, context, scoped)
        end
        function m.busy(id: string?): boolean
            local pending = m.pending:get()
            if m.saving:get() or m.activating:get() or pending["*"] then return true end
            if id then return pending[id] ~= nil end
            return next(pending) ~= nil
        end
        local function accept(snapshot: any)
            for _, clear in scope.poll_errors do clear() end
            m.snapshot:set(snapshot)
            local chosen = m.selected:peek()
            local found = false
            for _, s in snapshot.config.services do if s.id == chosen then found = true end end
            if not found then m.selected:set(if snapshot.config.services[1] then snapshot.config.services[1].id else "") end
        end
        -- (A poll's own error goes with the next good poll; an action's stays,
        -- as the old app's poll_error.)
        local polled = ""
        scope.poll_errors[key] = function()
            if polled ~= "" and m.error:peek() == polled then m.error:set("") end
            polled = ""
        end
        function m.refresh()
            if scope.loading then
                if scope.request_epoch ~= scope.epoch then scope.again = m end
                return
            end
            scope.loading = true
            local epoch = scope.epoch
            scope.request_epoch = epoch
            local function next_poll()
                local next = scope.again
                scope.again = nil
                if next then next.refresh() elseif epoch ~= scope.epoch then m.refresh() end
            end
            m.call("GetProjectTerminals"):after(function(snapshot: any)
                scope.loading = false
                if epoch == scope.epoch then accept(snapshot) end
                next_poll()
            end, function(err: any)
                scope.loading = false
                if epoch == scope.epoch then polled = M.message(err); m.error:set(polled) end
                next_poll()
            end)
        end
        function m.activate(done: (any?) -> ())
            scope.epoch += 1
            m.activating:set(true)
            m.error:set("")
            -- Read current runs immediately; activation must not hide their status.
            m.refresh()
            m.call("ControlProjectTerminals", {action = "activate"}):after(function(snapshot: any)
                scope.epoch += 1
                accept(snapshot)
                m.activating:set(false)
                done(nil)
            end, function(err: any)
                scope.epoch += 1
                m.activating:set(false)
                m.error:set(M.message(err))
                m.refresh()
                done(err)
            end)
        end
        function m.service_busy(id: string): boolean
            local pending = m.pending:get()
            local run = M.run(m.snapshot:get(), id)
            if pending[id] or pending["*"] or (run and (run.status == "restarting" or run.readiness == "checking")) then return true end
            if M.known_up(run) and (m.activating:get() or run.readiness == "ready") then return false end
            return M.startup(m.snapshot:get(), id) ~= nil
        end
        function m.service_label(id: string): string
            local run = M.run(m.snapshot:get(), id)
            local pending = m.pending:get()
            if not pending[id] and not pending["*"] and M.known_up(run)
                and (m.activating:get() or run.readiness == "ready") then return M.label(run) end
            local said = M.startup(m.snapshot:get(), id)
            if said then return said end
            if (pending[id] or pending["*"]) and not (run and (run.status == "restarting" or run.readiness == "checking")) then return "Working…" end
            return M.label(run)
        end
        -- A service's own start still under way can be stopped (the engine
        -- cancels it), as the old app's can_stop_service.
        function m.can_stop(id: string): boolean
            local pending = m.pending:get()
            return not m.saving:get() and not m.activating:get() and not pending["*"] and (pending[id] == "start" or pending[id] == "restart")
        end
        function m.control(action: string, id: string?)
            local which = id or "*"
            local stopping_start = action == "stop" and id ~= nil and m.can_stop(id)
            if m.busy(id) and not stopping_start then return end
            if stopping_start and scope.operations[which] then scope.cancelled[scope.operations[which]] = true end
            scope.serial += 1
            local serial = scope.serial
            scope.operations[which] = serial
            local pending = table.clone(m.pending:peek()); pending[which] = action; m.pending:set(pending)
            scope.epoch += 1
            local epoch = scope.epoch
            m.error:set("")
            local function settled()
                -- A poll started before this completion must not overwrite
                -- the state of a service that has just finished starting.
                if scope.operations[which] == serial then
                    scope.epoch += 1
                    local next_pending = table.clone(m.pending:peek()); next_pending[which] = nil; m.pending:set(next_pending)
                    m.refresh()
                end
                scope.cancelled[serial] = nil
            end
            m.call("ControlProjectTerminals", {action = action, serviceId = id or ui.null}):after(function(snapshot: any)
                if epoch == scope.epoch then accept(snapshot) end
                settled()
            end, function(err: any)
                -- (A start that was stopped says it was cancelled: no error.)
                if not scope.cancelled[serial] and scope.operations[which] == serial then m.error:set(M.message(err)) end
                settled()
            end)
        end
        function m.save(services: any, done: () -> ())
            if m.busy(nil) then return end
            m.saving:set(true); scope.epoch += 1; m.error:set("")
            m.call("SaveProjectTerminals", {config = {services = services}}):after(function(snapshot: any)
                scope.epoch += 1; accept(snapshot); m.saving:set(false); done()
            end, function(err: any) m.saving:set(false); m.error:set(M.message(err)) end)
        end
        function m.inherit(done: () -> ())
            if m.busy(nil) then return end
            m.saving:set(true); scope.epoch += 1
            m.call("SaveProjectTerminals", {useProjectServices = true}):after(function(snapshot: any)
                scope.epoch += 1; accept(snapshot); m.saving:set(false); done()
            end, function(err: any) m.saving:set(false); m.error:set(M.message(err)) end)
        end
        return m
    end
    function M.run(snapshot: any, id: string): any?
        if snapshot then for _, run in snapshot.runs do if run.serviceId == id then return run end end end
        return nil
    end
    -- What the engine says of a service it's starting (`startups`: waiting
    -- for what it starts after, or for another service operation), if any.
    function M.startup(snapshot: any?, id: string): string?
        for _, s in (snapshot and snapshot.startups) or {} do
            if s.serviceId == id then return s.message or "Starting…" end
        end
        return nil
    end
    function M.active(run: any?): boolean
        return run ~= nil and (run.status == "running" or run.status == "restarting")
    end
    function M.known_up(run: any?): boolean
        return run ~= nil and run.readiness ~= "checking" and run.readiness ~= "notReady"
            and (run.status == "running" or (run.status == "exited" and run.exitCode == 0 and run.readiness == "ready"))
    end
    function M.label(run: any?): string
        if not run then return "Stopped" end
        if run.readiness == "checking" then return "Checking readiness" end
        if run.readiness == "notReady" then return "Not ready" end
        if run.readiness == "ready" and M.known_up(run) then return "Ready" end
        local words = {running="Running",restarting="Restarting",stopped="Stopped",exited="Exited",failed="Failed",interrupted="Interrupted"}
        return (words :: any)[run.status] or run.status
    end
    return M
end
