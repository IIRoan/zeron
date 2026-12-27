--!strict
local Button = require("@ds/button")
local IconButton = require("@ds/icon_button").IconButton
local FadeText = require("@ds/fade_text")
local StatusGlyph = require("@ds/status_glyph")
local PaneChrome = require("@ds/pane")
local EmptyState = require("@ds/empty_state")
local Project = require("./fork_project")
local ContextMenu = require("./ui/context_menu")
local TextField = require("@ds/text_field")
local fm = require("./fork_motion")
local Notice = require("./fork_notice")
local Banner = require("@ds/banner")
local Icon = require("@ds/icon")
local Tooltip = require("@ds/tooltip")

-- The rows' columns after the command, and what makes room as the pane narrows.
local STATUS,PORT,CPU,MEMORY,MORE=88,56,48,64,24
return function(zeron: any, Model: any)
    local editors = require("./editor")(zeron,Model)
    local Log = require("./log")(zeron,Model)
    local Pane = ui.component(function(p: any): Node
        local m = Model.get(p.context)
        local box = ui.ref()
        local editor_kind = ui.use_state("services")
        local terminal = ui.use_state(nil :: any)
        local output_error = ui.use_state("")
        local output_key = ""
        local filter=ui.use_state("")
        -- The actions menu, opened by its button as upstream's ⋯ menus are
        -- (the menu's `open`): under it, its first item lit for the keys.
        local actions_open=ui.use_state(false)
        ui.after(0,function() m.refresh() end)
        ui.every(2000,function() if Project.showing(zeron,box) then m.refresh();m.measure() end end)
        local function wide(): boolean return (box.width or 0)>=560 end
        local function roomy(): boolean return (box.width or 0)>=440 end
        local function selected_run(): any?
            return m.run(m.selected:get())
        end
        local function edit(kind: string)
            editor_kind:set(kind);m.error:set("");m.editor:set(true)
        end
        local function service_menu(service: any): {any}
            local id=service.id
            -- Running, or on its way: Stop ends a start too.
            local running=m.going(id)
            local busy=m.busy(id)
            -- (Its own start still under way: Stop cancels it.)
            local stoppable=m.can_stop(id)
            local items={
                {label="Start",icon="action-play",disabled=busy or running,on_select=function() m.control("start",id) end},
                {label="Stop",icon="stop",disabled=not stoppable and (busy or not running),on_select=function() m.control("stop",id) end},
                {label="Restart",icon="refresh",disabled=busy,on_select=function() m.control("restart",id) end},
                {separator=true},
                {label="Show output",icon="terminal",on_select=function() m.selected:set(id) end},
                {label=if Model.database(service) then "Database settings" else "Service settings",icon="settings",on_select=function()
                    m.selected:set(id);edit(if Model.database(service) then "databases" else "services")
                end},
            }
            if p.panel and p.context.session then
                table.insert(items,6,{label="Open log in the dock",icon="document",on_select=function() Log.open(p.panel,p.context,service) end})
            end
            return items
        end
        local function ink(id: string): string
            local run=m.run(id)
            if run and (run.status=="failed" or run.readiness=="notReady") then return "$danger" end
            if m.service_busy(id) then return "$warning" end
            return if Model.known_up(run) then "$success" else "$text.tertiary"
        end
        -- (Words are quiet beside their dot, which has the colour; a
        -- failure's are red too.)
        local function label_ink(id: string): string
            local tone=ink(id)
            return if tone=="$danger" then tone else "$text.tertiary"
        end
        local function glyph(id: string): Node
            return StatusGlyph {kind=function(): any
                local run=m.run(id)
                if m.service_busy(id) then return "working" end
                if run and (run.status=="failed" or run.readiness=="notReady") then return "failed" end
                return if Model.known_up(run) then "running" else "idle"
            end}
        end
        local function checkout_name(): string
            return if p.context.scope.cwd==p.context.root then "main checkout" else string.match(p.context.scope.cwd,"([^/]+)/*$") or p.context.scope.cwd
        end
        ui.effect(function()
            local id=m.selected:get()
            local run=m.run(id)
            local key=if run and run.terminal then `{id}:{run.terminal.id}` else ""
            if key==output_key then return end
            output_key=key;terminal:set(nil);output_error:set("")
            if key~="" then
                m.call("ProjectServiceTerminal",{serviceId=id}):after(function(value: any)
                    if output_key==key then terminal:set(value) end
                end,function(e: any) if output_key==key then output_error:set(Model.message(e)) end end)
            end
        end)
        local visible=ui.computed(function()
            local snapshot=m.snapshot:get();local list={};local q=string.lower(filter:get())
            for _,service in (snapshot and snapshot.config.services) or {} do
                if q=="" or string.find(string.lower(service.name .. " " .. service.command),q,1,true) then table.insert(list,service) end
            end
            return list
        end)
        local function part(shared: boolean): () -> {any}
            return function()
                local out={}
                for _,service in visible:get() do if Model.database(service)==shared then table.insert(out,service) end end
                return out
            end
        end
        local apps,shared=ui.computed(part(false)),ui.computed(part(true))
        local rows: {[string]: any}={}
        local function step(e: any): boolean
            if e.cmd or e.ctrl or e.alt then return false end
            local key=string.lower(e.key)
            -- (As drawn: this checkout's, then the shared.)
            local list=table.clone(apps:peek());for _,service in shared:peek() do table.insert(list,service) end
            if #list==0 then return false end
            local n=table.find({"arrowdown","arrowup","home","end"},key);if not n then return false end
            local at=1;for i,service in list do if service.id==m.selected:peek() then at=i end end
            at=if key=="home" then 1 elseif key=="end" then #list else math.clamp(at+(if key=="arrowdown" then 1 else -1),1,#list)
            local id=list[at].id;m.selected:set(id)
            if rows[id] then rows[id]:focus() end
            return true
        end
        local function reason(service: any): string
            return if m.service_busy(service.id) then "" else Model.reason(m.run(service.id))
        end
        -- A draft in the chat's message box: read, changed and sent by the person.
        local asking=ui.use_state("")
        local function ask(service: any)
            if asking:peek()~="" then return end
            asking:set(service.id)
            local said=`The service “{service.name}” failed in {checkout_name()}: {reason(service)}\n\nIt runs \`{service.command}\`. Find out why and fix it.`
            local function draft(log: string)
                asking:set("")
                zeron.compose(if log=="" then said else `{said}\n\nThe end of its output:\n\n\`\`\`\`\n{log}\n\`\`\`\``,{session=p.context.session})
            end
            local function without() draft("") end
            -- Its terminal's bridge prints what the engine kept of it, and
            -- leaves once its own input ends: a second is time for all of it.
            m.call("ProjectServiceTerminal",{serviceId=service.id}):after(function(value: any)
                zeron.run("sh",{"-c",`sleep 1 | {value.command} | tail -n 200`},{timeout=10}):after(function(result: any)
                    draft(Model.last_lines(result.stdout or "",40))
                end,without)
            end,without)
        end
        -- App services running in other checkouts: only where each keeps a
        -- group of its own. Read as this shows and as its own services change.
        local others=ui.use_state({} :: {any})
        local others_open=ui.use_state(false)
        local function read_others()
            zeron.workbench("ListActiveProjectServices",p.context,{}):after(function(rows: any)
                local list={}
                for _,row in rows or {} do
                    if not row.shared and row.checkoutPath~=p.context.scope.cwd then table.insert(list,row) end
                end
                table.sort(list,function(a: any,b: any): boolean
                    if a.checkoutPath~=b.checkoutPath then return a.checkoutPath<b.checkoutPath end
                    return a.name<b.name
                end)
                others:set(list)
            end,function() end)
        end
        local statuses=ui.computed(function(): string
            local out={};local snapshot=m.snapshot:get()
            if snapshot then table.insert(out,tostring(#snapshot.config.services)) end
            for _,run in (snapshot and snapshot.runs) or {} do table.insert(out,`{run.serviceId}={run.status}`) end
            return table.concat(out," ")
        end)
        ui.effect(function()
            statuses:get();local snapshot=m.snapshot:peek()
            if snapshot and #snapshot.config.services>0 then ui.after(0,read_others) end
        end)
        local function other_name(path: string): string
            return if path==p.context.root then "Main checkout" else string.match(path,"([^/]+)/*$") or path
        end
        local function other_row(row: any): Node
            local id=row.run.terminal and row.run.terminal.id
            return ui.row {class="other-service",w_full=true,h="$zeron.size.row",px="$space.2",gap="$space.2",items="center",
                StatusGlyph {kind=if Model.known_up(row.run) then "running" else "working"},
                ui.text {row.name,literal=true,shrink=0,max_w=200,truncate=true,color="$text.primary",text_size="$font.size.md"},
                FadeText {other_name(row.checkoutPath),literal=true,grow=1,text_size="$font.size.sm",color="$text.tertiary",tooltip=row.checkoutPath},
                Button {"Stop",label=`Stop {row.name} in {other_name(row.checkoutPath)}`,tone="ghost",size="sm",disabled=id==nil,on_click=function()
                    zeron.workbench("StopActiveProjectService",p.context,{terminalId=id}):after(read_others,function(e: any)
                        m.began,m.quiet=os.time(),nil;m.error:set(Model.message(e));read_others()
                    end)
                end}}
        end
        local function column(text: string | () -> string,w: number,right: boolean?,ink: any?,mono: boolean?): Node
            return ui.text {text,literal=true,w=w,shrink=0,truncate=true,tabular=true,align=if right then "end" else nil,
                font=if mono then "$font.mono" else nil,text_size="$font.size.sm",color=ink or "$text.tertiary"}
        end
        -- A web server's port opens it in the panel's browser. (Another
        -- device's isn't this one's localhost: only said.)
        local function here(): boolean
            for _,d in zeron.devices():get() or {} do if d.id==p.context.scope.device then return d.here~=false end end
            return true
        end
        local function port(id: string): Node
            return ui.div {w=PORT,shrink=0,ui.presence(function(): string
                local run=m.run(id);return if run and Model.active(run) and run.ports and run.ports[1] then tostring(run.ports[1]) else ""
            end,function(number: string): Node
                if number=="" then return column("–",PORT) end
                if not p.panel or not here() then return column(`:{number}`,PORT,false,"$text.secondary",true) end
                return ui.button {label=`Open localhost:{number}`,h=20,px=0,border=0,bg="#00000000",justify="start",color="$accent",hover={color="$accent.hover"},
                    font="$font.mono",text_size="$font.size.sm",tooltip=`Open localhost:{number}`,
                    on_click=function() p.panel.open_tab {kind="browser",title=`:{number}`,data={url=`http://localhost:{number}`}} end,
                    ui.text {`:{number}`,literal=true}}
            end)}
        end
        local function usage(id: string,key: string): any
            local run=m.run(id);local now=m.usage:get()[id]
            return if now and Model.active(run) then now[key] else nil
        end
        local function service_row(service: any): Node
            local id=service.id
            local more=ui.use_state(false)
            local function failed(): boolean return reason(service)~="" end
            return ui.column {w_full=true,
                ContextMenu {w_full=true,open=more,items=function() return service_menu(service) end,
                    ui.div {w_full=true,rounded="$radius.md",bg=function() return if failed() then "$zeron.tone.danger.wash" else "#00000000" end,
                    Project.choice(function() return m.selected:get()==id end,{label=service.name,min_w=0,h="$zeron.size.row",
                        pl="$space.2",pr=0,gap="$space.2",
                        on_mount=function(el: any) rows[id]=el end,
                        on_click=function() m.selected:set(id) end,
                        glyph(id),
                        ui.text {service.name,literal=true,shrink=0,w=function() return if wide() then 112 else nil end,max_w=200,truncate=true,color="$text.primary",text_size="$font.size.md"},
                        FadeText {service.command,literal=true,grow=1,min_w=0,font="$font.mono",text_size="$font.size.sm",color="$text.tertiary"},
                        column(function() return m.service_label(id) end,STATUS,false,function() return label_ink(id) end),
                        ui.show(roomy,port(id)),
                        ui.show(wide,column(function() local n=usage(id,"cpu");return if n then `{math.floor(n+0.5)}%` else "–" end,CPU,true)),
                        ui.show(wide,column(function() return Model.bytes(usage(id,"memory")) end,MEMORY,true)),
                        IconButton {icon="more-horizontal",label=`Actions for {service.name}`,size="sm",on_click=function() m.selected:set(id);more:set(not more:peek()) end}})}},
                -- (Why it failed, always in sight, with what helps.)
                ui.show(failed,ui.row {class="service-reason",w_full=true,h="$zeron.size.row",pl=ui.raw(32,"under the service's name"),pr="$space.1",gap="$space.2",items="center",
                    FadeText {function() return reason(service) end,literal=true,grow=1,font="$font.mono",text_size="$font.size.sm",color="$danger",
                        tooltip=Tooltip {function() return reason(service) end}},
                    if p.context.session then Button {"Ask the agent",tone="ghost",size="sm",busy=function() return asking:get()==id end,on_click=function() ask(service) end} else nil,
                    Button {"Restart",label=`Restart {service.name}`,tone="secondary",size="sm",disabled=function() return m.busy(id) end,on_click=function() m.control("restart",id) end}}),
            }
        end
        local function columns(): Node
            return ui.show(wide,ui.row {id="services-columns",w_full=true,h="$zeron.size.row",pl=ui.raw(32,"over the services' names"),gap="$space.2",items="center",
                column("Service",112),ui.text {"Command",grow=1,min_w=0,text_size="$font.size.sm",color="$text.tertiary"},
                column("Status",STATUS),column("Port",PORT),column("CPU",CPU,true),column("Memory",MEMORY,true),ui.div {w=MORE,shrink=0}})
        end
        local function heading(title: () -> string,where: string): Node
            return ui.row {w_full=true,h="$zeron.size.row",px="$space.2",gap="$space.2",items="center",
                ui.text {title,literal=true,shrink=0,text_size="$font.size.sm",weight="$font.weight.medium",color="$text.secondary"},
                FadeText {where,literal=true,grow=1,text_size="$font.size.sm",color="$text.tertiary",tooltip=where}}
        end
        local function service_list(): Node
            local function height(): number
                local failed=0
                for _,service in visible:get() do if reason(service)~="" then failed+=1 end end
                local lines=#visible:get()+failed+(if #apps:get()>0 then 1 else 0)+(if #shared:get()>0 then 1 else 0)
                    +(if wide() then 1 else 0)
                    +(if #others:get()>0 then 1+(if others_open:get() then #others:get() else 0) else 0)
                return math.min(math.max(lines,1)*(ui.theme.get("zeron.size.row") :: number)+8,math.max(120,(box.height or 600)*0.5))
            end
            return ui.scroll {id="services-list",w_full=true,shrink=0,h=height,on_key=step,border_sides={0,0,1,0},border_color="$border",
                ui.column {w_full=true,p="$space.1",
                    columns(),
                    ui.show(function() return #apps:get()>0 end,heading(function() return `This checkout · {checkout_name()}` end,p.context.scope.cwd)),
                    -- (Services added, removed or filtered slide into place.)
                    fm.each(apps,function(service: any): string return service.id end,service_row),
                    ui.show(function() return #shared:get()>0 end,heading(function() return "Shared by every checkout" end,"runs in the main checkout")),
                    fm.each(shared,function(service: any): string return service.id end,service_row),
                    ui.show(function() return #others:get()>0 end,ui.button {id="services-others",w_full=true,h="$zeron.size.row",px="$space.2",gap="$space.2",items="center",justify="start",
                        rounded="$radius.md",border=0,bg="#00000000",hover={bg="$hover"},label="Other checkouts",expanded=function() return others_open:get() end,
                        on_click=function() others_open:toggle();if others_open:peek() then read_others() end end,
                        ui.text {"Other checkouts",shrink=0,text_size="$font.size.sm",weight="$font.weight.medium",color="$text.secondary"},
                        ui.text {function() return `{#others:get()} running` end,literal=true,grow=1,min_w=0,text_size="$font.size.sm",color="$text.tertiary"},
                        ui.presence(function() return if others_open:get() then "alt-arrow-up" else "alt-arrow-down" end,function(name: string): Node
                            return ui.div {color="$text.tertiary",Icon {name=name :: any,size=12}} end)}),
                    ui.show(function() return others_open:get() end,ui.each(others,other_row,{key=function(row: any): string return `{row.checkoutPath}:{row.run.serviceId}` end})),
                    fm.show(function() return #visible:get()==0 end,ui.text {"No matching services",px="$space.2",py="$space.1",wrap=true,color="$text.tertiary",text_size="$font.size.md"})}}
        end
        local function output(): Node
            return ui.column {w_full=true,h_full=true,grow=1,min_w=0,min_h=0,
                fm.show(function() local s=m.snapshot:get();return s~=nil and #s.config.services>0 end,
                ui.row {id="service-output-toolbar",w_full=true,h="$zeron.size.bar",shrink=0,pl="$space.4",pr="$space.2",gap="$space.2",items="center",border_sides={0,0,1,0},border_color="$border",
                    FadeText {function() local s=m.selected_service();return if s then s.name else "Output" end,grow=1,weight="$font.weight.medium",text_size="$font.size.sm"},
                    -- What the engine says of the run (why it failed, a readiness
                    -- check's answer). The stopped view says it itself.
                    Notice {id="service-run-message",items=function()
                        local run=selected_run()
                        if terminal:get()==nil or not run or (run.message or "")=="" then return {} end
                        local tone=ink(m.selected:get())
                        return {{title=m.service_label(m.selected:get()),body=run.message,
                            tone=if tone=="$danger" then "danger" elseif tone=="$warning" then "warning" else "neutral"}}
                    end},
                    ui.show(function() return terminal:get()~=nil end,
                        ui.text {function() return m.service_label(m.selected:get()) end,text_size="$font.size.xs",color=function() return label_ink(m.selected:get()) end}),
                    Button {function() return if m.going(m.selected:get()) then "Stop" else "Start" end,size="sm",tone="secondary",
                        busy=function() local id=m.selected:get();return m.pending:get()["*"]~=nil or (m.pending:get()[id]~=nil and not m.can_stop(id)) end,
                        disabled=function() local id=m.selected:get();return id=="" or (m.busy(id) and not m.can_stop(id)) end,
                        on_click=function() local id=m.selected:peek();m.control(if m.going(id) then "stop" else "start",id) end},
                    if p.panel and p.context.session then IconButton {icon="document",label="Open log in the dock",size="sm",disabled=function() return m.selected:get()=="" end,
                        on_click=function() local s=m.selected_service();if s then Log.open(p.panel,p.context,s) end end} else nil,
                    IconButton {icon="refresh",label="Restart service",size="sm",disabled=function() return m.selected:get()=="" or m.busy(m.selected:get()) end,
                        on_click=function() m.control("restart",m.selected:peek()) end},
                    IconButton {icon="settings",label="Selected service settings",size="sm",disabled=function() return m.selected:get()=="" end,
                        on_click=function() local s=m.selected_service();if s then edit(if Model.database(s) then "databases" else "services") end end},
                }),
                ui.presence(function()
                    local snapshot=m.snapshot:get()
                    if not snapshot then return if m.error:get()=="" then "loading" else "failed" end
                    if #snapshot.config.services==0 then return "empty" end
                    local t=terminal:get()
                    return if t then `terminal:{t.id}` else "stopped"
                end,function(kind: string): Node
                    if kind=="loading" then return ui.row {grow=1,w_full=true,justify="center",items="center",ui.div {Project.loading("Loading services…")}} end
                    if kind=="failed" then return EmptyState {icon="danger-triangle",size="sm",fill=true,title="Couldn't read this project's services",body=function() return m.error:get() end,
                        action={label="Try again",on_click=function() m.error:set("");m.refresh() end}} end
                    if kind=="empty" then return EmptyState {icon="terminal",size="sm",fill=true,title="Run your project here",
                        body="Add the commands you use for development, then start them together.",
                        action={label="Add a service",on_click=function() edit("services") end}} end
                    local t=terminal:peek()
                    if t then
                        local term=(ui :: any).term(`services:{p.context.key}:{t.id}`,{command=t.command,cwd="~"})
                        return (ui :: any).terminal {id="service-output",term=term,label="Service output",relative=true,w_full=true,grow=1,min_h=0}
                    end
                    return ui.column {id="service-stopped",w_full=true,grow=1,items="center",justify="center",gap="$space.2",p="$space.4",
                        ui.div {EmptyState {icon="terminal",size="sm",
                            -- (Failed, or waiting for what it starts after: said, not "stopped".)
                            title=function()
                                local s=m.selected_service();if not s then return "Select a service" end
                                local label=m.service_label(s.id)
                                return if label=="Stopped" then `{s.name} is stopped` else `{s.name} · {label}`
                            end,
                            body=function()
                                local run,s=selected_run(),m.selected_service()
                                local why=if output_error:get()~="" then output_error:get() elseif run then run.message or (if run.exitCode~=nil then `Exit code {run.exitCode}` else "") else ""
                                local command=if s then s.command else ""
                                return if why=="" then command else `{why}\n{command}`
                            end}},
                    }
                end,fm.swap {w_full=true,grow=1,min_h=0}),
            }
        end
        local filtering=ui.use_state(false)
        local function all_running() zeron.open {page="project-services/running-services"} end
        -- A project of databases alone has nothing else to stop.
        local function stop_all() m.control(if #apps:peek()>0 then "stop-worktree" else "stop",nil) end
        local moved=Model.moved(p.context)
        return ui.column {ref=box,id="project-services",w_full=true,h_full=true,min_h=0,
            PaneChrome.Toolbar {
                ui.text {checkout_name,literal=true,shrink=1,min_w=0,truncate=true,text_size="$font.size.sm",weight="$font.weight.medium",color="$text.primary"},
                ui.show(roomy,PaneChrome.Meta {function()
                    local all,up,failed=m.counts();if all==0 then return "" end
                    return `{all} {if all==1 then "service" else "services"} · {up} running` .. (if failed>0 then ` · {failed} failed` else "")
                end}),
                PaneChrome.Space(),
                Notice {id="services-problem",items=function()
                    if m.snapshot:get() and m.error:get() ~= "" and m.error:get() == m.activation_error and not m.asked() then
                        return {{title="Couldn't start the services",body=m.error:get(),dismiss=function() m.error:set("") end}}
                    end
                    return if m.snapshot:get() then Project.problem(m,"Couldn't change the services","Couldn't refresh the services") else {}
                end,
                    -- (The editor over this says its own.)
                    eager=function() return (m.asked() or m.refresh_failed~=nil) and not m.editor:get() end,
                    since=function() return if m.asked() then m.began else m.refresh_failed end},
                IconButton {icon="search",label="Filter services",size="sm",selected=function() return filtering:get() end,on_click=function()
                    filtering:toggle();if not filtering:peek() then filter:set("") end
                end},
                ui.show(function() return (box.width or 0)>=560 end,Button {"Edit services",tone="ghost",size="sm",on_click=function() edit("services") end}),
                ui.show(function() return (box.width or 0)>=560 end,Button {"All running",tone="ghost",size="sm",on_click=all_running}),
                -- (Everything up: there's nothing to start.)
                ui.presence(function(): string
                    local all,up=m.counts()
                    return if not roomy() or all==0 then "" elseif up==all then "stop" else "start"
                end,function(kind: string): Node
                    if kind=="stop" then return Button {"Stop all",tone="secondary",size="sm",disabled=function() return m.busy(nil) end,tooltip="Shared databases keep running",on_click=stop_all} end
                    return if kind=="start" then Button {"Start all",tone="secondary",size="sm",disabled=function() return m.busy(nil) end,on_click=function() m.control("start",nil) end} else ui.div {}
                end,{shrink=0}),
                ContextMenu {open=actions_open,label="Service actions",items=function() return {
                    {label="Start all",icon="action-play",disabled=m.busy(nil),on_select=function() m.control("start",nil) end},
                    {label="Stop app services",icon="stop",disabled=m.busy(nil),on_select=function() m.control("stop-worktree",nil) end},
                    {label="Stop all, including databases",icon="stop",disabled=m.busy(nil),on_select=function() m.control("stop",nil) end},
                    {label="Restart all",icon="refresh",disabled=m.busy(nil),on_select=function() m.control("restart",nil) end},
                    {separator=true},
                    {label="Edit services…",icon="settings",on_select=function() edit("services") end},
                    {label="All running services",icon="widget",on_select=all_running},
                    {label="Shared databases",icon="remote-server",on_select=function() edit("databases") end},
                    -- (From a linked checkout, opened on that checkout's page: worktrees.luau.)
                    {label="Project settings…",icon="worktree",on_select=function()
                        Model.landing:set(if p.context.scope.cwd~=p.context.root then p.context.scope.cwd else "")
                        zeron.open {settings=`project:{p.context.project}`}
                    end},
                    {label="Refresh",icon="refresh",on_select=function() m.refresh(true);read_others() end},
                } end,
                    IconButton {icon="more-horizontal",label="Service actions",size="sm",on_click=function() actions_open:set(not actions_open:peek()) end},
                },
            },
            -- (Selecting a chat hands the services to its checkout (init.luau).
            -- Said once, where they went; never a poll's news.)
            ui.show(function() return moved:get()~=nil end,ui.div {w_full=true,Banner.Banner {edge=true,tone="neutral",
                title=function() local at=moved:get();return if at then `Moved here from {at.from}` else "" end,
                body="One checkout runs app services at a time.",
                actions={{label="One group per worktree",on_click=function() Model.parallel(p.context,m) end}},
                on_dismiss=function() moved:set(nil) end}}),
            ui.show(function() return filtering:get() end,ui.div {w_full=true,p="$space.2",TextField {value=filter,placeholder="Filter services",size="sm",w_full=true,autofocus=true}}),
            ui.show(function() local s=m.snapshot:get();return s~=nil and #s.config.services>0 end,service_list()),
            ui.column {w_full=true,grow=1,min_h=0,output()},
            editors.Editor {model=m,kind=function() return editor_kind:get() end},
        }
    end)
    local View = ui.component(function(p: any): Node
        local project=ui.persist("services.selected_project","")
        local function chosen(): string?
            if p.project then return p.project end
            local list=zeron.projects()
            if list[project:get()] then return project:get() end
            local ids={};for id in list do table.insert(ids,id) end;table.sort(ids)
            return ids[1]
        end
        local context = ui.computed(function() return Model.context(p.session,chosen()) end)
        return ui.column {w_full=true,h_full=true,min_h=0,
            -- Services remains independent of the layout's popup styling.
            theme={ ["zeron.menu.tint"]="alpha({zeron.menu.solid}, 1)", ["zeron.menu.blur"]=0,
                ["menu.bg"]="{zeron.menu.tint}" },
            ui.presence(function()
                local c = context:get()
                return if c then c.key else ""
            end,function(key: string): Node
                if key=="" then return EmptyState {icon="terminal",size="sm",fill=true,title="No project open",body="Choose a project to manage its services."} end
                return Pane {context=context:peek(),panel=p.panel}
            end,fm.swap {w_full=true,grow=1,min_h=0}),
        }
    end)
    return View, editors.Setup
end
