--!strict
local Button = require("@ds/button")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local FadeText = require("@ds/fade_text")
local Status = require("@ds/status")
local EmptyState = require("@ds/empty_state")
local Project = require("./fork_project")
local ContextMenu = require("./ui/context_menu")
local TextField = require("@ds/text_field")
local fm = require("./fork_motion")
local Dialog = require("@ds/dialog")
local Notice = require("./fork_notice")

return function(zeron: any, Model: any, Running: any?)
    Running = Running or require("./running")(zeron,Model)
    local editors = require("./editor")(zeron,Model)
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
        local running_open=ui.use_state(false)
        ui.after(0,function() m.refresh() end)
        ui.every(2000,function() if Project.showing(zeron,box) then m.refresh() end end)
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
            return {
                {label="Start",icon="action-play",disabled=busy or running,on_select=function() m.control("start",id) end},
                {label="Stop",icon="stop",disabled=not stoppable and (busy or not running),on_select=function() m.control("stop",id) end},
                {label="Restart",icon="refresh",disabled=busy,on_select=function() m.control("restart",id) end},
                {separator=true},
                {label="Show output",icon="terminal",on_select=function() m.selected:set(id) end},
                {label=if Model.database(service) then "Database settings" else "Service settings",icon="settings",on_select=function()
                    m.selected:set(id);edit(if Model.database(service) then "databases" else "services")
                end},
            }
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
        local function dot(id: string): Node
            return ui.div {w=10,h=10,shrink=0,items="center",justify="center",aria_hidden=true,
                ui.presence(function()
                    return if m.service_busy(id) then "busy" else "idle"
                end,function(kind: string): Node
                    if kind=="busy" then return Status.Spinner {size=10,ink="$warning"} end
                    return ui.div {w=7,h=7,rounded="$radius.full",bg=function() return ink(id) end}
                end,fm.swap()),
            }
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
        local rows: {[string]: any}={}
        local function step(e: any): boolean
            if e.cmd or e.ctrl or e.alt then return false end
            local key=string.lower(e.key);local list=visible:peek();if #list==0 then return false end
            local n=table.find({"arrowdown","arrowup","home","end"},key);if not n then return false end
            local at=1;for i,service in list do if service.id==m.selected:peek() then at=i end end
            at=if key=="home" then 1 elseif key=="end" then #list else math.clamp(at+(if key=="arrowdown" then 1 else -1),1,#list)
            local id=list[at].id;m.selected:set(id)
            if rows[id] then rows[id]:focus() end
            return true
        end
        local function service_list(wide: boolean): Node
            return ui.column {id="services-sidebar",w=if wide then 220 else nil,w_full=not wide,h_full=wide,
                h=if wide then nil else function() return math.min(250,math.max(96,#visible:get()*46+48)) end,
                min_h=0,shrink=0,border_sides=if wide then {0,1,0,0} else {0,0,1,0},border_color="$border.subtle",
                ui.div {w_full=true,p="$space.2",TextField {value=filter,placeholder="Filter services",size="sm",w_full=true}},
                ui.scroll {id="services-list",w_full=true,grow=1,min_h=0,on_key=step,
                    ui.column {w_full=true,p="$space.1",gap="$space.1",
                        -- (Services added, removed or filtered slide into place.)
                        fm.each(visible,function(service: any): string return service.id end,function(service: any): Node
                            return ContextMenu {w_full=true,items=function() return service_menu(service) end,
                                Project.choice(function() return m.selected:get()==service.id end,{label=service.name,min_w=0,h=42,
                                    px="$space.2",gap="$space.2",
                                    on_mount=function(el: any) rows[service.id]=el end,
                                    on_click=function() m.selected:set(service.id) end,
                                    ui.column {grow=1,min_w=0,gap="$space.1",
                                        ui.row {w_full=true,items="center",gap="$space.2",
                                            dot(service.id),FadeText {service.name,literal=true,grow=1,weight="$font.weight.medium",text_size="$font.size.sm"},
                                            if Model.database(service) then ui.text {"Shared",text_size="$font.size.xs",color="$text.tertiary"} else nil},
                                        ui.row {w_full=true,items="center",gap="$space.2",pl=ui.raw(18,"align status with the service name"),
                                            ui.text {function() return m.service_label(service.id) end,color=function() return label_ink(service.id) end,text_size="$font.size.xs"},
                                            if wide then FadeText {service.command,literal=true,grow=1,font="$font.mono",text_size="$font.size.xs",color="$text.tertiary"} else nil}}})}
                        end),
                        fm.show(function() return #visible:get()==0 end,ui.text {"No matching services",px="$space.2",py="$space.3",wrap=true,color="$text.tertiary",text_size="$font.size.sm"})}}}
        end
        local function output(): Node
            return ui.column {w_full=true,h_full=true,grow=1,min_w=0,min_h=0,
                fm.show(function() local s=m.snapshot:get();return s~=nil and #s.config.services>0 end,
                ui.row {id="service-output-toolbar",w_full=true,h=40,shrink=0,px="$space.3",gap="$space.2",items="center",border_sides={0,0,1,0},border_color="$border.subtle",
                    Icon {name="terminal",size=14,color="$text.tertiary"},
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
                    Button {function() return if m.going(m.selected:get()) then "Stop" else "Start" end,size="xs",tone="secondary",
                        busy=function() local id=m.selected:get();return m.pending:get()["*"]~=nil or (m.pending:get()[id]~=nil and not m.can_stop(id)) end,
                        disabled=function() local id=m.selected:get();return id=="" or (m.busy(id) and not m.can_stop(id)) end,
                        on_click=function() local id=m.selected:peek();m.control(if m.going(id) then "stop" else "start",id) end},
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
        return ui.column {ref=box,id="project-services",w_full=true,h_full=true,min_h=0,
            ui.row {id="services-toolbar",w_full=true,h=40,shrink=0,px="$space.3",gap="$space.2",items="center",border_sides={0,0,1,0},border_color="$border.subtle",
                ui.text {"Services",weight="$font.weight.semibold",text_size="$font.size.sm"},
                ui.div {grow=1,min_w=0,ui.show(function() return (box.width or 0)>=520 end,FadeText {p.context.name,literal=true,w_full=true,text_size="$font.size.xs",color="$text.secondary"})},
                Notice {id="services-problem",items=function()
                    if m.snapshot:get() and m.error:get() ~= "" and m.error:get() == m.activation_error and not m.asked() then
                        return {{title="Couldn't start the services",body=m.error:get(),dismiss=function() m.error:set("") end}}
                    end
                    return if m.snapshot:get() then Project.problem(m,"Couldn't change the services","Couldn't refresh the services") else {}
                end,
                    -- (The editor over this says its own.)
                    eager=function() return (m.asked() or m.refresh_failed~=nil) and not m.editor:get() end,
                    since=function() return if m.asked() then m.began else m.refresh_failed end},
                ui.show(function() return (box.width or 0)>=650 end,ui.text {function()
                    local snapshot=m.snapshot:get();if not snapshot or #snapshot.config.services==0 then return "" end
                    local active=0;for _,run in snapshot.runs do if Model.active(run) then active+=1 end end
                    return `{active}/{#snapshot.config.services} running`
                end,text_size="$font.size.xs",color="$text.secondary"}),
                ui.show(function() return (box.width or 0)>=400 end,Button {"Edit services",tone="ghost",size="xs",on_click=function() edit("services") end}),
                Button {"Running services",tone="ghost",size="xs",on_click=function() running_open:set(true) end},
                ContextMenu {open=actions_open,label="Service actions",items=function() return {
                    {label="Start all",icon="action-play",disabled=m.busy(nil),on_select=function() m.control("start",nil) end},
                    {label="Stop app services",icon="stop",disabled=m.busy(nil),on_select=function() m.control("stop-worktree",nil) end},
                    {label="Stop all, including databases",icon="stop",disabled=m.busy(nil),on_select=function() m.control("stop",nil) end},
                    {label="Restart all",icon="refresh",disabled=m.busy(nil),on_select=function() m.control("restart",nil) end},
                    {separator=true},
                    {label="Edit services…",icon="settings",on_select=function() edit("services") end},
                    {label="Shared databases",icon="remote-server",on_select=function() edit("databases") end},
                    -- (From a linked checkout, opened on that checkout's page: worktrees.luau.)
                    {label="Project settings…",icon="worktree",on_select=function()
                        Model.landing:set(if p.context.scope.cwd~=p.context.root then p.context.scope.cwd else "")
                        zeron.open {settings=`project:{p.context.project}`}
                    end},
                    {label="Refresh",icon="refresh",on_select=function() m.refresh(true) end},
                } end,
                    IconButton {icon="more-horizontal",label="Service actions",size="sm",on_click=function() actions_open:set(not actions_open:peek()) end},
                },
            },
            -- (No "running in another checkout" banner: selecting a chat hands
            -- the services to its checkout (init.luau), and the engine's
            -- snapshot names the checkout asked about, never another.)
            ui.presence(function() return if (box.width or 0)>=580 then "wide" else "narrow" end,function(kind: string): Node
                return (if kind=="wide" then ui.row else ui.column) {w_full=true,grow=1,min_h=0,
                    ui.show(function() local s=m.snapshot:get();return s~=nil and #s.config.services>0 end,service_list(kind=="wide")),output()}
            end,{w_full=true,grow=1,min_h=0}),
            editors.Editor {model=m,kind=function() return editor_kind:get() end},
            Dialog.Sheet {open=running_open,size=640,title="Running services",Running {open=running_open}},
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
                return Pane {context=context:peek()}
            end,fm.swap {w_full=true,grow=1,min_h=0}),
        }
    end)
    return View, editors.Setup
end
