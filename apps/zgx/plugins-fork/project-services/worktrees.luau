local Settings=require("@ds/settings")
local Button=require("@ds/button")
local IconButton=require("@ds/icon_button").IconButton
local Dropdown=require("@ds/dropdown")
local Dialog=require("@ds/dialog").Dialog
local Checkbox=require("@ds/checkbox")
local Project=require("./fork_project")
local fm=require("./fork_motion")
local EmptyState=require("@ds/empty_state")
local Notice=require("./fork_notice")
local unsaved=ui.shared("files.unsaved_editors",{} :: {any})
local focus_editor=ui.shared("files.focus_editor",nil :: string?)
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
            originals={},first={},epoch=ui.use_state(0),error=ui.use_state(""),busy=ui.use_state(false),remove=ui.use_state(false),force=ui.use_state(false),
            log_open=ui.use_state(false),log=ui.use_state(""),requests={},reading={},invalid=ui.use_state({} :: any),
            preparing=ui.use_state("")}
        local box=ui.ref()
        local function params(key: string): any return if key=="" then {} else {checkoutPath=key} end
        local function call(method: string,p: any): any return zeron.workbench(method,context,p) end
        local function set_draft(key: string, value: any?)
            local drafts = table.clone(w.drafts:peek())
            drafts[key] = value
            w.drafts:set(drafts)
        end
        function w.fetch(key: string)
            w.requests[key]=(w.requests[key] or 0)+1;local serial=w.requests[key]
            w.reading[key]=true
            call("GetWorktreeSettings",params(key)):after(function(snapshot: any)
                if serial~=w.requests[key] then return end
                w.reading[key]=nil
                -- (A read's own error goes with the next good one; an action's stays.)
                if w.read_error and w.error:peek()==w.read_error then w.error:set("") end
                w.read_error=nil
                local snapshots=table.clone(w.snapshots:peek());snapshots[key]=snapshot;w.snapshots:set(snapshots)
                if w.drafts:peek()[key]==nil then
                    local value = {settings=snapshot.settings, databases=snapshot.databases or {}}
                    w.originals[key],w.first[key] = ui.json.encode(value),value
                    set_draft(key, value)
                    w.epoch:add(1)
                end
            end,function(e: any)
                if serial~=w.requests[key] then return end
                w.reading[key]=nil
                w.read_error=Model.message(e);w.error:set(w.read_error)
            end)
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
            -- One read at a time: a slower engine's answer would lose to the
            -- next poll's every time, and never show.
            local key=w.selected:peek()
            if key~="" and w.drafts:peek()[key] and not w.reading[key] and Project.showing(zeron,box) then w.fetch(key) end
        end)
        -- What the selected worktree's setup is doing, live (the form is
        -- built once a page; the poll changes only this).
        local PHASES={notPrepared="Not prepared",preparing="Preparing…",ready="Ready",failed="Failed",interrupted="Interrupted"}
        local function setup_state(): any?
            local key=w.selected:get();local snapshot=w.snapshots:get()[key]
            for _,entry in (snapshot and snapshot.worktrees) or {} do if entry.path==key then return entry.state end end
            return nil
        end
        local function setup_text(): string
            local state=setup_state();if not state then return PHASES.notPrepared end
            -- (With the step it's on or stopped at, as the old app's status.)
            local step=if state.phase~="notPrepared" and state.phase~="ready" and (state.step or "")~="" then ` · {state.step}` else ""
            return ((PHASES :: any)[state.phase] or state.phase) .. step .. (if state.error then `: {state.error}` else "")
        end
        local function preparing(): boolean
            local state=setup_state()
            return w.preparing:get()==w.selected:get() or (state~=nil and state.phase=="preparing")
        end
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
        -- (A frame later: the same problem said again opens again.)
        function w.refuse(why: string)
            w.error:set("");ui.after(0,function() w.error:set(why) end)
        end
        function w.save()
            local key=w.selected:peek();local value=w.drafts:peek()[key];if not value or w.busy:peek() then return end
            if w.invalid:peek()[key] then w.refuse(w.invalid:peek()[key]);return end
            -- Only what was changed here, over the settings as they are now:
            -- the page's own rows and the Services tab save some of them too.
            local changes,first={},w.first[key]
            for name,now in value.settings do
                if ui.json.encode(now)~=ui.json.encode(first.settings[name]) then changes[name]=now end
            end
            local databases=key=="" and ui.json.encode(value.databases)~=ui.json.encode(first.databases)
            local function failed(e: any) w.busy:set(false);m.saving:set(false);w.error:set(Model.message(e)) end
            w.busy:set(true);m.saving:set(true);w.error:set("")
            call("GetWorktreeSettings",params(key)):after(function(snapshot: any)
                local p=params(key);p.settings=table.clone(snapshot.settings)
                for name,now in changes do p.settings[name]=now end
                -- (An engine given `changes` saves only those, no databases.)
                if databases then p.databases=value.databases else p.changes=changes end
                call("SaveWorktreeSettings",p):after(function()
                    w.originals[key],w.first[key]=ui.json.encode(value),value
                    w.busy:set(false);m.saving:set(false);w.fetch(key);m.refresh()
                end,failed)
            end,failed)
        end
        -- Preparing holds the page's other actions, minutes long. Cancel and
        -- the log run beside it: that is when they're wanted.
        local function operation(method: string)
            local key=w.selected:peek();local prepares=method=="PrepareWorktree"
            if key=="" or (prepares and w.busy:peek()) then return end
            local function settled()
                if prepares then w.busy:set(false);w.preparing:set("") end
                w.fetch(key)
            end
            if prepares then w.busy:set(true);w.preparing:set(key) end
            w.error:set("")
            call(method,params(key)):after(function(result: any)
                settled()
                if method=="GetWorktreeSetupLog" then w.log:set(if type(result)=="string" then result else result.text or result.output or result.log or "");w.log_open:set(true) end
            end,function(e: any) settled();w.error:set(Model.message(e)) end)
        end
        local function defaults()
            local key=w.selected:peek();if key=="" then return end
            local p=params(key);p.settings=ui.null;w.busy:set(true)
            call("SaveWorktreeSettings",p):after(function()
                w.busy:set(false);reload(key)
            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
        end
        local removing=ui.use_state("")
        local blockers=ui.computed(function(): {any}
            local key=removing:get()
            local files={}
            for _,editor in unsaved:get() do
                if editor.device==context.scope.device and editor.root==key then
                    table.insert(files,editor)
                end
            end
            return files
        end)
        local function blocked(): boolean return #blockers:get()>0 end
        local function editor_row(editor: any): Node
            local label=if editor.saving then `Saving {editor.path}…` else `Unsaved changes in {editor.path}`
            return ui.row {w_full=true,gap="$space.2",items="center",
                ui.text {label,literal=true,wrap=true,grow=1,min_w=0,text_size="$font.size.sm"},
                if editor.chat then Button {"Open editor",size="sm",tone="secondary",on_click=function()
                    w.remove:set(false)
                    focus_editor:set(editor.tab)
                end} else nil}
        end
        local function remove()
            local key=removing:peek()
            if key=="" or blocked() then return end
            w.busy:set(true);w.error:set("")
            call("DeleteWorktree",{worktreePath=key,force=w.force:peek()}):after(function()
                w.busy:set(false);w.selected:set("");w.fetch("");w.epoch:add(1)
            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
        end
        local sections={{"overview","Overview"},{"databases","Shared databases"},{"env","Environment files"},
            {"dependencies","Dependencies"},{"workflow","Setup workflow"},{"services","App services"},{"advanced","Advanced"}}
        -- The page's controls as Settings rows, like Sandbox's and Windows VM's
        -- above it. (Field and Toggle keep their own state: a row isn't built
        -- again as it's typed in.)
        local Mode=ui.component(function(p: any): Node
            local state=ui.use_state(p.value)
            ui.effect(function() p.changed(state:get()) end)
            return Settings.Row {label=p.label,description=p.description,stacked=true,control=Dropdown {value=state,label=p.label,items=p.items,width=300}}
        end)
        local function hint(text: string | () -> string): Node
            return ui.text {text,literal=true,px=Settings.inset(),wrap=true,color="$text.tertiary",text_size="$font.size.sm",line_height="$font.line.sm"}
        end
        -- A card's last row, for its own actions.
        local function actions(...: Node?): Node
            return ui.row {w_full=true,px="$space.4",py="$space.3",gap="$space.2",flex_wrap=true,items="center",...}
        end
        local function form(): Node
            local key=w.selected:get();local value=w.drafts:get()[key];local snapshot=w.snapshots:get()[key]
            if not value or not snapshot then
                return ui.presence(function() return if w.error:get()=="" then "loading" else "failed" end,function(kind: string): Node
                    if kind=="loading" then return ui.div {px=Settings.inset(),py="$space.2",Project.loading("Loading project settings…")} end
                    return EmptyState {icon="settings",size="sm",title="Couldn't read these settings",body=function() return w.error:get() end,
                        action={label=Project.again(m).label,on_click=function() w.error:set("");w.fetch(key) end}}
                end,{w_full=true})
            end
            local s=value.settings;local section=w.section:get();local children={}
            local function add(...: Node) for _,node in {...} do table.insert(children,node) end end
            local function change(name: string, value: any)
                local draft = w.drafts:peek()[key]
                if not draft then return end
                local old = draft.settings[name]
                if old == value or (old == nil and (value == "" or (type(value) == "table" and next(value) == nil))) then return end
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
            local function field(name: string,label: string,extra: any?): Node
                local p=extra or {};p.row=true;p.label=label;p.value=s[name];p.changed=function(v: any) change(name,if name=="commandTimeoutSeconds" then tonumber(v) or 0 else v) end
                return Field(p)
            end
            if section=="overview" then
                if key=="" then add(hint("Project defaults apply to every checkout without an override."))
                else
                    local function overrides(): boolean
                        local now=w.snapshots:get()[key]
                        return now~=nil and now.hasOverrides==true
                    end
                    add(Settings.Group {
                        Settings.Row {label="Setup",description=setup_text},
                        Settings.Row {label="Folder",description=function() return key end},
                        Settings.Row {label="Settings",description=function() return if overrides() then "Customized for this worktree." else "Using project defaults." end,
                            control=Button {"Use project defaults",size="sm",tone="secondary",disabled=function() return w.busy:get() or not overrides() end,on_click=defaults}},
                        actions(Button {"Prepare worktree",size="sm",disabled=w.busy,on_click=function() operation("PrepareWorktree") end},
                            Button {"Cancel setup",size="sm",tone="secondary",disabled=function() return not preparing() end,on_click=function() operation("CancelWorktreeSetup") end},
                            Button {"Show setup log",size="sm",tone="secondary",on_click=function() operation("GetWorktreeSetupLog") end})},
                        hint("Preparation stops this worktree’s services. Save settings before running setup."),
                        ui.row {w_full=true,px=Settings.inset(10),Button {"Remove worktree…",tone="ghost",size="sm",color="$danger",disabled=w.busy,on_click=function() removing:set(key);w.force:set(false);w.remove:set(true) end}})
                end
            elseif section=="env" then
                add(Settings.Group {field("envProfile","Environment profile")})
                local function edit_file(i: number, field: string, value: string)
                    local files = w.drafts:peek()[key].settings.envFiles
                    if not files[i] or files[i][field] == value then return end
                    local list = table.clone(files)
                    list[i] = table.clone(files[i])
                    list[i][field] = value
                    change("envFiles",list)
                end
                for i,e in s.envFiles or {} do
                    add(Settings.Group {
                        Field {row=true,code=true,label="Environment file",value=e.path,changed=function(v: string) edit_file(i,"path",v) end,
                            trail=IconButton {icon="trash-bin-minimalistic",label="Remove env file",size="sm",tone="danger",on_click=function() local list=table.clone(w.drafts:peek()[key].settings.envFiles);table.remove(list,i);change("envFiles",list);w.epoch:add(1) end}},
                        Mode {label="Environment file handling",value=e.mode,items={{value="follow",label="Follow active checkout"},{value="copy",label="Copy once"},{value="link",label="Link"},{value="skip",label="Skip"}},
                            changed=function(v: string) edit_file(i,"mode",v) end}})
                end
                add(ui.row {w_full=true,gap="$space.2",flex_wrap=true,px=Settings.inset(),
                    Button {"Add env file",size="sm",tone="secondary",on_click=function() local list=table.clone(w.drafts:peek()[key].settings.envFiles or {});table.insert(list,{path=".env",mode="copy"});change("envFiles",list);w.epoch:add(1) end},
                    Button {"Add detected env files",size="sm",tone="ghost",on_click=function()
                        local list=table.clone(w.drafts:peek()[key].settings.envFiles or {});local seen={};for _,e in list do seen[e.path]=true end
                        -- (Copies, as the old app and the engine's default.)
                        for _,path in snapshot.detectedEnvFiles or {} do if not seen[path] then table.insert(list,{path=path,mode="copy"}) end end;change("envFiles",list);w.epoch:add(1)
                    end}})
            elseif section=="dependencies" then
                add(Settings.Group {
                    Mode {label="Dependencies",value=s.dependencies,items={{value="copy",label="Copy node_modules automatically"},{value="install",label="Install dependencies per worktree"},{value="link",label="Share dependency folders"},{value="skip",label="Let my setup command handle dependencies"}},changed=function(v: string) change("dependencies",v) end},
                    field("installCommand","Install command",{code=true,placeholder=snapshot.detectedInstallCommand,description="Detected from the lockfile when empty."}),
                    Field {row=true,code=true,label="Dependency paths (one per line)",multiline=true,value=table.concat(s.dependencyPaths or {},"\n"),changed=function(v: string) local paths={};for path in string.gmatch(v,"[^\r\n]+") do table.insert(paths,path) end;change("dependencyPaths",paths) end}})
            elseif section=="workflow" then
                -- (The engine finds Muute by its codex-sync tool.)
                if snapshot.detectedWorkflow=="muute" then
                    add(ui.div {id="muute-worktree-preset",w_full=true,Settings.Group {Settings.Row {label="Muute workflow",
                        description="Prepare environment files, ports and databases with codex-sync.",
                        control=Button {"Apply preset",size="sm",tone="secondary",label="Apply Muute worktree preset",disabled=w.busy,on_click=preset}}}})
                end
                local commands={}
                for _,item in {{"createCommand","Create worktree command"},{"setupCommand","Setup command"},{"activateCommand","Activate command"},{"cleanupCommand","Cleanup command"},{"removeCommand","Remove worktree command"}} do table.insert(commands,field(item[1],item[2],{multiline=true,code=true})) end
                table.insert(commands,Toggle {row=true,label="Run setup commands in the main project folder",value=s.commandsInProject,changed=function(v: boolean) change("commandsInProject",v) end})
                -- (The old app's "Command variables" tip.)
                add(Settings.Group(commands),
                    hint('Use double quotes around variables: "$branchname" (Git branch), "$worktreename" (folder name), "$worktreepath" (worktree path), "$projectroot" (main project path).'))
            elseif section=="advanced" then
                local variables={};for k,v in s.variables or {} do table.insert(variables,`{k}={v}`) end;table.sort(variables)
                add(Settings.Group {
                    field("commandTimeoutSeconds","Command timeout (seconds)"),
                    Mode {label="Service groups",value=s.serviceMode,items={{value="followActive",label="One active service group"},{value="parallel",label="A group per worktree"}},changed=function(v: string) change("serviceMode",v) end},
                    Field {row=true,code=true,label="Variables (NAME=value, one per line)",multiline=true,value=table.concat(variables,"\n"),changed=function(v: string)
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
                    end}})
            elseif section=="databases" then
                if key~="" then add(hint("Shared databases are configured on Project defaults."))
                else
                    if #value.databases==0 then add(hint("No shared databases yet. One runs from the main project folder, for every worktree.")) end
                    for _,db in value.databases do
                        add(Settings.Group {
                            Field {row=true,label="Database name",value=db.name,changed=function(v: string) database(db.id,"name",v) end,
                                trail=IconButton {icon="trash-bin-minimalistic",label="Remove database",size="sm",tone="danger",on_click=function() local d=table.clone(w.drafts:peek()[key].databases);for i,x in d do if x.id==db.id then table.remove(d,i);break end end;set_databases(d);w.epoch:add(1) end}},
                            Field {row=true,code=true,label="Database command",value=db.command,changed=function(v: string) database(db.id,"command",v) end},
                            Field {row=true,code=true,label="Database directory",placeholder="Project root",value=db.directory,changed=function(v: string) database(db.id,"directory",v) end},
                            Toggle {row=true,label="Restart database on failure",value=db.restartOnFailure,changed=function(v: boolean) database(db.id,"restartOnFailure",v) end},
                            Field {row=true,code=true,label="Readiness command",description="App services wait until this command succeeds.",value=db.setupPrerequisite.command,changed=function(v: string) database(db.id,"readiness",v) end},
                            Field {row=true,label="Readiness timeout (seconds)",value=db.setupPrerequisite.timeoutSeconds,changed=function(v: string) database(db.id,"timeout",v) end}})
                    end
                    add(ui.row {w_full=true,px=Settings.inset(),Button {"Add database",size="sm",tone="secondary",on_click=function()
                        local d=table.clone(w.drafts:peek()[key].databases);table.insert(d,{id=`database-{os.time()}-{#d+1}`,name="Database",command="",directory="",restartOnFailure=false,setupPrerequisite={command="",timeoutSeconds=120}});set_databases(d);w.epoch:add(1)
                    end}})
                end
            elseif section=="services" then
                local selected=Model.context(nil,m.context.project,if key=="" then nil else key)
                selected.key ..= ":worktree-service-editor"
                local services=Model.get(selected)
                local apps=ui.computed(function() local now=w.snapshots:get()[key];return (now and now.appServices) or {} end)
                add(hint("App services are saved separately from environment settings."),
                    -- (Each shown as last saved: customizing them is seen at once.)
                    Settings.Each(apps,function(_: any,_i: number,now: any): Node
                        return Settings.Row {label=function() return now:get().name end,description=function() return now:get().command end}
                    end,{key=function(service: any) return service.id or service.name end}),
                    ui.row {w_full=true,gap="$space.2",flex_wrap=true,px=Settings.inset(),
                        Button {if key=="" then "Edit app services…" else "Customize for this worktree…",size="sm",tone="secondary",on_click=function() services.snapshot:set(nil);services.editor:set(true) end},
                        if key~="" then Button {"Use project services",size="sm",tone="ghost",disabled=w.busy,on_click=function()
                            w.busy:set(true)
                            call("SaveProjectTerminals",{checkoutPath=key,useProjectServices=true}):after(function()
                                w.busy:set(false);w.fetch(key);m.refresh()
                            end,function(e: any) w.busy:set(false);w.error:set(Model.message(e)) end)
                        end} else nil},
                    ServiceEditor {model=services,kind="services",on_saved=function() w.fetch(key) end})
            end
            return ui.column {w_full=true,gap="$space.3",table.unpack(children)}
        end
        local function disabled() return not changed:get() end
        return Settings.Section {title="Worktrees and services",
            description="How Zeron prepares this project's checkouts and runs its services. Project defaults apply to every worktree without settings of its own.",
            ui.column {ref=box,id="project-setup",w_full=true,gap="$space.3",
                ui.div {w_full=true,px=Settings.inset(),Dropdown {value=w.selected,label="Worktree settings page",width=440,items=function()
                    local list={{value="",label="Project defaults"}};local root=w.snapshots:get()[""]
                    for _,entry in (root and root.worktrees) or {} do if entry.path~=context.root then table.insert(list,{value=entry.path,label=`{entry.branch} — {entry.path}`}) end end;return list
                end,on_choose=function(key: string) w.section:set("overview");w.fetch(key);w.epoch:add(1) end}},
                ui.row {w_full=true,gap="$space.4",items="start",
                    ui.column {id="project-settings-nav",w=140,shrink=0,gap="$space.1",ui.each(sections,function(item: any): Node
                        return Project.choice(function() return w.section:get()==item[1] end,{label=item[2],h="$zeron.menu.row",px="$space.2",
                            on_click=function() w.section:set(item[1]) end,ui.text {item[2],text_size="$font.size.sm"}})
                    end)},
                    ui.presence(function() return `{w.selected:get()}:{w.section:get()}:{w.epoch:get()}` end,form,fm.swap {grow=1,min_w=0})},
                Dialog {open=w.remove,title="Remove worktree?",tone="danger",body="Services stop first, then the saved cleanup workflow runs. The Git branch and archived conversation history are kept. Files Git ignores, such as .env, are deleted with the folder.",
                    confirm={label="Remove worktree",disabled=blocked,on_click=remove},
                    ui.show(blocked,ui.column {w_full=true,gap="$space.2",
                        ui.text {"Save or close these editors and wait for writes to finish.",wrap=true},
                        ui.each(blockers,editor_row)}),
                    Checkbox {value=w.force,label="Discard uncommitted changes"}},
                Dialog {open=w.log_open,title="Worktree setup log",size="lg",ui.scroll {w_full=true,h=360,p="$space.3",rounded="$radius.md",bg="$surface.sunken",
                    ui.text {function() return if w.log:get()=="" then "No output yet" else w.log:get() end,font="$font.mono",wrap=true,selectable=true,text_size="$font.size.xs"}}},
                ui.row {w_full=true,justify="end",items="center",gap="$space.2",px=Settings.inset(),
                    Notice {id="project-setup-problem",items=function()
                        local said,key=w.error:get(),w.selected:get()
                        -- (With nothing read, the page itself says so.)
                        if said=="" or not w.drafts:get()[key] then return {} end
                        if said==w.read_error then return {{title="Couldn't refresh these settings",body=said,
                            action={label=Project.again(m).label,on_click=function() w.error:set("");w.fetch(key) end}}} end
                        return {{title="Couldn't finish",body=said,dismiss=function() w.error:set("") end}}
                    end,eager=function() return w.error:get()~=w.read_error end},
                    Button {"Revert",tone="secondary",size="sm",disabled=disabled,on_click=function() reload(w.selected:peek()) end},
                    Button {"Save",size="sm",busy=w.busy,disabled=disabled,on_click=w.save}},
            }}
    end)
end
