--!strict
local Button=require("@ds/button")
local Dialog=require("@ds/dialog")
local FadeText=require("@ds/fade_text")
local EmptyState=require("@ds/empty_state")
local Project=require("./fork_project")
local fm=require("./fork_motion")
local Notice=require("./fork_notice")

return function(zeron: any,Model: any)
    local m=require("./running_model")(zeron,Model)
    return ui.component(function(p: any): Node
        local confirming=ui.use_state(false)
        local box=ui.ref()
        local groups=ui.computed(m.groups)
        local errors=ui.computed(function()
            local list={};for id,message in m.errors:get() do table.insert(list,{id=id,message=message}) end
            table.sort(list,function(a: any,b: any) return a.id<b.id end);return list
        end)
        -- Nothing to list, and not known to be nothing.
        local function unread(): boolean
            return m.count()==0 and #errors:get()>0
        end
        local function said(): string
            local list={};for _,err in errors:get() do table.insert(list,err.message) end
            return table.concat(list,"\n")
        end
        ui.effect(function() if not p.open or p.open:get() then ui.after(0,m.refresh) end end)
        ui.every(3000,function() if (not p.open or p.open:peek()) and Project.showing(zeron,box) then m.refresh() end end)
        local function group_name(g: any): string
            if g.shared then return "Shared databases" end
            return if g.path==g.context.root then "Main checkout" else string.match(g.path,"([^/]+)/*$") or g.path
        end
        local function busy(g: any): boolean
            for _,row in m.group(g.key).rows do if m.pending:get()[row.run.terminal.id] then return true end end
            return false
        end
        return ui.column {ref=box,id="running-services",w_full=true,min_h=0,gap="$space.3",
            ui.row {w_full=true,gap="$space.2",items="center",
                ui.div {grow=1,min_w=0,ui.presence(function() return if m.loaded:get() then "loaded" else "loading" end,function(kind: string): Node
                    if kind=="loading" then return Project.loading("Loading services…") end
                    return ui.text {function() return if unread() then "" else `{m.count()} running` end,text_size="$font.size.sm",color="$text.secondary"}
                end)},
                Notice {id="running-problem",items=function()
                    local list: {any}={}
                    if m.stop_error:get()~="" then
                        table.insert(list,{title="Couldn't stop the service",body=m.stop_error:get(),dismiss=function() m.stop_error:set("") end})
                    end
                    if #errors:get()>0 and not unread() then
                        table.insert(list,{title="Couldn't read every project",body=said(),action={label=Project.again(m).label,on_click=m.refresh}})
                    end
                    return list
                end,eager=function() return m.stop_error:get()~="" or m.refresh_failed~=nil end,
                    since=function() return if m.stop_error:get()~="" then nil else m.refresh_failed end},
                Button {"Refresh",tone="ghost",size="xs",on_click=function() m.refresh(true) end},
                Button {"Stop all",tone="secondary",size="xs",disabled=function() return m.count()==0 or next(m.pending:get())~=nil end,on_click=function() confirming:set(true) end}},
            ui.each(groups,function(g: any): Node
                return ui.column {id=`running-group-{g.key}`,w_full=true,gap="$space.1",pb="$space.2",
                    ui.row {w_full=true,items="center",gap="$space.2",
                        FadeText {function() local current=m.group(g.key);return if current.context then current.context.name else g.context.name end,literal=true,grow=1,min_w=0,text_size="$font.size.sm",weight="$font.weight.semibold"},
                        Button {if g.shared then "Stop databases" else "Stop checkout",tone="ghost",size="xs",disabled=function() return busy(g) end,on_click=function() m.stop_group(m.group(g.key)) end}},
                    ui.text {group_name(g),literal=true,text_size="$font.size.xs",color="$text.secondary"},
                    FadeText {g.path,literal=true,w_full=true,text_size="$font.size.xs",color="$text.tertiary",tooltip=g.path},
                    ui.column {w_full=true,mt="$space.1",border_sides={1,0,0,0},border_color="$border.subtle",
                        ui.each(ui.computed(function() return m.group(g.key).rows end),function(row: any): Node
                            local id=row.run.terminal.id
                            local function current() return m.group(g.key).by_terminal[id] or row end
                            local function pending() return m.pending:get()[id]==true end
                            return ui.row {id=`running-service-{id}`,w_full=true,py="$space.2",gap="$space.2",items="center",border_sides={0,0,1,0},border_color="$border.subtle",
                                ui.div {w=6,h=6,rounded="$radius.full",bg=function()
                                    local run=current().run
                                    return if run.readiness=="notReady" then "$danger" elseif run.status=="restarting" or run.readiness=="checking" then "$warning" else "$success"
                                end,shrink=0},
                                ui.column {grow=1,min_w=0,gap=2,
                                    FadeText {function() return current().name end,literal=true,w_full=true,text_size="$font.size.sm"},
                                    ui.text {function() return Model.label(current().run) end,text_size="$font.size.xs",color="$text.secondary"}},
                                Button {"Stop",label=`Stop {row.name} in {group_name(g)}`,tone="secondary",size="xs",busy=pending,disabled=pending,on_click=function() m.stop(g.context,row) end}}
                        end,{key=function(row: any) return row.run.terminal.id end})}}
            end,fm.rows {key=function(g: any) return g.key end}),
            ui.show(function() return m.loaded:get() and m.count()==0 and next(m.errors:get())==nil end,
                ui.div {id="running-services-empty",w_full=true,EmptyState {icon="terminal",size="sm",title="Nothing is running",body="Services you start in any project or worktree show here."}}),
            ui.show(function() return m.loaded:get() and unread() end,
                ui.div {id="running-services-unread",w_full=true,EmptyState {icon="terminal",size="sm",title="Couldn't read running services",
                    body=said,
                    action={label=Project.again(m).label,on_click=m.refresh}}}),
            Dialog.Dialog {open=confirming,title="Stop all running services?",body="This stops app services and shared databases across all listed projects and checkouts.",tone="danger",
                confirm={label="Stop all",on_click=function() for _,g in m.groups() do m.stop_group(g) end end}},
        }
    end)
end
