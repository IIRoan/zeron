local Settings=require("@ds/settings")
local Button=require("@ds/button")
local Dropdown=require("@ds/dropdown")
local Dialog=require("@ds/dialog").Dialog
local Checkbox=require("@ds/checkbox")
local fm=require("./fork_motion")
local unsaved=ui.shared("zeron.unsaved_editors",false)
-- (Linux fork) The old app's Muute worktree preset (apply_muute_preset in
-- crates/ui/src/shell/worktrees_ui.rs): filled in, saved only with Save.
-- Settings it doesn't name are kept.
local MUUTE={envFiles={},dependencies="skip",commandsInProject=true,createCommand="",removeCommand="",activateCommand="",installCommand="",
    setupCommand='bun run worktrees codex-sync --mode setup --source "$ZERON_PROJECT_ROOT" --worktree "$ZERON_CHECKOUT_ROOT"',
    cleanupCommand='bun run worktrees codex-sync --mode cleanup --source "$ZERON_PROJECT_ROOT" --worktree "$ZERON_CHECKOUT_ROOT"'}
return function(zeron: any,Model: any,Field: any,Toggle: any,ServiceEditor: any)
    return ui.component(function(props: any): Node
        local m=props.model
        local context=Model.context(nil,m.context.project)
        local w={selected=ui.use_state(""),section=ui.use_state("overview"),snapshots=ui.use_state({} :: any),drafts=ui.use_state({} :: any),
            originals={},epoch=ui.use_state(0),error=ui.use_state(""),busy=ui.use_state(false),remove=ui.use_state(false),force=ui.use_state(false),
            log_open=ui.use_state(false),log=ui.use_state(""),requests={},invalid=ui.use_state({} :: any)}
        local function params(key: string): any return if key=="" then {} else {checkoutPath=key} end
        local function call(method: string,p: any): any return zeron.workbench(method,context,p) end
        local function set_draft(key: string, value: any?)
            local drafts = table.clone(w.drafts:peek())
            drafts[key] = value
            w.drafts:set(drafts)
        end
        function w.fetch(key: string)
            w.requests[key]=(w.requests[key] or 0)+1;local serial=w.requests[key]
            call("GetWorktreeSettings",params(key)):after(function(snapshot: any)
                if serial~=w.requests[key] then return end
                local snapshots=table.clone(w.snapshots:peek());snapshots[key]=snapshot;w.snapshots:set(snapshots)
                if w.drafts:peek()[key]==nil then
                    local value = {settings=snapshot.settings, databases=snapshot.databases or {}}
                    w.originals[key] = ui.json.encode(value)
                    set_draft(key, value)
                    w.epoch:add(1)
                end
            end,function(e: any) if serial==w.requests[key] then w.error:set(Model.message(e)) end end)
        end
        -- Opened from Services in a linked checkout: that checkout's page,
        -- as the old app's open_active_worktree_settings.
        ui.effect(function()
            local wanted=Model.landing:get();local root=w.snapshots:get()[""]
            if wanted=="" or not root then return end
            Model.landing:set("")
            for _,entry in root.worktrees or {} do if entry.path==wanted and wanted~=context.root then
                w.selected:set(wanted);w.section:set("overview");w.fetch(wanted);w.epoch:add(1)
            end end
        end)
        ui.after(0,function() w.fetch("") end)
        ui.every(2000,function()
            local key=w.selected:peek()
            if key~="" and w.drafts:peek()[key] then w.fetch(key) end
        end)
        -- Save and Revert affect only the selected checkout. A field that
        -- cannot be saved still enables Save so it can explain the error.
        local changed = ui.computed(function(): boolean
            local key = w.selected:get()
            local draft = w.drafts:get()[key]
            return draft ~= nil and not w.busy:get() and
                (w.invalid:get()[key] ~= nil or ui.json.encode(draft) ~= w.originals[key])
        end)
        -- A page's field Save can't keep (its message), or nil: Save then
        -- says so rather than saving without it.
        function w.flag(key: string,message: string?)
            if w.invalid:peek()[key]==message then return end
            local now=table.clone(w.invalid:peek());now[key]=message;w.invalid:set(now)
        end
        -- The page shown back as it was saved.
        local function reload(key: string)
            set_draft(key, nil)
            w.originals[key]=nil
            w.flag(key,nil)
            w.error:set("")
            w.fetch(key)
            w.epoch:add(1)
        end
        local function set_databases(items: {any})
            set_draft("", {settings=w.drafts:peek()[""].settings, databases=items})
        end
        local function database(id: string, field: string, value: any)
            local items = Model.edit(w.drafts:peek()[""].databases, id, field, value)
            if items then set_databases(items) end
        end
        function w.save()
            local key=w.selected:peek();local value=w.drafts:peek()[key];if not value or w.busy:peek() then return end
            if w.invalid:peek()[key] then w.error:set(w.invalid:peek()[key]);return end
            local p=params(key);p.settings=value.settings
            if key=="" then p.databases=value.databases end
            w.busy:set(true);m.saving:set(true);w.error:set("")
            call("SaveWorktreeSettings",p):after(function()
                w.originals[key]=ui.json.encode(value);w.busy:set(false);m.saving:set(false);w.fetch(key);m.refresh()
            end,function(e: any) w.busy:set(false);m.saving:set(false);w.error:set(Model.message(e)) end)
        end
        local function operation(method: string)
            local key=w.selected:peek();if key=="" or (w.busy:peek() and method~="CancelWorktreeSetup") then return end
            w.busy:set(true);w.error:set("")
            call(method,params(key)):after(function(result: any)
                w.busy:set(false);w.fetch(key)
                if method=="GetWorktreeSetupLog" then w.log:set(if type(result)=="string" then result else result.text or result.output or result.log or "");w.log_open:set(true) end
            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e));w.fetch(key) end)
        end
        local function defaults()
            local key=w.selected:peek();if key=="" then return end
            local p=params(key);p.settings=ui.null;w.busy:set(true)
            call("SaveWorktreeSettings",p):after(function()
                w.busy:set(false);reload(key)
            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
        end
        local function remove()
            local key=w.removing;if not key or key=="" then return end
            if unsaved:peek() then w.error:set("Save or close unsaved file editors before removing a worktree.");return end
            w.busy:set(true);w.error:set("")
            call("DeleteWorktree",{worktreePath=key,force=w.force:peek()}):after(function()
                w.busy:set(false);w.selected:set("");w.fetch("");w.epoch:add(1)
            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
        end
        local sections={{"overview","Overview"},{"branch","Branch names"},{"databases","Shared databases"},{"env","Environment files"},
            {"dependencies","Dependencies"},{"workflow","Setup workflow"},{"services","App services"},{"advanced","Advanced"}}
        local Mode=ui.component(function(p: any): Node
            local state=ui.use_state(p.value)
            ui.effect(function() p.changed(state:get()) end)
            return Dropdown {value=state,label=p.label,items=p.items,width=300}
        end)
        local function form(): Node
            local key=w.selected:get();local value=w.drafts:get()[key];local snapshot=w.snapshots:get()[key]
            if not value or not snapshot then return ui.text {"Loading project settings…",color="$text.secondary"} end
            local s=value.settings;local section=w.section:get();local children={}
            local function change(name: string, value: any)
                local draft = w.drafts:peek()[key]
                if not draft then return end
                local old = draft.settings[name]
                if old == value or (old == nil and value == "") then return end
                if type(value) == "table" and ui.json.encode(old) == ui.json.encode(value) then return end
                local settings = table.clone(draft.settings)
                settings[name] = value
                set_draft(key, {settings=settings, databases=draft.databases})
            end
            local function preset()
                local draft = w.drafts:peek()[key]
                if not draft then return end
                local settings = table.clone(draft.settings)
                for name,value in MUUTE do
                    if settings[name] ~= nil or value ~= "" then settings[name] = value end
                end
                set_draft(key, {settings=settings, databases=draft.databases})
                w.error:set("");w.epoch:add(1)
            end
            local function field(name: string,label: string,extra: any?)
                local p=extra or {};p.label=label;p.value=s[name];p.changed=function(v: any) change(name,if name=="commandTimeoutSeconds" then tonumber(v) or 0 else v) end
                table.insert(children,Field(p))
            end
            if section=="overview" then
                table.insert(children,ui.text {if key=="" then "Project defaults apply to every checkout without an override." else key,literal=true,wrap=true,color="$text.secondary"})
                if key~="" then
                    local phase="Not prepared"
                    local phases={notPrepared="Not prepared",preparing="Preparing…",ready="Ready",failed="Failed",interrupted="Interrupted"}
                    for _,entry in snapshot.worktrees or {} do if entry.path==key then
                        -- (With the step it's on or stopped at, as the old app's status.)
                        local step=if entry.state.phase~="notPrepared" and entry.state.phase~="ready" and (entry.state.step or "")~="" then ` · {entry.state.step}` else ""
                        phase=(phases[entry.state.phase] or entry.state.phase) .. step .. (if entry.state.error then `: {entry.state.error}` else "")
                    end end
                    table.insert(children,ui.text {phase,literal=true,wrap=true})
                    table.insert(children,ui.text {if snapshot.hasOverrides then "Customized for this worktree." else "Using project defaults.",wrap=true,color="$text.secondary",text_size="$font.size.sm"})
                    table.insert(children,ui.row {gap="$space.2",flex_wrap=true,
                        Button {"Prepare worktree",size="sm",disabled=w.busy,on_click=function() operation("PrepareWorktree") end},
                        Button {"Cancel setup",size="sm",tone="secondary",on_click=function() operation("CancelWorktreeSetup") end},
                        Button {"Show setup log",size="sm",tone="secondary",on_click=function() operation("GetWorktreeSetupLog") end}})
                    table.insert(children,ui.text {"Preparation stops this worktree’s services. Save settings before running setup.",wrap=true,color="$text.tertiary",text_size="$font.size.xs"})
                    table.insert(children,Button {"Use project defaults",tone="secondary",on_click=defaults})
                    table.insert(children,Button {"Remove worktree…",tone="ghost",color="$danger",on_click=function() w.removing=key;w.force:set(false);w.remove:set(true) end})
                end
            elseif section=="branch" then field("branchPrefix","Branch prefix",{description="Used for new worktree branches and their automatic title rename."})
            elseif section=="env" then
                field("envProfile","Environment profile")
                table.insert(children,Button {"Add detected env files",size="sm",tone="secondary",on_click=function()
                    local list=table.clone(w.drafts:peek()[key].settings.envFiles or {});local seen={};for _,e in list do seen[e.path]=true end
                    -- (Copies, as the old app and the engine's default.)
                    for _,path in snapshot.detectedEnvFiles or {} do if not seen[path] then table.insert(list,{path=path,mode="copy"}) end end;change("envFiles",list);w.epoch:add(1)
                end})
                local function edit_file(i: number, field: string, value: string)
                    local files = w.drafts:peek()[key].settings.envFiles
                    if not files[i] or files[i][field] == value then return end
                    local list = table.clone(files)
                    list[i] = table.clone(files[i])
                    list[i][field] = value
                    change("envFiles",list)
                end
                for i,e in s.envFiles or {} do
                    table.insert(children,ui.column {w_full=true,gap="$space.2",
                        Field {label="Environment file",value=e.path,changed=function(v: string) edit_file(i,"path",v) end},
                        Mode {label="Environment file handling",value=e.mode,items={{value="follow",label="Follow active checkout"},{value="copy",label="Copy once"},{value="link",label="Link"},{value="skip",label="Skip"}},
                            changed=function(v: string) edit_file(i,"mode",v) end},
                        Button {"Remove env file",tone="ghost",size="xs",on_click=function() local list=table.clone(w.drafts:peek()[key].settings.envFiles);table.remove(list,i);change("envFiles",list);w.epoch:add(1) end}})
                end
                table.insert(children,Button {"Add env file",size="sm",tone="secondary",on_click=function() local list=table.clone(w.drafts:peek()[key].settings.envFiles or {});table.insert(list,{path=".env",mode="copy"});change("envFiles",list);w.epoch:add(1) end})
            elseif section=="dependencies" then
                table.insert(children,Mode {label="Dependencies",value=s.dependencies,items={{value="copy",label="Copy node_modules automatically"},{value="install",label="Install dependencies per worktree"},{value="link",label="Share dependency folders"},{value="skip",label="Let my setup command handle dependencies"}},changed=function(v: string) change("dependencies",v) end})
                field("installCommand","Install command",{description=snapshot.detectedInstallCommand or "Detected from the lockfile when empty."})
                table.insert(children,Field {label="Dependency paths (one per line)",multiline=true,value=table.concat(s.dependencyPaths or {},"\n"),changed=function(v: string) local paths={};for path in string.gmatch(v,"[^\r\n]+") do table.insert(paths,path) end;change("dependencyPaths",paths) end})
            elseif section=="workflow" then
                -- (The engine finds Muute by its codex-sync tool.)
                if snapshot.detectedWorkflow=="muute" then
                    table.insert(children,ui.row {id="muute-worktree-preset",w_full=true,items="center",gap="$space.3",
                        ui.column {grow=1,min_w=0,gap="$space.1",
                            ui.text {"Muute workflow",weight="$font.weight.medium",text_size="$font.size.sm"},
                            ui.text {"Prepare environment files, ports and databases with codex-sync.",wrap=true,color="$text.tertiary",text_size="$font.size.xs"}},
                        Button {"Apply preset",size="sm",tone="secondary",label="Apply Muute worktree preset",disabled=w.busy,on_click=preset}})
                end
                for _,item in {{"createCommand","Create worktree command"},{"setupCommand","Setup command"},{"activateCommand","Activate command"},{"cleanupCommand","Cleanup command"},{"removeCommand","Remove worktree command"}} do field(item[1],item[2],{multiline=true,code=true}) end
                table.insert(children,Toggle {label="Run setup commands in the main project folder",value=s.commandsInProject,changed=function(v: boolean) change("commandsInProject",v) end})
                -- (The old app's "Command variables" tip.)
                table.insert(children,ui.text {'Use double quotes around variables: "$branchname" (Git branch), "$worktreename" (folder name), "$worktreepath" (worktree path), "$projectroot" (main project path).',
                    literal=true,wrap=true,color="$text.tertiary",text_size="$font.size.xs"})
            elseif section=="advanced" then
                field("commandTimeoutSeconds","Command timeout (seconds)")
                table.insert(children,Mode {label="Service groups",value=s.serviceMode,items={{value="followActive",label="One active service group"},{value="parallel",label="A group per worktree"}},changed=function(v: string) change("serviceMode",v) end})
                local variables={};for k,v in s.variables or {} do table.insert(variables,`{k}={v}`) end;table.sort(variables)
                table.insert(children,Field {label="Variables (NAME=value, one per line)",multiline=true,value=table.concat(variables,"\n"),changed=function(v: string)
                    -- (A line Save can't keep stops Save, as the old app's did.)
                    local vars={};local bad=nil
                    for line in string.gmatch(v,"[^\r\n]+") do if string.find(line,"%S") then
                        local k,x=string.match(line,"^([^=]+)=(.*)$")
                        if not k then bad="Use NAME=value, one environment variable per line."
                        else
                            k=string.match(k,"^%s*(.-)%s*$") :: string
                            if vars[k]~=nil then bad="Enter each environment variable only once." end
                            vars[k]=x
                        end
                    end end
                    w.flag(key,bad);change("variables",vars)
                end})
            elseif section=="databases" then
                if key~="" then table.insert(children,ui.text {"Shared databases are configured on Project defaults.",color="$text.secondary",wrap=true})
                else
                    for _,db in value.databases do
                        table.insert(children,ui.column {w_full=true,gap="$space.2",
                            Field {label="Database name",value=db.name,changed=function(v: string) database(db.id,"name",v) end},
                            Field {label="Database command",value=db.command,changed=function(v: string) database(db.id,"command",v) end},
                            Field {label="Database directory",value=db.directory,changed=function(v: string) database(db.id,"directory",v) end},
                            Toggle {label="Restart database on failure",value=db.restartOnFailure,changed=function(v: boolean) database(db.id,"restartOnFailure",v) end},
                            Field {label="Readiness command",value=db.setupPrerequisite.command,changed=function(v: string) database(db.id,"readiness",v) end},
                            Field {label="Readiness timeout (seconds)",value=db.setupPrerequisite.timeoutSeconds,changed=function(v: string) database(db.id,"timeout",v) end},
                            Button {"Remove database",size="xs",tone="ghost",on_click=function() local d=table.clone(w.drafts:peek()[key].databases);for i,x in d do if x.id==db.id then table.remove(d,i);break end end;set_databases(d);w.epoch:add(1) end}})
                    end
                    table.insert(children,Button {"Add database",size="sm",on_click=function()
                        local d=table.clone(w.drafts:peek()[key].databases);table.insert(d,{id=`database-{os.time()}-{#d+1}`,name="Database",command="",directory="",restartOnFailure=false,setupPrerequisite={command="",timeoutSeconds=120}});set_databases(d);w.epoch:add(1)
                    end})
                end
            elseif section=="services" then
                local selected=Model.context(nil,m.context.project,if key=="" then nil else key)
                selected.key ..= ":worktree-service-editor"
                local services=Model.get(selected)
                table.insert(children,ui.text {"App services are saved separately from environment settings.",wrap=true,color="$text.secondary"})
                for _,service in snapshot.appServices or {} do table.insert(children,ui.text {`{service.name}: {service.command}`,literal=true,wrap=true,font="$font.mono",text_size="$font.size.sm"}) end
                table.insert(children,Button {if key=="" then "Edit app services…" else "Customize for this worktree…",tone="secondary",on_click=function() services.snapshot:set(nil);services.editor:set(true) end})
                if key~="" then table.insert(children,Button {"Use project services",tone="ghost",disabled=w.busy,on_click=function()
                    w.busy:set(true)
                    call("SaveProjectTerminals",{checkoutPath=key,useProjectServices=true}):after(function()
                        w.busy:set(false);w.fetch(key);m.refresh()
                    end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
                end}) end
                table.insert(children,ServiceEditor {model=services,kind="services",on_saved=function() w.fetch(key) end})
            end
            return ui.column {w_full=true,gap="$space.3",table.unpack(children)}
        end
        local function disabled() return not changed:get() end
        return Settings.Section {title="Worktrees and services",
            description="How Zeron prepares this project's checkouts and runs its services. Project defaults apply to every worktree without settings of its own.",
            ui.column {id="project-setup",w_full=true,gap="$space.3",
                Dropdown {value=w.selected,label="Worktree settings page",width=440,items=function()
                    local list={{value="",label="Project defaults"}};local root=w.snapshots:get()[""]
                    for _,entry in (root and root.worktrees) or {} do if entry.path~=context.root then table.insert(list,{value=entry.path,label=`{entry.branch} — {entry.path}`}) end end;return list
                end,on_choose=function(key: string) w.section:set("overview");w.fetch(key);w.epoch:add(1) end},
                fm.show(function() return w.error:get()~="" end,ui.text {function() return w.error:get() end,wrap=true,color="$danger"}),
                ui.row {w_full=true,gap="$space.4",items="start",
                    ui.column {id="project-settings-nav",w=140,shrink=0,gap="$space.1",ui.each(sections,function(item: any): Node
                        return ui.button {role="tab",label=item[2],w_full=true,h=32,px="$space.2",items="center",justify="start",rounded="$radius.sm",
                            selected=function() return w.section:get()==item[1] end,
                            bg=function() return if w.section:get()==item[1] then "$zeron.secondary.bg" else "#00000000" end,
                            hover={bg="$hover"},on_click=function() w.section:set(item[1]) end,
                            ui.text {item[2],text_size="$font.size.sm"}}
                    end)},
                    ui.presence(function() return `{w.selected:get()}:{w.section:get()}:{w.epoch:get()}` end,form,fm.swap {grow=1,min_w=0})},
                Dialog {open=w.remove,title="Remove worktree?",tone="danger",body="Services stop first, then the saved cleanup workflow runs. The Git branch and archived conversation history are kept.",
                    confirm={label="Remove worktree",on_click=remove},Checkbox {value=w.force,label="Discard uncommitted changes"}},
                Dialog {open=w.log_open,title="Worktree setup log",size="lg",ui.scroll {w_full=true,h=360,ui.text {function() return w.log:get() end,font="$font.mono",wrap=true,text_size="$font.size.sm"}}},
                ui.row {w_full=true,justify="end",gap="$space.2",px=Settings.inset(),
                    Button {"Revert",tone="secondary",size="sm",disabled=disabled,on_click=function() reload(w.selected:peek()) end},
                    Button {"Save",size="sm",busy=w.busy,disabled=disabled,on_click=w.save}},
            }}
    end)
end
