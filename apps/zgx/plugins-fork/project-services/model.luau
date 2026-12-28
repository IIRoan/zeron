--!strict
local Project = require("./fork_project")

return function(zeron: any)
    local M = {}
    local models: {[string]: any} = {}
    local scopes: {[string]: any} = {}
    -- Where Project settings opens (a linked checkout's path) when Services
    -- asks from its own checkout; worktrees.luau takes it once.
    M.landing = ui.state("services.settings_checkout", "")
    -- Services that followed the chat into its checkout, until it's dismissed.
    function M.moved(context: any): any
        return ui.state(`services.{context.scope.device}:{context.project}:{context.scope.cwd}.moved`, nil :: any)
    end
    -- Every checkout keeps a group of its own from now on.
    function M.parallel(context: any, m: any)
        local project=M.context(nil,context.project)
        local function failed(e: any) m.began=os.time();m.quiet=nil;m.error:set(M.message(e)) end
        zeron.workbench("GetWorktreeSettings",project,{}):after(function(snapshot: any)
            local settings=table.clone(snapshot.defaults);settings.serviceMode="parallel"
            -- (`changes` is what's saved; an engine without it reads `settings`.)
            zeron.workbench("SaveWorktreeSettings",project,{settings=settings,changes={serviceMode="parallel"}}):after(function()
                M.moved(context):set(nil);m.refresh()
            end,failed)
        end,failed)
    end
    -- Both editors keep snapshots and in-flight saves immutable. Only copy
    -- the row being edited and, for readiness, its nested settings.
    function M.edit(items: {any}, id: string, field: string, value: any): {any}?
        local readiness = field == "readiness" or field == "timeout"
        if field == "timeout" then field, value = "timeoutSeconds", tonumber(value) or 0
        elseif field == "readiness" then field = "command" end
        for i, item in items do
            if item.id ~= id then continue end
            local source = if readiness then item.setupPrerequisite else item
            if not source or source[field] == value then return nil end
            local list = table.clone(items)
            local row = table.clone(item)
            if readiness then row.setupPrerequisite = table.clone(source) end
            local target = if readiness then row.setupPrerequisite else row
            target[field] = value
            list[i] = row
            return list
        end
        return nil
    end
    M.message = Project.message
    -- Keeps `terminal` the one the run of service `which()` has (started
    -- again, it has another: followed), or `problem` why it isn't there.
    function M.follow(m: any,which: () -> string,terminal: any,problem: any,watch: boolean?)
        local read=""
        ui.effect(function()
            local id=which()
            local run=m.run(id)
            local key=if run and run.terminal then `{id}:{run.terminal.id}` else ""
            if key==read then return end
            read=key;terminal:set(nil);problem:set("")
            if key~="" then
                m.call("ProjectServiceTerminal",{serviceId=id,watch=watch}):after(function(value: any)
                    if read==key then terminal:set(value) end
                end,function(e: any) if read==key then problem:set(M.message(e)) end end)
            end
        end)
    end
    -- "2h 14m", "6m", "12s": how long since a moment in Unix seconds.
    function M.age(since: number?): string
        if not since then return "" end
        local s=math.max(0,os.time()-since)
        if s<60 then return `{s}s` end
        local d,h,min=s//86400,(s%86400)//3600,(s%3600)//60
        return if d>0 then `{d}d {h}h` elseif h>0 then `{h}h {min}m` else `{min}m`
    end
    function M.bytes(n: number?): string
        if not n then return "–" end
        return if n>=1e9 then string.format("%.1f GB",n/1e9) else `{math.floor(n/1e6+0.5)} MB`
    end
    -- Why a run failed: its exit status and its own last telling line, or
    -- (an older engine) the engine's words. "" while it hasn't.
    function M.reason(run: any?): string
        if not run or not (run.status=="failed" or run.readiness=="notReady") then return "" end
        local parts={}
        if run.exitCode~=nil then table.insert(parts,`exited {run.exitCode}`) end
        local why=string.gsub(run.cause or run.message or "","%s+"," ")
        if why~="" then table.insert(parts,why) end
        if run.cause and (run.restarts or 0)>0 then table.insert(parts,`restarted {run.restarts} times`) end
        return if #parts>0 then table.concat(parts," · ") else M.label(run)
    end
    -- What was edited, over the list as it is saved now: a service added,
    -- changed or removed elsewhere meanwhile stays so, in its place.
    function M.merge(before: {any},draft: {any},now: {any}): {any}
        local function by(list: {any}): {[string]: any}
            local out={};for _,s in list do out[s.id]=s end;return out
        end
        local was,mine,out=by(before),by(draft),{}
        local listed=by(now)
        for _,s in now do
            local own=mine[s.id]
            if own==nil then
                if was[s.id]==nil then table.insert(out,s) end
            elseif was[s.id]~=nil and ui.json.encode(own)==ui.json.encode(was[s.id]) then table.insert(out,s)
            else table.insert(out,own) end
        end
        for _,s in draft do
            -- (Added here; or edited here and removed there, which would lose the edit.)
            if not listed[s.id] and (was[s.id]==nil or ui.json.encode(s)~=ui.json.encode(was[s.id])) then table.insert(out,s) end
        end
        return out
    end
    -- The last `n` lines a terminal showed, as words: no colours or cursor
    -- moves, and a line drawn over as it was left.
    function M.last_lines(output: string, n: number): string
        local text=string.gsub(output,"\27%][^\7\27]*[\7\27]\\?","")
        text=string.gsub(text,"\27%[[%d;:?<>=]*[ -/]*[@-~]","")
        text=string.gsub(text,"\27[^%[%]]","")
        local lines={}
        for line in string.gmatch(text .. "\n","([^\n]*)\n") do
            line=string.gsub(line,"\r+$","")
            line=string.gsub(string.match(line,"([^\r]*)$") or line,"[%z\1-\8\11-\31]","")
            table.insert(lines,string.sub((string.gsub(line,"%s+$","")),1,500))
        end
        while #lines>0 and lines[#lines]=="" do table.remove(lines) end
        return table.concat(lines,"\n",math.max(1,#lines-n+1))
    end
    function M.context(session: string?, project: string?, checkout: string?): any?
        return Project.services(zeron, session, project, checkout)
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
                usage = ui.state(`services.{scope_key}.usage`, {} :: any), usage_at = -math.huge,
                epoch = 0, operations = {}, poll_errors = {}}
            -- A checkout outlives the effect or pane that first opens it. Index the snapshot each caller reads.
            function scope.index(snapshot: any)
                if scope.cached and scope.cached.snapshot == snapshot then return scope.cached end
                local runs, startups, services = {}, {}, {}
                if snapshot then
                    for _, run in snapshot.runs or {} do runs[run.serviceId] = run end
                    for _, item in snapshot.startups or {} do startups[item.serviceId] = item.message or "Starting…" end
                    for _, service in snapshot.config.services do services[service.id] = service end
                end
                scope.cached = {snapshot=snapshot, runs=runs, startups=startups, services=services}
                return scope.cached
            end
            scopes[scope_key] = scope
        end
        local m: any = { context = context, snapshot = scope.snapshot, usage = scope.usage, activating = scope.activating,
            selected = ui.state(`services.{scope_key}.selected`, ""),
            pending = ui.state(`services.{scope_key}.pending`, {} :: {[string]: any}),
            error = ui.state(`services.{key}.error`, ""), editor = ui.state(`services.{key}.editor`, false),
            saving = ui.state(`services.{scope_key}.saving`, false) }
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
        -- What each running service takes: one request for them all, five
        -- seconds apart at least. Asked only by a pane that's in sight.
        function m.measure()
            if scope.unmeasured or scope.measuring or os.clock()-scope.usage_at<5 then return end
            local up=false
            for _,run in (m.snapshot:peek() or {}).runs or {} do up=up or M.active(run) end
            if not up then return end
            scope.measuring=true;scope.usage_at=os.clock()
            m.call("ProjectServiceUsage"):after(function(usage: any)
                scope.measuring=false
                -- (Another device's: nothing to measure here.)
                if type(usage)=="table" then m.usage:set(usage) else scope.unmeasured=true end
            end,function() scope.measuring=false;scope.unmeasured=true end)
        end
        -- Running and failed, of all that are set up.
        function m.counts(): (number,number,number)
            local snapshot=m.snapshot:get()
            local up,failed=0,0
            for _,service in (snapshot and snapshot.config.services) or {} do
                local run=scope.index(snapshot).runs[service.id]
                if M.active(run) or M.known_up(run) then up+=1 elseif M.reason(run)~="" then failed+=1 end
            end
            return if snapshot then #snapshot.config.services else 0,up,failed
        end
        function m.busy(id: string?): boolean
            local pending = m.pending:get()
            if m.saving:get() or m.activating:get() or pending["*"] then return true end
            if id then return pending[id] ~= nil end
            return next(pending) ~= nil
        end
        function m.run(id: string): any?
            return scope.index(m.snapshot:get()).runs[id]
        end
        function m.selected_service(): any?
            return scope.index(m.snapshot:get()).services[m.selected:get()]
        end
        function m.going(id: string): boolean
            local index = scope.index(m.snapshot:get())
            return M.active(index.runs[id]) or index.startups[id] ~= nil or m.can_stop(id)
        end
        local function accept(snapshot: any)
            for _, clear in scope.poll_errors do clear() end
            m.snapshot:set(snapshot)
            if not scope.index(m.snapshot:peek()).services[m.selected:peek()] then
                local first = snapshot.config.services[1]
                m.selected:set(if first then first.id else "")
            end
        end
        -- (A poll's own error goes with the next good poll; an action's stays,
        -- as the old app's poll_error.)
        local polled = ""
        scope.poll_errors[key] = function()
            if polled ~= "" and m.error:peek() == polled then m.error:set("") end
            polled = ""
        end
        -- (As fork_project's reader: an action's error, not a poll's.)
        function m.asked(): boolean
            local text = m.error:get()
            return text ~= "" and text ~= m.quiet
        end
        function m.refresh(manual: boolean?)
            local pressed = if manual == true then os.time() else nil
            local epoch = scope.epoch
            if scope.reading ~= nil then
                if scope.reading ~= epoch then scope.again = m end
                return
            end
            if pressed then scope.poll_errors[key]() end
            scope.reading = epoch
            local function finish(snapshot: any?, err: any?)
                scope.reading = nil
                if epoch ~= scope.epoch then
                    local next_poll = scope.again or m
                    scope.again = nil
                    next_poll.refresh()
                elseif snapshot then
                    accept(snapshot)
                else
                    polled = M.message(err)
                    m.refresh_failed = pressed
                    m.activation_error = nil
                    m.quiet = polled
                    m.error:set(polled)
                end
            end
            m.call("GetProjectTerminals"):after(function(snapshot: any) finish(snapshot, nil) end,
                function(err: any) finish(nil, err) end)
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
                -- (Choosing a chat did this, not a press on it.)
                m.quiet = M.message(err)
                m.refresh_failed = nil
                m.activation_error = m.quiet
                m.error:set(m.quiet)
                m.refresh()
                done(err)
            end)
        end
        function m.service_busy(id: string): boolean
            local pending = m.pending:get()
            local index = scope.index(m.snapshot:get())
            local run = index.runs[id]
            if pending[id] or pending["*"] or (run and (run.status == "restarting" or run.readiness == "checking")) then return true end
            if M.known_up(run) and (m.activating:get() or run.readiness == "ready") then return false end
            return index.startups[id] ~= nil
        end
        function m.service_label(id: string): string
            local index = scope.index(m.snapshot:get())
            local run = index.runs[id]
            local pending = m.pending:get()
            if not pending[id] and not pending["*"] and M.known_up(run)
                and (m.activating:get() or run.readiness == "ready") then return M.label(run) end
            local said = index.startups[id]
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
            scope.epoch += 1
            local epoch = scope.epoch
            scope.operations[which] = epoch
            local pending = table.clone(m.pending:peek())
            pending[which] = action
            m.pending:set(pending)
            m.began, m.quiet = os.time(), nil
            m.error:set("")
            local function settled(snapshot: any?, err: any?)
                -- A stop supersedes its pending start, including any late error.
                if scope.operations[which] ~= epoch then return end
                scope.operations[which] = nil
                if err then m.error:set(M.message(err))
                elseif epoch == scope.epoch then accept(snapshot) end
                -- Older polls must not overwrite the finished operation.
                scope.epoch += 1
                local remaining = table.clone(m.pending:peek())
                remaining[which] = nil
                m.pending:set(remaining)
                m.refresh()
            end
            m.call("ControlProjectTerminals", {action = action, serviceId = id or ui.null}):after(
                function(snapshot: any) settled(snapshot, nil) end,
                function(err: any) settled(nil, err) end)
        end
        function m.save(params: any, done: () -> ())
            if m.busy(nil) then return end
            m.began, m.quiet = os.time(), nil
            m.saving:set(true); scope.epoch += 1; m.error:set("")
            m.call("SaveProjectTerminals", params):after(function(snapshot: any)
                scope.epoch += 1; accept(snapshot); m.saving:set(false); done()
            end, function(err: any) m.saving:set(false); m.error:set(M.message(err)) end)
        end
        return m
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
