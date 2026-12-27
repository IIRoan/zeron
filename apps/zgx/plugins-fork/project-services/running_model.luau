--!strict
-- Inventory reads never activate a checkout. Each stop names the exact run,
-- so a delayed click cannot stop a service that has since restarted.
return function(zeron: any, Model: any)
    local m: any = {rows=ui.state("services.running.rows",{} :: any),
        errors=ui.state("services.running.errors",{} :: any),
        -- A stop that failed, until dismissed or another stop: the next
        -- read (`errors`) doesn't answer it.
        stop_error=ui.state("services.running.stop_error",""),
        pending=ui.state("services.running.pending",{} :: any),
        loaded=ui.state("services.running.loaded",false),
        read_at=ui.state("services.running.read_at",0)}
    local loading: {[string]: boolean}={}
    local epochs: {[string]: number}={}
    local function set(state: any, key: string, value: any)
        local next=table.clone(state:peek());next[key]=value;state:set(next)
    end
    local function valid(context: any): boolean
        local current=Model.context(nil,context.project)
        return current~=nil and current.scope.device==context.scope.device and current.root==context.root
    end
    local function refresh(context: any, pressed: number?)
        local id=context.project
        if loading[id] then return end
        if pressed then set(m.errors,id,nil) end
        loading[id]=true
        local epoch=epochs[id] or 0
        local function current(): boolean
            loading[id]=nil
            if next(loading)==nil then m.loaded:set(true) end
            return epoch==(epochs[id] or 0) and valid(context)
        end
        zeron.workbench("ListActiveProjectServices",context,{failed=true}):after(function(rows: any)
            if not current() then return end
            m.read_at:set(os.time())
            set(m.rows,id,{context=context,services=rows})
            set(m.errors,id,nil)
        end,function(err: any)
            if current() then m.refresh_failed=pressed;set(m.errors,id,{context=context,message=Model.message(err)}) end
        end)
    end
    function m.refresh(manual: boolean?)
        local pressed = if manual == true then os.time() else nil
        local projects=zeron.projects()
        for id in projects do
            local entry=m.rows:peek()[id]
            if (not entry or not valid(entry.context)) and not m.errors:peek()[id] then m.loaded:set(false) end
        end
        for id in m.rows:peek() do if not projects[id] then set(m.rows,id,nil);set(m.errors,id,nil) end end
        for id in m.errors:peek() do if not projects[id] then set(m.errors,id,nil) end end
        for id in projects do
            local context=Model.context(nil,id)
            if context then refresh(context,pressed) end
        end
        if next(projects)==nil then m.loaded:set(true) end
    end
    -- Counts, live rows and stop actions share one inventory per update.
    local inventory = ui.computed(function()
        local groups, by_key, count = {}, {}, 0
        for project,entry in m.rows:get() do
            if not valid(entry.context) then continue end
            for _,row in entry.services do
                local key=`{project}:{row.checkoutPath}:{if row.shared then "shared" else "apps"}`
                local group=by_key[key]
                if not group then
                    group={key=key,context=entry.context,path=row.checkoutPath,shared=row.shared,rows={},by_terminal={}}
                    by_key[key]=group;table.insert(groups,group)
                end
                table.insert(group.rows,row)
                group.by_terminal[row.run.terminal.id] = row
                -- (One that failed is listed, and isn't running.)
                if row.run.status~="failed" then count += 1;group.up=true end
            end
        end
        table.sort(groups,function(a: any,b: any): boolean
            if a.context.name~=b.context.name then return a.context.name<b.context.name end
            if a.context.project~=b.context.project then return a.context.project<b.context.project end
            if a.path~=b.path then return a.path<b.path end
            return a.key<b.key
        end)
        local checkouts = 0
        for _,group in groups do if group.up then checkouts += 1 end end
        return {groups=groups, by_key=by_key, count=count, checkouts=checkouts}
    end)
    function m.groups(): {any} return inventory:get().groups end
    function m.count(): number return inventory:get().count end
    function m.checkouts(): number return inventory:get().checkouts end
    function m.group(key: string): any
        return inventory:get().by_key[key] or {rows={}, by_terminal={}}
    end
    function m.stop(context: any,row: any)
        local terminal=row.run.terminal and row.run.terminal.id
        if not terminal or m.pending:peek()[terminal] then return end
        local id=context.project
        epochs[id]=(epochs[id] or 0)+1
        set(m.pending,terminal,true);m.stop_error:set("")
        zeron.workbench("StopActiveProjectService",context,{terminalId=terminal}):after(function(_rows: any)
            epochs[id]=(epochs[id] or 0)+1
            local entry=m.rows:peek()[id]
            if valid(context) and entry then
                local rows={}
                for _,current in entry.services do
                    if current.run.terminal.id~=terminal then table.insert(rows,current) end
                end
                set(m.rows,id,{context=context,services=rows})
            end
            set(m.pending,terminal,nil)
            refresh(context)
        end,function(err: any)
            epochs[id]=(epochs[id] or 0)+1
            set(m.pending,terminal,nil);m.stop_error:set(`{context.name}: {Model.message(err)}`)
        end)
    end
    function m.stop_group(group: any)
        for _,row in group.rows do m.stop(group.context,row) end
    end
    return m
end
