--!strict
-- Running services, everywhere: a card for each checkout with something up or
-- failed in it, and one for each project's shared databases.
local Button=require("@ds/button")
local IconButton=require("@ds/icon_button").IconButton
local Badge=require("@ds/badge").Badge
local Dialog=require("@ds/dialog")
local FadeText=require("@ds/fade_text")
local Icon=require("@ds/icon")
local PaneChrome=require("@ds/pane")
local StatusGlyph=require("@ds/status_glyph")
local Tile=require("@ds/tile")
local Tooltip=require("@ds/tooltip")
local Project=require("./fork_project")
local fm=require("./fork_motion")
local Notice=require("./fork_notice")

return function(zeron: any,Model: any)
    local m=require("./running_model")(zeron,Model)
    return ui.component(function(_: any): Node
        local confirming=ui.use_state(false)
        local box=ui.ref()
        local clock=ui.use_state(os.time())
        local groups=ui.computed(m.groups)
        local errors=ui.computed(function()
            local list={};for id,err in m.errors:get() do table.insert(list,{id=id,context=err.context,message=err.message}) end
            table.sort(list,function(a: any,b: any) return a.context.name<b.context.name end);return list
        end)
        ui.after(0,m.refresh)
        ui.every(3000,function() if Project.showing(zeron,box) then m.refresh() end end)
        ui.every(1000,function() if Project.showing(zeron,box) then clock:set(os.time()) end end)
        local function group_name(g: any): string
            if g.shared then return "Shared databases" end
            return if g.path==g.context.root then "Main checkout" else string.match(g.path,"([^/]+)/*$") or g.path
        end
        local function busy(g: any): boolean
            for _,row in m.group(g.key).rows do if m.pending:get()[row.run.terminal.id] then return true end end
            return false
        end
        local function device(id: string): string
            for _,d in zeron.devices():get() or {} do if d.id==id then return if d.here==false then d.name or "" else "" end end
            return ""
        end
        -- A card: whose it is, then its rows of 28.
        local function card(id: string,context: any,tag: Node,where: string,act: Node?,rows: Node): Node
            local away=device(context.scope.device)
            return ui.column {id=id,class="running-card",w_full=true,p="$space.1",rounded="$radius.lg",border=1,border_color="$border",bg="$surface.raised",
                ui.row {w_full=true,h="$zeron.size.row",px="$space.2",gap="$space.2",items="center",
                    Tile {size=16,label=context.name,project=context.project},
                    ui.text {context.name,literal=true,shrink=0,max_w=200,truncate=true,text_size="$font.size.md",weight="$font.weight.medium"},
                    tag,
                    FadeText {if away~="" then `{away} · {where}` else where,literal=true,grow=1,min_w=0,font="$font.mono",text_size="$font.size.sm",color="$text.tertiary",tooltip=where},
                    act},
                rows}
        end
        local function row_of(g: any,row: any): Node
            local id=row.run.terminal.id
            local function current(): any return m.group(g.key).by_terminal[id] or row end
            local function pending(): boolean return m.pending:get()[id]==true end
            local function failed(): boolean return Model.reason(current().run)~="" end
            return ui.row {id=`running-service-{id}`,w_full=true,h="$zeron.size.row",pl="$space.2",pr="$space.1",gap="$space.2",items="center",
                StatusGlyph {kind=function(): any
                    local run=current().run
                    return if failed() then "failed" elseif run.status=="restarting" or run.readiness=="checking" then "working" else "running"
                end},
                ui.text {function() return current().name end,literal=true,w=140,shrink=1,min_w=64,truncate=true,text_size="$font.size.md"},
                ui.text {function() return Model.label(current().run) end,literal=true,w=88,shrink=0,truncate=true,text_size="$font.size.sm",
                    color=function() return if failed() then "$danger" else "$text.secondary" end},
                ui.text {function() local ports=current().run.ports;return if ports and ports[1] and not failed() then `:{ports[1]}` else "–" end,literal=true,w=56,shrink=0,
                    font="$font.mono",text_size="$font.size.sm",color="$text.secondary"},
                FadeText {function()
                    clock:get()
                    local run=current().run
                    if failed() then return Model.reason(run) end
                    local age=Model.age(run.since)
                    return if age=="" then "" else `up {age}`
                end,literal=true,grow=1,min_w=0,text_size="$font.size.sm",color="$text.tertiary",tooltip=Tooltip {function() return if failed() then Model.reason(current().run) else "Since it started" end}},
                ui.presence(function(): string return if failed() then "clear" else "stop" end,function(kind: string): Node
                    return IconButton {icon=if kind=="clear" then "close" else "stop",label=`{if kind=="clear" then "Clear" else "Stop"} {row.name} in {group_name(g)}`,size="sm",
                        disabled=pending,on_click=function() m.stop(g.context,current()) end}
                end,{shrink=0})}
        end
        return ui.column {ref=box,id="running-services",w_full=true,h_full=true,min_h=0,
            PaneChrome.Toolbar {
                PaneChrome.Meta {function()
                    if not m.loaded:get() then return "Loading services…" end
                    local n,c=m.count(),m.checkouts()
                    local said=if n==0 then "Nothing is running" else `{n} running in {c} {if c==1 then "checkout" else "checkouts"}`
                    clock:get()
                    local age=if m.read_at:get()>0 then os.time()-m.read_at:get() else 0
                    return if m.read_at:get()==0 then said else `{said} · updated {if age<2 then "now" else `{Model.age(m.read_at:get())} ago`}`
                end},
                PaneChrome.Space(),
                Notice {id="running-problem",items=function()
                    if m.stop_error:get()=="" then return {} end
                    return {{title="Couldn't stop the service",body=m.stop_error:get(),dismiss=function() m.stop_error:set("") end}}
                end,eager=function() return m.stop_error:get()~="" end},
                IconButton {icon="refresh",label="Refresh",size="sm",on_click=function() m.refresh(true) end},
                Button {"Stop all",tone="ghost",size="sm",color="$danger",disabled=function() return m.count()==0 or next(m.pending:get())~=nil end,on_click=function() confirming:set(true) end}},
            ui.presence(function(): string
                if not m.loaded:get() then return "loading" end
                return if #groups:get()==0 and #errors:get()==0 then "empty" else "list"
            end,function(kind: string): Node
                if kind=="loading" then return PaneChrome.State {kind="loading"} end
                if kind=="empty" then return PaneChrome.State {icon="widget",title="Nothing is running",text="Services you start in any project or worktree show here."} end
                return ui.scroll {w_full=true,grow=1,min_h=0,ui.column {w_full=true,items="center",
                    ui.column {w_full=true,max_w=760,p="$space.4",gap="$space.4",
                        ui.each(groups,function(g: any): Node
                            local main=g.path==g.context.root
                            return card(`running-group-{g.key}`,g.context,
                                Badge {group_name(g),size="sm",tone=if g.shared or main then "neutral" else "accent"},
                                if g.shared then "used by every checkout" else g.path,
                                Button {if g.shared then "Stop databases" else "Stop checkout",tone="ghost",size="sm",disabled=function() return busy(g) or not m.group(g.key).up end,
                                    on_click=function() m.stop_group(m.group(g.key)) end},
                                ui.each(ui.computed(function() return m.group(g.key).rows end),function(row: any): Node return row_of(g,row) end,
                                    {key=function(row: any) return row.run.terminal.id end}))
                        end,fm.rows {key=function(g: any) return g.key end}),
                        -- A project that couldn't be read: said in its own card, with the rest still followed.
                        ui.each(errors,function(err: any): Node
                            local away=device(err.context.scope.device)
                            return card(`running-unread-{err.id}`,err.context,Badge {"Main checkout",size="sm"},err.context.root,nil,
                                ui.row {role="alert",w_full=true,min_h=36,px="$space.2",py="$space.1",gap="$space.2",items="center",rounded="$radius.md",bg="$zeron.tone.danger.wash",
                                    ui.div {shrink=0,color="$zeron.tone.danger.ink",Icon {name="danger-triangle",size=16}},
                                    ui.text {if away~="" then `{away} isn't answering` else "Couldn't read its services",literal=true,shrink=0,text_size="$font.size.md",weight="$font.weight.medium"},
                                    FadeText {if away~="" then "Its services may still be running." else err.message,literal=true,grow=1,min_w=0,text_size="$font.size.sm",color="$text.secondary",tooltip=err.message},
                                    Button {Project.again(m).label,tone="secondary",size="sm",on_click=function() m.refresh(true) end}})
                        end,{key=function(err: any) return err.id end})}}}
            end,{w_full=true,grow=1,min_h=0}),
            Dialog.Dialog {open=confirming,title="Stop all running services?",body="This stops app services and shared databases across all listed projects and checkouts.",tone="danger",
                confirm={label="Stop all",on_click=function() for _,g in m.groups() do m.stop_group(g) end end}},
        }
    end)
end
