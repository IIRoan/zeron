--!strict
local Button=require("@ds/button")
local Dropdown=require("@ds/dropdown")
local TextArea=require("@ds/text_area")
local ContextMenu=require("@ds/context_menu")
local Dialog=require("@ds/dialog").Dialog
local Changes=require("./ui/git_changes")
local FadeText=require("@ds/fade_text")
local EmptyState=require("@ds/empty_state")
local FileIcon=require("@ds/file_icons")
local git=require("./ui/git")
local Icon=require("@ds/icon")
local IconButton=require("@ds/icon_button").IconButton
local Selection=require("./selection")
local fm=require("./fork_motion")
local seam=require("@ds/seam")
local Inline=require("@ds/inline_block")
local ROW=28
local conflict=Selection.conflict
-- Past this many rows the list is virtual (`ui.list`: rows built as they
-- show) and its rows don't slide. ponytail: one cap; a virtual list that
-- animates moves would lift it.
local MANY=400
local function status(row: any,repository: any): (string,string)
    if row.group=="conflicts" then return "!","$danger" end
    local value=if row.group=="staged" then row.file.index else row.file.worktree
    local letters={added="A",modified="M",deleted="D",renamed="R",copied="C",untracked="U",typeChanged="T"}
    local letter=letters[value] or "!"
    for _,path in (repository and repository.submodules) or {} do if path==row.file.path then letter="S" end end
    local ink=if value=="added" or value=="untracked" or value=="deleted" or value=="renamed" then value
        elseif value=="copied" then "renamed" else "modified"
    local color=`$zeron.git.{ink}`
    return letter,color
end
local MAX_LINES = 10000
-- Two patches' lines alike, their hunks' headers aside: the engine writes
-- a one-line side's count (`+1,1`) where git leaves it out (`+1`).
local function same_lines(a: {any},b: {any}?): boolean
    if not b or #a~=#b then return false end
    for i,x in a do
        local y=b[i]
        if x.kind~=y.kind or (x.kind~="hunk" and (x.old~=y.old or x.new~=y.new or x.text~=y.text)) then return false end
    end
    return true
