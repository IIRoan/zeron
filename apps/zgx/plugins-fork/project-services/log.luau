--!strict
-- One service's output, as a tab of the shell dock. It watches: what's typed there goes nowhere (the bridge's `--watch`), and closing
-- the tab lets go of the watching alone. The service is stopped in Services.
local EmptyState = require("@ds/empty_state")
local Project = require("./fork_project")
local fm = require("./fork_motion")

return function(zeron: any,Model: any)
    local M={KIND="service-log"}
    local views=0
    -- (A badge goes by the kind of tab, in letters, digits, - and _: each service's has one of its own.)
    local function badge_kind(id: string): string
        return `{M.KIND}-{(string.gsub(id,"[^%w_-]","-"))}`
    end
    function M.open(panel: any,context: any,service: any)
        panel.open_tab {kind=M.KIND,title=service.name,icon="document",
            data={key=`service:{service.id}`,service=service.id,badge_kind=badge_kind(service.id),session=context.session,project=context.project}}
    end
    -- What its tab says of it.
    local function dot(m: any,id: string): string?
        local run=m.run(id)
        if run and (run.status=="failed" or run.readiness=="notReady") then return "failed" end
        return if Model.known_up(run) then "running" else nil
    end
    -- Beside the dock's tabs while one of them is a log: how the services go, tabs not in front too.
    local Watching=ui.component(function(p: any): Node
        local m=Model.get(p.context)
        ui.after(0,function() m.refresh() end)
        ui.every(2000,function() if zeron.window(true).shown then m.refresh() end end)
        ui.effect(function()
            local snapshot=m.snapshot:get();if not snapshot then return end
            for _,service in snapshot.config.services do
                local now=dot(m,service.id)
                zeron.badge(p.context.session,badge_kind(service.id),if now then {dot=now} else nil)
            end
        end)
        return ui.div {hidden=true}
    end)
    -- (The chat's project may be told only after this is drawn, as the app starts.)
    M.Watch=ui.component(function(p: any): Node
        local context=ui.computed(function() return Model.context(p.session,nil) end)
        return ui.presence(function(): string
            local c=context:get()
            return if c then c.key else ""
        end,function(key: string): Node
            local c=context:peek()
            return if key=="" or not c then ui.div {hidden=true} else Watching {context=c}
        end)
    end)
    M.Log=Project.panel(Model,ui.component(function(p: any): Node
        local id,context=p.service,p.context
        local m=Model.get(context)
        local box=ui.ref()
        local terminal=ui.use_state(nil :: any)
        local problem=ui.use_state("")
        local read=""
        ui.after(0,function() m.refresh() end)
        ui.every(2000,function() if Project.showing(zeron,box) then m.refresh() end end)
        -- (Started again, it has another terminal: followed.)
        ui.effect(function()
            local run=m.run(id);local now=if run and run.terminal then run.terminal.id else ""
            if now==read then return end
            read=now;terminal:set(nil);problem:set("")
            if now~="" then
                m.call("ProjectServiceTerminal",{serviceId=id,watch=true}):after(function(value: any)
                    if read==now then terminal:set(value) end
                end,function(e: any) if read==now then problem:set(Model.message(e)) end end)
            end
        end)
        local function service(): any
            local snapshot=m.snapshot:get()
            for _,s in (snapshot and snapshot.config.services) or {} do if s.id==id then return s end end
            return nil
        end
        return ui.column {ref=box,id="service-log",w_full=true,h_full=true,grow=1,min_h=0,
            ui.presence(function(): string
                local t=terminal:get()
                if t then return `terminal:{t.id}` end
                local snapshot=m.snapshot:get()
                if not snapshot then return "loading" end
                return if service() then "stopped" else "gone"
            end,function(which: string): Node
                if which=="loading" then return ui.row {grow=1,w_full=true,justify="center",items="center",ui.div {Project.loading("Loading services…")}} end
                if which=="gone" then return EmptyState {icon="document",size="sm",fill=true,title="This service is no longer set up"} end
                local t=terminal:peek()
                if which~="stopped" and t then
                    -- (One of its own each time it's shown, let go with it: a kept one would watch until the app quits.)
                    views+=1
                    local term=(ui :: any).term(`service-log:{context.key}:{t.id}:{views}`,{command=t.command,cwd="~"})
                    ui.on_cleanup(function() term:close() end)
                    return ui.column {w_full=true,grow=1,min_h=0,px="$space.2",pt="$space.2",
                        (ui :: any).terminal {id="service-log-output",term=term,
                            label="Service output",relative=true,w_full=true,grow=1,min_h=0}}
                end
                return EmptyState {icon="document",size="sm",fill=true,
                    title=function() local s=service();return if s then `{s.name} · {m.service_label(id)}` else "" end,
                    body=function()
                        local run=m.run(id)
                        return if problem:get()~="" then problem:get() elseif run and run.message then run.message else ""
                    end,
                    action={label="Start",on_click=function() m.control("start",id) end}}
            end,fm.swap {w_full=true,grow=1,min_h=0}),
        }
    end),"document")
    return M
end
