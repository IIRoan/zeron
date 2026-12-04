--!strict
local Button=require("@ds/button")
local Dialog=require("@ds/dialog")
local FadeText=require("@ds/fade_text")
local fm=require("./fork_motion")

return function(zeron: any,Model: any)
    local m=require("./running_model")(zeron,Model)
    return ui.component(function(p: any): Node
        local confirming=ui.use_state(false)
        local groups=ui.computed(m.groups)
        local errors=ui.computed(function()
            local list={};for id,message in m.errors:get() do table.insert(list,{id=id,message=message}) end
            table.sort(list,function(a: any,b: any) return a.id<b.id end);return list
        end)
        local function current_group(g: any): any
            for _,current in groups:get() do if current.key==g.key then return current end end
            return {rows={}}
        end
        local function current_row(g: any,row: any): any
            for _,current in current_group(g).rows do
                if current.run.terminal.id==row.run.terminal.id then return current end
            end
            return row
        end
        ui.effect(function() if not p.open or p.open:get() then ui.after(0,m.refresh) end end)
        ui.every(3000,function() if not p.open or p.open:peek() then m.refresh() end end)
        local function group_name(g: any): string
            if g.shared then return "Shared databases" end
            return if g.path==g.context.root then "Main checkout" else string.match(g.path,"([^/]+)/*$") or g.path
        end
        local function busy(g: any): boolean
            for _,row in current_group(g).rows do if m.pending:get()[row.run.terminal.id] then return true end end
            return false
        end
        return ui.column {id="running-services",w_full=true,min_h=0,gap="$space.3",
            ui.row {w_full=true,gap="$space.2",items="center",
                ui.text {function() return if m.loaded:get() then `{m.count()} running` else "Loading services…" end,grow=1,text_size="$font.size.sm",color="$text.secondary"},
                Button {"Refresh",tone="ghost",size="xs",on_click=m.refresh},
                Button {"Stop all",tone="secondary",size="xs",disabled=function() return m.count()==0 or next(m.pending:get())~=nil end,on_click=function() confirming:set(true) end}},
            ui.each(errors,function(err: any): Node
                return ui.text {err.message,id=`running-error-{err.id}`,color="$danger",wrap=true,text_size="$font.size.sm"}
            end,{key=function(err: any) return err.id end}),
            ui.each(groups,function(g: any): Node
                return ui.column {id=`running-group-{g.key}`,w_full=true,gap="$space.1",pb="$space.2",
                    ui.row {w_full=true,items="center",gap="$space.2",
                        FadeText {function() local current=current_group(g);return if current.context then current.context.name else g.context.name end,literal=true,grow=1,min_w=0,text_size="$font.size.sm",weight="$font.weight.semibold"},
                        Button {if g.shared then "Stop databases" else "Stop checkout",tone="ghost",size="xs",disabled=function() return busy(g) end,on_click=function() m.stop_group(current_group(g)) end}},
                    ui.text {group_name(g),text_size="$font.size.xs",color="$text.secondary"},
                    FadeText {g.path,literal=true,w_full=true,text_size="$font.size.xs",color="$text.tertiary",tooltip=g.path},
                    ui.column {w_full=true,mt="$space.1",border_sides={1,0,0,0},border_color="$border.subtle",
                        ui.each(ui.computed(function() return current_group(g).rows end),function(row: any): Node
                            local id=row.run.terminal.id
                            return ui.row {id=`running-service-{id}`,w_full=true,py="$space.2",gap="$space.2",items="center",border_sides={0,0,1,0},border_color="$border.subtle",
                                ui.div {w=6,h=6,rounded="$radius.full",bg=function()
                                    local run=current_row(g,row).run
                                    return if run.readiness=="notReady" then "$danger" elseif run.status=="restarting" or run.readiness=="checking" then "$warning" else "$success"
                                end,shrink=0},
                                ui.column {grow=1,min_w=0,gap=2,
                                    FadeText {function() return current_row(g,row).name end,literal=true,w_full=true,text_size="$font.size.sm"},
                                    ui.text {function() return Model.label(current_row(g,row).run) end,text_size="$font.size.xs",color="$text.secondary"}},
                                Button {"Stop",label=`Stop {row.name} in {group_name(g)}`,tone="secondary",size="xs",busy=function() return m.pending:get()[id]==true end,disabled=function() return m.pending:get()[id]==true end,on_click=function() m.stop(g.context,row) end}}
                        end,{key=function(row: any) return row.run.terminal.id end})}}
            end,fm.rows {key=function(g: any) return g.key end}),
            ui.show(function() return m.loaded:get() and m.count()==0 and next(m.errors:get())==nil end,
                ui.text {"No services are running in your projects.",id="running-services-empty",w_full=true,py="$space.4",color="$text.secondary",wrap=true,text_size="$font.size.sm"}),
            Dialog.Dialog {open=confirming,title="Stop all running services?",body="This stops app services and shared databases across all listed projects and checkouts.",tone="danger",
                confirm={label="Stop all",on_click=function() for _,g in m.groups() do m.stop_group(g) end end}},
        }
    end)
end