end
return function(zeron: any,Repo: any)
    local Commands=require("./commands")(zeron)
    return ui.component(function(p: any): Node
        local m,w=p.model,p.model.workbench
        w.watch_draft()
        local sort=ui.persist("git.fork.sort","path")
        local folded=ui.persist("git.fork.group_folded",{} :: any)
        local selected,chosen,anchor=w.selected,w.chosen,w.anchor
        local diff=ui.use_state(nil :: any)
        local discard=ui.use_state(false);local discard_request: any=nil
        local list_offset=ui.use_state(0);local diff_offset=ui.use_state(0)
        local box=ui.ref();local list_box=ui.ref()
        -- The list's size beside the diff (its height stacked, its width
        -- side by side), kept: the seam between them dragged sizes it,
        -- bouncing at either end; double-clicked, back to its default.
        local split=if p.wide then {size=ui.persist("git.fork.list_w",300),default=300,least=200,diff=240,cursor="col_resize"}
            else {size=ui.persist("git.fork.list_h",180),default=180,least=64,diff=120,cursor="row_resize"}
        local split_room=ui.use_state(0);local seam_over=ui.use_state(false);local seam_held=ui.use_state(false)
        local seam_drag=seam.drag();local seam_from: any=nil
        local function list_most(): number local room=split_room:get();return if room>0 then math.max(split.least,room-split.diff) else math.huge end
        local function list_size(): number return math.clamp(split.size:get(),split.least,list_most())+seam_drag.nudge:get() end
        local focus_inside=false;local hover_inside=false
        ui.on_cleanup(function() selected:set({});chosen:set(nil);anchor:set(nil) end)
        -- A comment being written: under the line it is on, in the diff.
        local writing=ui.use_state(nil :: any);local note=ui.use_state("")
        local function lines_of(rows: {any}): (number?,number?,boolean)
            local old=true;for _,item in rows do if item.kind~="-" then old=false end end
            local first,last=nil,nil
            for _,item in rows do local number=if old then item.old else item.new;if number then first=first or number;last=number end end
            return first,last,old
        end
        local function send_comment(text: string)
            local c=writing:peek();if not c or not string.find(text,"%S") then return end
            local first,last,old=lines_of(c.rows);local keys,snippet={},{}
            for _,item in c.rows do table.insert(keys,git.line_key(item));table.insert(snippet,item.text) end
            zeron.compose_comment({file=(if c.repository~="" then c.repository .. "/" else "") .. c.path,
                line=first or c.rows[1].old or c.rows[1].new or 1,to=if last~=first then last else nil,side=if old then "L" else "R",
                snippet=table.concat(snippet,"\n"),note=text,key=ui.json.encode({p=c.path,k=keys}),session=m.id})
            writing:set(nil);note:set("")
        end
        local function current_comment(): any
            local c,row=writing:get(),chosen:get()
            return if c and row and c.row==row.key and c.repository==w.repository:get() then c else nil
        end
        local function writer(path: string,key: string): {any}?
            local c=current_comment();if not c or c.path~=path or c.key~=key then return nil end
            local first,last,old=lines_of(c.rows)
            local at=if last and last~=first then `{path}:{first}–{last}` else `{path}:{first or 1}`
            return {{kind="composer",build=function(ctx: any): Node
                return ui.div {class="git-comment-writer",w_full=true,Inline.Composer {inset=ctx.inset,joined=ctx.joined,reveal=ctx.reveal,
                    location=if old then zeron.s("comment.where_old",{where=at}) else at,value=note,placeholder=zeron.s("comment.placeholder"),
                    submit=zeron.s("comment.add"),on_submit=send_comment,on_cancel=function() writing:set(nil) end}}
            end}}
        end
        local commit_menu: any=nil;local commit_anchor: any=nil
        local branch_info=ui.use_state(nil :: any)
        ui.effect(function()
            local s=m.status:get();local device,cwd=m.where()
            branch_info:set(if s then {session=m.id,device=device,cwd=cwd,branch=s.branch,upstream=s.upstream,
                remote=s.remote,remote_url=s.remote_url,pushed=s.pushed,ahead=s.ahead,behind=s.behind,base=s.base,base_ahead=s.base_ahead,head=s.oid} else nil)
        end)
        local diff_cache: any=nil;local diff_version=ui.use_state(0);local retry=ui.use_state(0)
        local active_read: any=nil
        ui.on_cleanup(function() active_read=nil end)
        -- The heading can change before the effect below runs. Never lend
        -- the previous row's lines or actions to the new selection.
        local function current_diff(): any
            local row,d=chosen:get(),diff:get()
            return if row and d and d.row==row.key and d.repo==w.repository:get() and d.revision==w.revision:get() then d else nil
        end
        ui.after(0,function() w.refresh();w.load_details() end)
        local previous_repository=w.repository:peek()
        ui.effect(function()
            local repository=w.repository:get()
            if repository==previous_repository then return end
            previous_repository=repository
            ui.after(0,function() selected:set({});chosen:set(nil);anchor:set(nil);w.details:set(nil);m.refresh(true);w.load_details() end)
        end)
        ui.every(3000,function() if zeron.window().shown and (box.width or 0)>0 and (box.height or 0)>0 then w.poll() end end)
        local function rows(): {any}
            local r=w.repo();local groups={conflicts={},staged={},unstaged={}}
            for _,f in (r and r.files) or {} do
                if conflict(f) then table.insert(groups.conflicts,f)
                else
                    if f.index~="unchanged" and f.index~="untracked" then table.insert(groups.staged,f) end
                    if f.worktree~="unchanged" or f.index=="untracked" then table.insert(groups.unstaged,f) end
                end
            end
            -- (`id`, the row's in the list: a file's path where it first
            -- shows, so staging or unstaging it moves its row to its new
            -- group; a file in both groups is twice there, the second by
            -- group.)
            local out={};local seen={}
            local by=sort:get()
            for _,group in {"conflicts","staged","unstaged"} do
                local files=groups[group]
                -- (What each is sorted by, made once a file, not once a comparison.)
                local keys={}
                for _,f in files do keys[f]=if by=="name" then string.match(f.path,"[^/]+$") elseif by=="status" then f.index .. f.worktree else f.path end
                table.sort(files,function(a: any,b: any)
                    local aa,bb=keys[a],keys[b]
                    return if aa==bb then a.path<b.path else aa<bb
                end)
                if #files>0 then table.insert(out,{key=group,id=`#{group}`,group=group,title=`{string.upper(string.sub(group,1,1))}{string.sub(group,2)} ({#files})`}) end
                if not folded:get()[`{w.repository:get()}:{group}`] then
                    for _,f in files do
                        table.insert(out,{key=`{group}:{f.path}`,id=if seen[f.path] then `{group}:{f.path}` else f.path,group=group,file=f})
                        seen[f.path]=true
                    end
                end
            end
            return out
        end
        local row_list=ui.computed(rows)
        -- A diff always shows while there are changes: the chosen file's
        -- (in its new group once it's staged or unstaged), else the first.
        ui.effect(function()
            local list=row_list:get();local now=chosen:peek();local first,same=nil,nil
            for _,row in list do
                if row.file then
                    first=first or row
                    if now and row.key==now.key then return end
                    if now and not same and row.file.path==now.file.path then same=row end
                end
            end
            local want=same or first
            if want~=now then ui.after(0,function() chosen:set(want);diff_offset:set(0) end) end
        end)
        local function paths(group: string?,all: boolean?): {string}
            return Selection.paths(w.repo(),selected:get(),group,all)
        end
        -- What a row's Stage button is for: the selected files of its group,
        -- or it alone. Every row's button asks, so the selection is walked
        -- once a change, not once a row.
        local selected_paths=ui.computed(function(): any
            local r,s=w.repo(),selected:get();local out={}
            for _,group in {"conflicts","staged","unstaged"} do out[group]=Selection.paths(r,s,group) end
            return out
        end)
        local function row_paths(row: any): {string}
            return if selected:get()[row.key] then selected_paths:get()[row.group] else {row.file.path}
        end
        local function ask(paths: {string},include_staged: boolean,pin: any?,from_row: boolean?)
            if #paths==0 then return end
            local captured=pin or w.capture()
            w.discard(paths,include_staged,captured,function(value: any)
                discard_request={preview=value,pin=captured,unstage=if from_row and include_staged then paths else nil}
                discard:set(true)
            end)
        end
        local function stage_paths(targets: {string},on: boolean)
            -- Keep keyboard focus on the stable list. The clicked file
            -- moves rows and its Stage button disables during the write.
            local list=list_box:peek();if list then list:focus({scroll=false}) end
            w.stage(targets,on)
            ui.after(0,function()
                local mounted=list_box:peek();if mounted then mounted:focus({scroll=false}) end
            end)
        end
        local function stage_all(on: boolean) stage_paths(paths(if on then "unstaged" else "staged",true),on) end
        -- What the tab's ⋯ menu has of this view's own, before Git's groups.
        w.menu_extra=function(): {any}
            return {
                {label="Stage selected",disabled=not w.can_stage(paths("unstaged",false)) and not w.can_stage(paths("conflicts",false)),
                    on_select=function() local targets=paths("unstaged",false);for _,path in paths("conflicts",false) do table.insert(targets,path) end;stage_paths(targets,true) end},
                {label="Unstage selected",disabled=not w.can_stage(paths("staged",false)),on_select=function() stage_paths(paths("staged",false),false) end},
                {label="Stage all",disabled=not w.can_stage(paths("unstaged",true)),on_select=function() stage_all(true) end},
                {label="Unstage all",disabled=not w.can_stage(paths("staged",true)),on_select=function() stage_all(false) end},
                {label="Undo discard",disabled=w.recovery:peek()==nil or w.busy:peek(),on_select=w.undo},
                {separator=true},
                {label="Side by side",checked=function() return git.prefs.split:get() end,keep_open=true,on_select=function() git.prefs.split:set(not git.prefs.split:peek()) end},
            }
        end
        ui.on_cleanup(function() w.menu_extra=nil end)
        -- Each file row's button, by its key: the chosen one is kept in view.
        local row_els: {[string]: any}=setmetatable({},{__mode="v"}) :: any
        local function select(row: any,event: any?)
            local next,next_anchor=Selection.choose(selected:peek(),anchor:peek(),row_list:peek(),row,event or {})
            selected:set(next);anchor:set(next_anchor);chosen:set(row);diff_offset:set(0)
            local index=0;for i,r in row_list:peek() do if r.key==row.key then index=i end end
            local list=list_box:peek()
            -- (A virtual list scrolls to the row; otherwise the row, taking
            -- focus, is scrolled to.)
            if list and not list:scroll_to_row(index,{align="nearest"}) then
                local el=row_els[row.key];if el then el:focus() end
            end
        end
        ui.effect(function()
            local row,revision,repo=chosen:get(),w.revision:get(),w.repository:get()
            retry:get()
            active_read=nil;diff_cache=nil;diff:set(nil)
            if not row or w.staging_pending(row.file.path)~=nil then return end
            -- A retry or a return to the same row can overlap its earlier read.
            local read: any={row=row.key,repo=repo,revision=revision}
            active_read=read
            w.call("GetCheckoutChangeDiff",{path=row.file.path,staged=row.group=="staged"}):after(function(result: any)
                if active_read~=read then return end
                local cut
                diff_cache, cut = git.parse(result.patch or "", MAX_LINES)
                read.truncated=result.truncated or cut
                diff:set(read)
                diff_version:add(1)
                -- (A conflict has no index side to read: Git refuses it.)
                if conflict(row.file) then return end
                -- Optional full texts come from the same captured tree pair.
                -- A racing change leaves the engine patch intact and falls
                -- back to independent old/new line lexers.
                local context=w.context();local cwd=context.scope.cwd .. (if repo~="" then "/" .. repo else "")
                zeron.service(context.scope.device):call("selection_diff",{cwd=cwd,path=row.file.path,old=row.file.oldPath,staged=row.group=="staged"}):after(function(source: any)
                    if active_read~=read or not source.oldText or not source.newText then return end
                    local parsed = git.parse(source.text or "", MAX_LINES)
                    if not same_lines(parsed, diff_cache) then return end
                    local request = git.paint_request(row.file.path, source, parsed)
                    zeron.workbench("HighlightGitDiff", context, request):after(function(paint: any)
                        if active_read==read then git.paint(diff_cache,paint);diff_version:add(1) end
                    end,function(e: any) print(`git highlighting: {e}`) end)
                end,function(e: any) print(`git diff sources: {e}`) end)
            end,function(e: any)
                if active_read~=read then return end
                read.error=Repo.problem(e).words
                diff:set(read)
            end)
        end)
        -- A conflict resolved with one side, asked first (the old app's
        -- words): rebasing, Git's current is the upstream rebased onto and
        -- its incoming your commit being replayed.
        local resolving=ui.use_state(nil :: any);local resolve_open=ui.use_state(false)
        local function resolve_words(incoming: boolean): (string,string)
            -- (The status is the one kept fresh; the details, as last read.)
            local s=m.status:peek();local d=w.details:peek()
            local rebasing=(s~=nil and s.state=="rebase") or (d~=nil and d.state~=nil and d.state.operation=="rebase")
            if rebasing then
                return if incoming then "Accept your commit's version" else "Accept upstream version",
                    if incoming then "version from your commit being replayed" else "upstream version being rebased onto"
            end
            return if incoming then "Accept incoming version" else "Accept current version",
                if incoming then "incoming version" else "current version (HEAD)"
        end
        local function ask_resolve(path: string,incoming: boolean,pin: any)
            local label,version=resolve_words(incoming)
            resolving:set({path=path,incoming=incoming,pin=pin,title=`{label}?`,
                body=`The contents of {path} will be replaced with the {version}. Edits made to this file while resolving the conflict will be lost.`})
            resolve_open:set(true)
        end
        local function menu(row: any): {any}
            if not selected:peek()[row.key] then select(row,{}) end
            local targets=Selection.paths(w.repo(),selected:peek(),row.group,false,row)
            local pin=w.capture()
            local function copy_paths(absolute: boolean)
                local copied={}
                for _,path in Selection.paths(w.repo(),selected:peek(),nil,false,row) do
                    local relative=(if pin.params.repository~="" then pin.params.repository .. "/" else "") .. path
                    table.insert(copied,if absolute then pin.context.scope.cwd .. "/" .. relative else relative)
                end
                ui.clipboard.write(table.concat(copied,"\n"))
            end
            return {
                {label="Open changes",disabled=w.staging_pending(row.file.path)~=nil,on_select=function() chosen:set(row) end},
                {separator=true},
                {label=if row.group=="staged" then "Unstage selected" else "Stage selected",disabled=not w.can_stage(targets),on_select=function() stage_paths(targets,row.group~="staged") end},
                {label="Discard selected…",disabled=row.group=="conflicts" or w.busy:peek(),on_select=function() ask(targets,row.group=="staged",pin,true) end},
                {label=(resolve_words(false)),disabled=row.group~="conflicts",on_select=function() ask_resolve(row.file.path,false,pin) end},
                {label=(resolve_words(true)),disabled=row.group~="conflicts",on_select=function() ask_resolve(row.file.path,true,pin) end},
                {separator=true},
                {label="Copy relative path",on_select=function() copy_paths(false) end},
                {label="Copy path",on_select=function() copy_paths(true) end},
            }
        end
        local function list_key(e: any): boolean
            if e.editing then return false end
            local key=string.lower(e.key)
            if key=="escape" then selected:set({});chosen:set(nil);anchor:set(nil);return true end
            if key=="a" and (e.ctrl or e.meta) then
                local next={};for _,row in row_list:peek() do if row.file then next[row.key]=true end end
                selected:set(next);return true
            end
            if key=="delete" or key=="backspace" then
                local row=chosen:peek()
                if row and row.group=="unstaged" and not w.busy:peek() then ask(paths("unstaged",false),false) end
                return true
            end
            if key~="arrowup" and key~="arrowdown" and key~="home" and key~="end" then return false end
            local files={};local current=0
            for _,row in row_list:peek() do
                if row.file then
                    table.insert(files,row)
                    if chosen:peek() and chosen:peek().key==row.key then current=#files end
                end
            end
            if #files==0 then return true end
            local index=if key=="home" then 1 elseif key=="end" then #files
                elseif key=="arrowup" then math.max(1,current-1) else math.min(#files,current+1)
            select(files[index],e);return true
        end
        return ui.column {id="git-fork-changes",ref=box,w_full=true,grow=1,min_h=0,gap="$space.2",
            on_focus=function() focus_inside=true end,
            on_hover=function(inside: boolean) hover_inside=inside end,
            on_blur=function()
                focus_inside=false
                ui.after(0,function()
                    -- A successful action disables its own button and can
                    -- blur it. That is still an interaction inside this
                    -- surface, so keep the selection on the moved files.
                    if not focus_inside and not hover_inside and zeron.window().active and not discard:peek() and not w.conflict_open:peek() and not resolve_open:peek() then
                        selected:set({});anchor:set(nil)
                    end
                end)
            end,
            -- (Runs what the ⋯ menu asks, and asks what a command needs.)
            Commands {model=m,sort=sort,stage_all=stage_all,discard_all=function(all: boolean,pin: any) ask(paths(nil,true),all,pin) end,
                open_commit=function(c: any) if p.panel then Repo.open_commit(p.panel,m.id,c) end end},
            -- (Which repository, where the checkout holds more than one.)
            fm.show(function() return #w.repositories:get()>1 end,Dropdown {value=w.repository,label="Repository",items=function() local items={};for _,r in w.repositories:get() do table.insert(items,{value=r.path,label=r.name .. (if r.complete then "" else " (incomplete)")}) end;return items end}),
            -- The commit, first: its message (Ctrl+Enter commits) and the
            -- button, its ways (push, sync, amend) in the menu beside it.
            -- (One line: the message growing, Commit and its menu at its right.)
            ui.row {id="git-commit-box",w_full=true,gap="$space.1",items="start",
                ui.div {grow=1,min_w=0,
                    TextArea {value=m.message,size="sm",name="Commit message",placeholder="Message (Ctrl+Enter to commit)",w_full=true,rows=1,max_rows=6,
                        on_submit=function() if w.commit_reason()==nil then w.commit(w.amend:peek()) end end}},
                ui.row {shrink=0,gap="$space.1",items="center",
                    Button {function() return if w.busy:get() then "Working…" elseif w.amend:get() then "Amend" else "Commit" end,
                        disabled=function() return w.commit_reason()~=nil end,tooltip=ui.text {function() return w.commit_reason() or "Commit the staged changes" end},
                        on_click=function() w.commit(w.amend:peek()) end},
                    ContextMenu {width=220,hook=function(open: any) commit_menu=open end,items=function(): {any}
                        local pin=w.capture()
                        local function run(kind: string) return function() w.command_request:set({kind=kind,pin=pin}) end end
                        return {
                            {label="Commit and push",disabled=w.commit_reason()~=nil,on_select=run("commitPush")},
                            {label="Commit and sync",disabled=w.commit_reason()~=nil,on_select=run("commitSync")},
                            {separator=true},
                            {label="Amend last commit",checked=function() return w.amend:get() end,keep_open=true,on_select=function() w.toggle_amend() end},
                            {label="Undo last local commit",disabled=w.busy:peek(),on_select=run("undoCommit")},
                        }
                    end,
                        IconButton {icon="alt-arrow-down",label="More ways to commit",size="lg",tone="normal",border=1,border_color="$border.strong",bg="$surface.raised",on_mount=function(el: any) commit_anchor=el end,
                            on_click=function() if commit_menu and commit_anchor then commit_menu(commit_anchor.x,commit_anchor.y+commit_anchor.height) end end}},
                },
            },
            ui.row {class="git-branch-actions",w_full=true,provide={git_branch=branch_info},
                zeron.slot("branch",{direction="column",gap="$space.1",w_full=true,grow=1})},
            -- A clean tree says so, rather than an empty list and diff (the
            -- one fading into the other).
            ui.presence(function(): string?
                local n=#row_list:get()
                if n==0 then return if w.repo()~=nil then "clean" elseif w.error:get()~="" then "failed" else nil end
                return if n>MANY then "many" else "few"
            end,function(kind: string): Node
                if kind=="clean" then return ui.column {id="git-fork-clean",w_full=true,grow=1,min_h=0,
                    EmptyState {icon="check-circle",title="No changes",size="sm",fill=true,
                        body=function() local r=w.repo();local s=r and r.git;return if s and s.branch then `{s.branch} matches its last commit.` else "The working tree matches its last commit." end},
                } end
                if kind=="failed" then return ui.column {id="git-fork-failed",w_full=true,grow=1,min_h=0,
                    EmptyState {icon="git-branch",title="Couldn't read the working tree",size="sm",fill=true,body=function() return w.error:get() end,
                        action={label=zeron.t("try_again"),on_click=function() w.error:set("");m.refresh(true) end}},
                } end
                local function file_row(row: any): Node
                        if not row.file then return ui.row {w_full=true,h=ROW,items="center",
                            ui.button {label=row.title,grow=1,h_full=true,justify="start",px="$space.1",gap="$space.1",bg="#00000000",color="$text.secondary",text_size="$font.size.sm",on_click=function()
                                local key=`{w.repository:peek()}:{row.group}`;local next=table.clone(folded:peek());next[key]=not next[key];folded:set(next)
                            end,
                                Icon {name=function() return if folded:get()[`{w.repository:get()}:{row.group}`] then "alt-arrow-right" else "alt-arrow-down" end,size=12},
                                ui.text {row.title,weight="$font.weight.medium"}},
                            IconButton {icon=if row.group=="staged" then "minus" else "plus",label=if row.group=="staged" then "Unstage group" else "Stage group",size="sm",
                                disabled=function() return not w.can_stage(paths(row.group,true)) end,on_click=function() stage_paths(paths(row.group,true),row.group~="staged") end},
                        } end
                        local letter,color=status(row,w.repo())
                        return ContextMenu {items=function() return menu(row) end,
                            ui.row {class="git-file-row",w_full=true,h=ROW,gap="$space.1",items="center",rounded="$radius.md",pr="$space.1",
                                bg=function() local shown=chosen:get();return if selected:get()[row.key] or (shown and shown.key==row.key) then "$zeron.selected.flat.bg" else "#00000000" end,
                                hover={bg="$hover"},
                                ui.button {label=`{row.group} {row.file.path}`,grow=1,min_w=0,h_full=true,gap="$space.2",items="center",justify="start",
                                    bg="#00000000",on_key=list_key,on_click=function(e: any) select(row,e) end,
                                    on_mount=function(el: any) row_els[row.key]=el end,
                                    FileIcon {name=string.match(row.file.path,"[^/]+$") or row.file.path,dir=letter=="S",size=16},
                                    FadeText {if row.file.oldPath then `{row.file.oldPath} → {row.file.path}` else row.file.path,grow=1,color="$text.primary"},
                                },
                                fm.fade(function() return w.staging_pending(row.file.path)~=nil end,
                                    ui.text {function() return if w.staging_pending(row.file.path) then "Staging…" else "Unstaging…" end,text_size="$font.size.xs",color="$text.secondary"}),
                                IconButton {icon=if row.group=="staged" then "minus" else "plus",size="sm",
                                    label=function() local n=#row_paths(row)
                                        return `{if row.group=="staged" then "Unstage" else "Stage"} {if n>1 then `selected changes ({n} files)` else row.file.path}` end,
                                    disabled=function() return not w.can_stage(row_paths(row)) end,
                                    on_click=function() stage_paths(Selection.paths(w.repo(),selected:peek(),row.group,false,row),row.group~="staged") end},
                                ui.text {letter,w=16,shrink=0,align="center",color=color,font="$font.mono",text_size="$font.size.sm"},
                            },
                        }
                end
                local frame: {[any]: any}={id="git-source-control",ref=list_box,focusable=true,on_key=list_key,w=if p.wide then list_size else "100%",h=if p.wide then "100%" else list_size,shrink=0}
                local list: Node
                if kind=="many" then
                    frame.offset=list_offset
                    frame.heights=function() local heights={};for _ in row_list:get() do table.insert(heights,ROW) end;return heights end
                    frame.key=function(i: number) local r=row_list:get()[i];return if r then `{i}:{r.key}:{r.title or ""}:{w.revision:get()}` else tostring(i) end
                    frame.row=function(key: string): Node
                        local row=row_list:peek()[tonumber(string.match(key,"^(%d+):")) or 0]
                        return if row then file_row(row) else ui.div {}
                    end
                    list=ui.list(frame :: any)
                else
                    -- Each row by its `id`: a file staged or unstaged slides
                    -- to its new group, the rest closing up and making room;
                    -- new files fade in and discarded ones out.
                    table.insert(frame,fm.each(row_list,function(row: any): string return row.id end,file_row,{w_full=true}))
                    list=ui.scroll(frame :: any)
                end
                return (if p.wide then ui.row else ui.column) {w_full=true,grow=1,min_h=0,
                on_resize=function(size: any) split_room:set(if p.wide then size.w else size.h) end,
                list,
                -- The seam: the gap between them, a hairline down its middle,
                -- lit under the pointer and while dragged.
                ui.div {id="git-fork-seam",w=if p.wide then 8 else "100%",h=if p.wide then "100%" else 8,shrink=0,relative=true,
                    cursor=split.cursor,label="Resize file list",
                    on_hover=function(inside: boolean) seam_over:set(inside) end,
                    on_press=function(e: any)
                        if e.clicks==2 then split.size:set(split.default);return end
                        seam_from={at=if p.wide then e.x else e.y,size=math.clamp(split.size:peek(),split.least,list_most())};seam_held:set(true)
                    end,
                    on_pointer_move=function(e: any)
                        if not seam_from then return end
                        local want=seam_from.size+(if p.wide then e.x else e.y)-seam_from.at
                        seam_drag.at(want,split.least,list_most());split.size:set(math.clamp(want,split.least,list_most()))
                    end,
                    on_release=function() seam_from=nil;seam_held:set(false);seam_drag.release() end,
                    ui.div {absolute=true,left=if p.wide then 4 else 0,right=if p.wide then 3 else 0,top=if p.wide then 0 else 4,bottom=if p.wide then 0 else 3,
                        bg="$border.strong",pointer_events="none"},
                    ui.div {absolute=true,left=if p.wide then 3 else 0,right=if p.wide then 3 else 0,top=if p.wide then 0 else 3,bottom=if p.wide then 0 else 3,
                        rounded="$radius.full",bg="$text.tertiary",pointer_events="none",
                        opacity=seam.lit(function() return seam_over:get() or seam_held:get() end,seam_drag)}},
                ui.column {grow=1,min_w=0,min_h=0,gap="$space.1",
                    ui.text {function() local row=chosen:get();return if row then row.file.path else "" end,px="$space.2",truncate=true,color="$text.secondary",font="$font.mono",text_size="$font.size.sm"},
                    ui.show(function() local row=chosen:get();return row~=nil and w.staging_pending(row.file.path)==nil and not current_diff() end,
                        ui.text {zeron.t("diff.loading"),px="$space.2",color="$text.secondary"}),
                    ui.show(function() local d=current_diff();return d~=nil and d.error~=nil end,function()
                        return ui.row {w_full=true,items="center",gap="$space.2",px="$space.2",
                            ui.text {function() local d=current_diff();return if d then d.error or "" else "" end,grow=1,min_w=0,wrap=true,color="$text.secondary"},
                            Button {zeron.t("try_again"),tone="secondary",on_click=function() retry:add(1) end}}
                    end),
                    Changes.list {id="git-fork-diff",bare=true,columns=2,offset=diff_offset,
                        -- (Its rev, the diff's own: each diff that comes is
                        -- drawn anew, never another file's rows kept by key.)
                        files=function() local row,d=chosen:get(),current_diff();if not row or not d or d.error then return {} end
                            local f=Changes.file(row.file.path,"modified",0,0);f.rev=tostring(diff_version:get());return {f} end,
                        ranges=true,on_comment=function(path: string,key: string,line: any,range: any?)
                            local d=current_diff();if not d or d.error then return end
                            note:set("");writing:set({path=path,key=key,rows=range or {line},repository=d.repo,row=d.row})
                        end,
                        after=writer,
                        marks=function(path: string,key: string): string?
                            local c=current_comment()
                            if c and c.path==path then for _,item in c.rows do if git.line_key(item)==key then return "lit" end end end
                            for encoded,mark in zeron.composed() do
                                local ok,value=pcall(ui.json.decode,encoded)
                                if ok and value.p==path and (not mark.session or mark.session==m.id) then
                                    for _,line in value.k or {} do if line==key then return if mark.hovered then "lit" else "on" end end
                                end
                            end;return nil
                        end,
                        lines=function(_f: any) diff_version:get();return diff_cache or {} end},
                    ui.show(function() local d=current_diff();return d~=nil and d.truncated==true end,ui.text {"Partial diff: the file exceeds the display limit.",color="$text.secondary"}),
                },
            }
            end,fm.swap {w_full=true,grow=1,min_h=0}),
            ui.presence(function() return if discard:get() then "discard" else nil end,function(): Node
                local request=discard_request
                local preview,pin=request.preview,request.pin
                local n=preview.fileCount
                local sides=if preview.includeStaged then "staged and unstaged" else "unstaged"
                local alternative=if request.unstage then " Unstage keeps the current file contents." else ""
                return Dialog {open=discard,title="Discard these changes?",tone="danger",size="md",
                    body=`Discard {sides} changes in {n} {if n==1 then "file" else "files"}? A recovery copy will be kept for Undo discard.{alternative}`,
                    aside=if request.unstage then {label="Unstage",on_click=function()
                        local now=w.capture()
                        if pin.context.scope.cwd~=now.context.scope.cwd or pin.context.scope.device~=now.context.scope.device
                            or pin.params.repository~=now.params.repository or pin.params.expectedHead~=now.params.expectedHead
                            or pin.params.expectedBranch~=now.params.expectedBranch then
                            w.refuse("The repository or branch changed. Check the selection before unstaging.");return
                        end
                        -- The preview can also contain the old side of a rename. Git needs the original selection.
                        w.stage(request.unstage,false)
                    end} else nil,
                    confirm={label="Discard",on_click=function() w.confirm_discard(preview,pin) end}}
            end),
            Dialog {open=w.conflict_open,title="Stage files with conflict markers?",tone="danger",
                body=function() local n=w.conflict_count or 0
                    return `Conflict markers remain in {n} selected {if n==1 then "file" else "files"}. Resolve them first, or stage the current contents anyway.` end,
                confirm={label="Stage anyway",on_click=w.confirm_stage}},
            Dialog {open=resolve_open,title=function() local r=resolving:get();return if r then r.title else "" end,tone="danger",
                body=function() local r=resolving:get();return if r then r.body else "" end,
                confirm={label="Replace file contents",on_click=function()
                    local r=resolving:peek();if r then w.action({kind="resolveConflict",path=r.path,incoming=r.incoming},r.pin) end
                end}},
        }
    end)
end
