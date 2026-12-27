--!strict
local Button = require("@ds/button")
local TextField = require("@ds/text_field")
local TextArea = require("@ds/text_area")
local Checkbox = require("@ds/checkbox")
local Switch = require("@ds/switch")
local Settings = require("@ds/settings")
local Dialog = require("./ui/dialog")
local Icon = require("@ds/icon")
local FadeText = require("@ds/fade_text")
local EmptyState = require("@ds/empty_state")
local Project = require("./fork_project")
local Notice = require("./fork_notice")
local fm = require("./fork_motion")

return function(zeron: any, Model: any)
    local function Line(label: string,control: Node,about: string?): Node
        return ui.row {w_full=true,min_h=36,py="$zeron.space.hair",gap="$space.3",items="center",
            ui.text {label,literal=true,w=112,shrink=0,text_size="$font.size.md",color="$text.secondary"},control,
            if about then ui.text {about,literal=true,grow=1,min_w=0,wrap=true,text_size="$font.size.sm",color="$text.tertiary"} else nil}
    end
    -- `row`: a row of a settings card (worktrees.luau), its label the row's.
    local Field = ui.component(function(p: any): Node
        local value = ui.use_state(tostring(p.value or ""))
        ui.effect(function() p.changed(value:get()) end)
        -- `beside`: a line of the editor's card, its label at the left.
        if p.beside then return Line(p.label,ui.div {grow=1,min_w=0,TextField {value=value,name=p.label,placeholder=p.placeholder or "",size="sm",w_full=true,
            font=if p.code then "$font.mono" else "$font.sans",error=p.error}}) end
        if p.row then
            local control = if p.multiline then TextArea {value=value,name=p.label,rows=2,max_rows=8,mono=p.code,w_full=true}
                else TextField {value=value,name=p.label,placeholder=p.placeholder or "",w_full=true,trailing=p.trail}
            return Settings.Row {label=p.label,description=p.description,stacked=true,control=control}
        end
        return ui.column {gap="$space.1", w_full=true,
            if p.multiline then TextArea {value=value,label=p.label,rows=3,max_rows=8,mono=p.code,w_full=true}
            else TextField {value=value,label=p.label,placeholder=p.placeholder or "",w_full=true,font=if p.code then "$font.mono" else "$font.sans"},
            if p.description then ui.text {p.description,literal=true,wrap=true,color="$text.tertiary",text_size="$font.size.xs"} else nil,
        }
    end)
    local Toggle = ui.component(function(p: any): Node
        local value = ui.use_state(p.value == true)
        ui.effect(function() p.changed(value:get()) end)
        if p.row then return Settings.Row {label=p.label,control=Switch {value=value,label=p.label}} end
        if p.beside then return Line(p.label,Switch {value=value,label=p.label},p.description) end
        return Checkbox {value=value,label=p.label}
    end)
    local Editor = ui.component(function(p: any): Node
        local m = p.model
        local open = m.editor
        local mode = ui.use_state("services")
        local draft = ui.use_state({} :: {any})
        local original = ui.use_state("")
        local error_text = ui.use_state("")
        local discard = ui.use_state(false)
        -- The fields a save found empty, as "<service>:<field>", until they're filled.
        local wrong = ui.use_state({} :: {[string]: boolean})
        local loaded_items: {any} = {}
        local epoch = ui.use_state(0)
        local serial = 0
        local loading = 0
        local selected = ui.use_state(m.selected:peek())
        local by_id = ui.computed(function()
            local rows = {}
            for _, item in draft:get() do rows[item.id] = item end
            return rows
        end)
        local function dirty(): boolean
            return original:peek() ~= "" and ui.json.encode(draft:peek()) ~= original:peek()
        end
        local function close()
            if m.saving:peek() then return end
            if dirty() then discard:set(true) else open:set(false) end
        end
        local function load(kind: string)
            loading+=1
            local request=loading
            mode:set(kind); error_text:set("")
            original:set("");draft:set({})
            local function failed(e: any)
                if request == loading and open:peek() then error_text:set(Model.message(e)) end
            end
            local function loaded(result: any)
                if request ~= loading or not open:peek() then return end
                local items = {}
                if kind == "services" then
                    m.snapshot:set(result)
                    for _, service in result.config.services do
                        if not Model.database(service) then table.insert(items, service) end
                    end
                else
                    items = result.databases or {}
                end
                loaded_items=items
                draft:set(items)
                wrong:set({})
                selected:set(m.selected:peek())
                original:set(ui.json.encode(items))
                epoch:add(1)
            end
            if kind == "databases" then
                zeron.workbench("GetWorktreeSettings",Model.context(nil,m.context.project),{}):after(loaded,failed)
            elseif m.snapshot:peek() then loaded(m.snapshot:peek())
            else m.call("GetProjectTerminals"):after(loaded,failed) end
        end
        local was = false
        ui.effect(function()
            local showing = open:get()
            if showing and not was then load(if type(p.kind)=="function" then p.kind() else p.kind or "services") end
            was = showing
        end)
        local function change(id: string, key: string, value: any)
            local items = Model.edit(draft:peek(), id, key, value)
            if items then draft:set(items) end
            if wrong:peek()[`{id}:{key}`] and string.find(tostring(value),"%S") then wrong:set_key(`{id}:{key}`,nil) end
        end
        local function lacks(s: any,key: string): (() -> string?)
            return function() return if wrong:get()[`{s.id}:{key}`] then "Needed" else nil end
        end
        local function add()
            serial += 1
            local list = table.clone(draft:peek())
            local s: any = {id=`service-{os.time()}-{serial}`,name=if mode:peek()=="databases" then "Database" else "New service",command="",directory="",restartOnFailure=false}
            if mode:peek()=="databases" then s.setupPrerequisite={command="",timeoutSeconds=120}
            -- A new app service starts after nothing until told otherwise.
            else s.dependsOn={} end
            table.insert(list,s);draft:set(list)
            selected:set(s.id)
        end
        local function submit()
            local empty: {[string]: boolean}={}
            local first: string?=nil
            local function need(s: any,key: string,ok: any) if not ok then empty[`{s.id}:{key}`]=true;first=first or s.id end end
            for _, s in draft:peek() do
                need(s,"name",string.find(s.name or "","%S"));need(s,"command",string.find(s.command or "","%S"))
                if s.setupPrerequisite then
                    need(s,"readiness",string.find(s.setupPrerequisite.command or "","%S"));need(s,"timeout",(s.setupPrerequisite.timeoutSeconds or 0)>0)
                end
            end
            wrong:set(empty)
            if first then
                selected:set(first)
                error_text:set(if mode:peek()=="databases" then "Every database needs a name, a command, a readiness command and a timeout." else "Every service needs a name and a command.")
                return
            end
            local function done() original:set(ui.json.encode(draft:peek()));open:set(false);m.refresh();if p.on_saved then p.on_saved() end end
            local function failed(e: any) m.saving:set(false);error_text:set(Model.message(e)) end
            -- Over what is saved now, not what this opened with: anything
            -- changed elsewhere meanwhile is kept.
            if m.busy(nil) then return end
            m.saving:set(true)
            if mode:peek()=="services" then
                m.call("GetProjectTerminals"):after(function(now: any)
                    local services,apps = {},{}
                    for _, s in now.config.services do table.insert(if Model.database(s) then services else apps,s) end
                    for _, s in Model.merge(loaded_items,draft:peek(),apps) do table.insert(services,s) end
                    m.saving:set(false)
                    m.save({config = {services = services}},done)
                end,failed)
            else
                local context = Model.context(nil,m.context.project)
                zeron.workbench("GetWorktreeSettings",context,{}):after(function(now: any)
                    zeron.workbench("SaveWorktreeSettings",context,{settings = now.defaults, databases = Model.merge(loaded_items,draft:peek(),now.databases or {})}):after(function(_result: any)
                        m.saving:set(false);done()
                    end,failed)
                end,failed)
            end
        end
        local function save()
            if original:peek()=="" or m.saving:peek() then return end
            error_text:set("")
            -- (A frame later: the same problem said again opens again.)
            ui.after(0,submit)
        end
        -- What an app service starts after (`dependsOn`): databases, which
        -- must pass their ready check, and other app services. Unset is the
        -- engine's old default, every database.
        local function databases(): {any}
            local out={}
            local snapshot=m.snapshot:peek()
            for _,d in (snapshot and snapshot.config.services) or {} do if Model.database(d) then table.insert(out,d) end end
            return out
        end
        local function depends(s: any): {string}
            if s.dependsOn~=nil then return s.dependsOn end
            local out={};for _,d in databases() do table.insert(out,d.id) end;return out
        end
        local function set_depends(id: string, other: string, on: boolean)
            local s=by_id:peek()[id]
            if not s then return end
            local list=table.clone(depends(s));local at=table.find(list,other)
            if (at~=nil)==on then return end
            if on then table.insert(list,other) else table.remove(list,at :: number) end
            change(id,"dependsOn",list)
        end
        local function start_after(s: any): Node
            local candidates={}
            for _,d in databases() do table.insert(candidates,{id=d.id,name=d.name}) end
            for _,o in draft:peek() do if o.id~=s.id then table.insert(candidates,{id=o.id,name=o.name}) end end
            local chosen=depends(s)
            -- One it waits for that's gone (deleted since), shown to be let go.
            for _,id in chosen do
                local known=false;for _,c in candidates do if c.id==id then known=true end end
                if not known then table.insert(candidates,{id=id,name=`Missing service ({id})`}) end
            end
            if #candidates==0 then return Line("Start after",ui.text {"No other service",text_size="$font.size.sm",color="$text.tertiary"}) end
            local boxes: any={grow=1,min_w=0,flex_wrap=true,gap="$space.3",py="$space.1",items="center"}
            for _,c in candidates do
                -- (A function: its name as written, never read as a template.)
                table.insert(boxes,Toggle {label=function() return c.name end,value=table.find(chosen,c.id)~=nil,
                    changed=function(v: boolean) set_depends(s.id,c.id,v) end})
            end
            return Line("Start after",ui.row(boxes))
        end
        local function cards(): Node
            local function current(): any?
                return by_id:get()[selected:get()] or draft:get()[1]
            end
            local function card(...: Node): Node
                return ui.column {w_full=true,rounded="$radius.lg",border=1,border_color="$border",bg="$surface.raised",...}
            end
            return ui.column {w_full=true,gap="$space.3",
                ui.text {if mode:get()=="databases" then "Shared by every checkout. They run in the main project folder, and app services wait until they're ready."
                    else "Development commands for this checkout. Shared databases are set up from the Services menu.",wrap=true,color="$text.tertiary",text_size="$font.size.sm",line_height="$font.line.sm"},
                card(ui.column {w_full=true,p="$space.1",
                    ui.each(draft,function(s: any): Node
                        local function now(): any return by_id:get()[s.id] or s end
                        return Project.choice(function() local c=current();return c~=nil and c.id==s.id end,{label=function() return `Edit {now().name}` end,
                            h="$zeron.size.row",px="$space.2",gap="$space.2",on_click=function() selected:set(s.id) end,
                            Icon {name=if s.setupPrerequisite then "remote-server" else "terminal",size=16,color="$text.tertiary"},
                            ui.text {function() return now().name end,literal=true,shrink=0,max_w=200,truncate=true,text_size="$font.size.md",color="$text.primary"},
                            ui.div {grow=1},
                            ui.text {function() return now().command end,literal=true,min_w=0,shrink=1,truncate=true,font="$font.mono",text_size="$font.size.sm",color="$text.tertiary"},
                        })
                    -- (Its rows read their names live: added and removed
                    -- ones slide the rest into place.)
                    end,fm.rows {key=function(s: any) return s.id end}),
                    ui.button {w_full=true,h="$zeron.size.row",px="$space.2",gap="$space.2",items="center",justify="start",rounded="$radius.md",border=0,bg="#00000000",
                        hover={bg="$hover"},color="$text.secondary",disabled=function() return original:get()=="" end,on_click=add,
                        Icon {name="plus",size=16},ui.text {if mode:get()=="databases" then "Add database" else "Add service",text_size="$font.size.md"}},
                }),
                ui.presence(function() local c=current();return if c then `{epoch:get()}:{c.id}` else "" end,function(key: string): Node
                    local s=current();if key=="" or not s then return ui.div {} end
                    return ui.column {id="service-settings-detail",w_full=true,gap="$space.2",pt="$space.2",
                        ui.text {function() local now=by_id:get()[s.id];return if now then now.name else "" end,literal=true,px="$space.3",truncate=true,text_size="$font.size.sm",weight="$font.weight.medium",color="$text.secondary"},
                        card(ui.column {w_full=true,px="$space.3",py="$space.2",
                            Field {beside=true,label="Name",placeholder="e.g. Web app",value=s.name,error=lacks(s,"name"),changed=function(v: string) change(s.id,"name",v) end},
                            Field {beside=true,label="Command",placeholder="e.g. pnpm dev",code=true,value=s.command,error=lacks(s,"command"),changed=function(v: string) change(s.id,"command",v) end},
                            Field {beside=true,label="Directory",placeholder="Project root",code=true,value=s.directory,changed=function(v: string) change(s.id,"directory",v) end},
                            if s.setupPrerequisite then Field {beside=true,label="Ready when",placeholder="A command that succeeds",code=true,value=s.setupPrerequisite.command,error=lacks(s,"readiness"),changed=function(v: string) change(s.id,"readiness",v) end} else nil,
                            if s.setupPrerequisite then Field {beside=true,label="Timeout (s)",value=s.setupPrerequisite.timeoutSeconds,error=lacks(s,"timeout"),changed=function(v: string) change(s.id,"timeout",v) end} else nil,
                            if not s.setupPrerequisite then start_after(s) else nil,
                            Toggle {beside=true,label="Restart on failure",description="Off: a crash stays stopped, so you can read why.",value=s.restartOnFailure,changed=function(v: boolean) change(s.id,"restartOnFailure",v) end}}),
                        ui.row {w_full=true,
                            Button {Icon {name="trash-bin-minimalistic",size=16},if s.setupPrerequisite then "Remove database" else "Remove service",tone="ghost",size="sm",color="$danger",on_click=function()
                                local list=table.clone(draft:peek());for i,item in list do if item.id==s.id then table.remove(list,i);break end end;draft:set(list)
                            end}},
                    }
                end,fm.swap {w_full=true}),
            }
        end
        return ui.div {
            Dialog.Sheet {open=open,size=512,top=36,title=function() return if mode:get()=="databases" then "Shared databases" else "Project services" end,
                about=ui.text {m.context.name,literal=true,min_w=0,shrink=1,truncate=true,text_size="$font.size.sm",color="$text.tertiary"},
                dismissable=false,on_close=close,
                foot=ui.row {w_full=true,justify="end",items="center",gap="$space.2",
                    if (mode:peek()=="services") and (m.context.checkoutPath or m.context.scope.cwd~=m.context.root) then Button {"Use project services",tone="ghost",disabled=function() return m.busy(nil) end,on_click=function() m.save({useProjectServices=true},function() original:set("");open:set(false) end) end} else nil,
                    Notice {id="services-editor-problem",items=function()
                        local said=error_text:get()
                        if said=="" then return Project.problem(m,"Couldn't save the services","Couldn't refresh the services") end
                        -- (Nothing loaded: only loading again helps.)
                        if original:get()=="" then return {{title="Couldn't load the services",body=said,action={label=Project.again(m).label,on_click=function() load(mode:peek()) end}}} end
                        return {{title="Couldn't save the services",body=said,dismiss=function() error_text:set("") end}}
                    end,eager=function() return error_text:get()~="" or m.asked() end},
                    ui.div {grow=1},
                    Button {"Cancel",keys="escape",tone="ghost",disabled=function() return m.saving:get() end,on_click=close},
                    Button {"Save",keys="cmd+s",busy=m.saving,disabled=function() return m.saving:get() or original:get()=="" end,on_click=save},
                },
                ui.column {w_full=true,gap="$space.3",pointer_events=function() return if m.saving:get() then "none" else "auto" end,on_key=function(e: any)
                    if e.key=="Escape" then close();return true end
                    if (e.cmd or e.ctrl) and not e.alt and string.lower(e.key)=="s" then save();return true end
                    return false
                end,
                    ui.presence(function() return `{mode:get()}:{epoch:get()}` end,function(): Node
                        return cards()
                    end,fm.swap {w_full=true}),
                },
            },
            Dialog.Dialog {open=discard,title="Discard unsaved changes?",body="Your changes haven't been saved.",tone="danger",cancel="Keep editing",
                confirm={label="Discard",on_click=function() original:set("");open:set(false) end}},
        }
    end)
    local Setup = require("./worktrees")(zeron, Model, Field, Toggle, Editor)
    return {Editor=Editor,Setup=Setup}
end
