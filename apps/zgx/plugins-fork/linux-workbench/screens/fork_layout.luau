local Prefs=require("./prefs")
-- The shell dock under the page: which chats show it, how tall, its edge.
-- (The tools rail is ./rail.)
local route=require("@app/screens/shell/route")
local state=require("@app/screens/panel/state")
local levels=require("@app/screens/shell/levels")
local target_of=require("@app/screens/files/paths").target_of
local store=require("@app/screens/chat/store")
local splits=require("@app/screens/shell/split")
local view=require("@app/screens/shell/view")
local M={RAIL=44,BAR=36,height=Prefs.persist("fork.terminal_height",280),open=ui.state("fork.terminal_open",0)}
-- Chats on a checkout share tabs, but each chooses how it shows them.
-- A saved boolean is a dock from before maximisation was per chat.
type Dock = { shown: boolean, full: boolean }
local docks=Prefs.persist("fork.terminal_docks",{} :: {[string]: Dock | boolean})
splits.sweeps.docks=splits.clear(docks)
-- (Before 2.0 it was one switch for every chat: on, the chat in front starts with it.)
local was_on=Prefs.persist("fork.terminal_dock",false)
ui.effect(function()
    local chat=route.session:get()
    if chat and was_on:peek() then was_on:set(false);docks:set_key(chat.id,true) end
end)
local function current(): Dock
    local chat=route.session:get()
    local dock=if chat then docks:get()[chat.id] else nil
    return if type(dock)=="table" then dock else {shown=dock==true,full=false}
end
M.terminal=ui.computed(function(): boolean return current().shown end)
M.full=ui.computed(function(): boolean return current().full end)
function M.set_full(full: boolean)
    local chat=route.session:peek()
    if chat and M.terminal:peek() and full~=M.full:peek() then
        docks:set_key(chat.id,{shown=true,full=full})
    end
end
local LEAST_LIST=require("@app/screens/shell/fit_policy").SIDEBAR_MIN
-- What was asked of the dock while its chat's worktree was being made, opened there once it is.
local held=ui.state("fork.terminal_held",{} :: {[string]: {any}})
-- Whether the chat in front stands in its project's folder only until its worktree is made.
function M.waiting(): boolean
    return store.awaits_worktree(route.session:get(),route.project:get())
end
function M.dock_key(): string?
    local chat=route.session:get();if not chat or M.waiting() then return nil end
    -- (Without a folder of its own yet, its own dock, not the project's.)
    if not chat.cwd or chat.cwd=="" then return `dock:{chat.id}` end
    local target=target_of(route.project,chat)
    return if target then `dock:{target.device or ""}:{target.root}` else `dock:{chat.id}`
end
-- The room the window's controls take over the sheet: none while the chat list is
-- there (they stand over it), a bar's without it. Moves with the list.
function M.bar(): number
    if route.current:get().name=="settings" then return M.BAR end
    local controls,area=ui.window.controls:get(),ui.window.titlebar_area:get()
    if controls and area and controls.x<area.x and controls.x+controls.width>M.RAIL then return M.BAR end
    return M.BAR*(1-math.clamp(view.sidebar_shown:get()/LEAST_LIST,0,1))
end
local function open(extra: any?)
    local key=M.dock_key();local chat=route.session:peek()
    if key then state.open(key,"terminal",extra)
    elseif chat then
        local list=table.clone(held:peek()[chat.id] or {})
        if extra or #list==0 then table.insert(list,extra or {});held:set_key(chat.id,list) end
    end
end
M.open_shell=open
ui.effect(function()
    local chat,key=route.session:get(),M.dock_key()
    if not chat or not key then return end
    local own=`dock:{chat.id}`
    ui.after(0,function()
        if key~=own then for _,t in table.clone(state.of(own).tabs) do state.transfer(own,t.id,key) end end
        local list=held:peek()[chat.id]
        if list then
            held:set_key(chat.id,nil)
            for _,extra in list do state.open(key,"terminal",if next(extra) then extra else nil) end
        end
    end)
end)
function M.set_dock(on: boolean)
    local chat=route.session:peek()
    if not chat then return end
    local full=M.full:peek()
    docks:set_key(chat.id,if on or full then {shown=on,full=full} else nil)
    -- (Hidden while it waits: no shell after all. An action asked for still runs.)
    local list=held:peek()[chat.id]
    if list and not on then
        local runs={};for _,extra in list do if next(extra) then table.insert(runs,extra) end end
        held:set_key(chat.id,if #runs>0 then runs else nil)
    end
end
-- Opening the dock is an explicit request for a shell. Merely visiting
-- another chat whose dock is open must not start one there.
function M.show_dock()
    if not route.session:peek() then return end
    local key=M.dock_key();if not key or #state.of(key).tabs==0 then open() end
    M.set_dock(true);levels.take("dock")
end
function M.toggle_terminal()
    if M.terminal:peek() then M.set_dock(false) else M.show_dock() end
end
-- A project's action, as a tab of its own.
function M.run(title: string,run: any)
    if not route.session:peek() then return end
    open({title=title,run=run});M.set_dock(true);levels.take("dock")
end
-- A plugin's tab beside the shells: a service's log. One that's open comes forward.
function M.show_plugin(tab: any)
    local key=M.dock_key();if not key then return end
    local data=tab.data or {};local found: string?=nil
    for _,t in state.of(key).tabs do
        if t.kind=="plugin" and t.plugin==tab.plugin and t.plugin_kind==tab.kind and (t.data or {}).key==data.key then found=t.id end
    end
    if found then state.choose(key,found)
    else state.open(key,"plugin",{plugin=tab.plugin,plugin_kind=tab.kind,title=tab.title,icon=tab.icon,data=data}) end
    M.set_dock(true);levels.take("dock")
end
-- A terminal from the panel, and back to it: the same one.
function M.take_in(from: string,id: string)
    local key=M.dock_key()
    if key and state.transfer(from,id,key) then M.set_dock(true);levels.take("dock") end
end
function M.give_back(id: string)
    local from,to=M.dock_key(),state.key(route.session:peek(),nil)
    if from and to and state.transfer(from,id,to) then
        if #state.of(from).tabs==0 then M.set_dock(false) end
        require("@app/screens/shell/view").set_files(true);levels.take("panel")
    end
end
function M.Dock(props: any): Node
    local seam=require("@ds/seam");local LEAST=160
    local from_y,from_h=0,0;local drag=seam.drag()
    local dragging=ui.use_state(false);local over=ui.use_state(false)
    local function limit(): number return math.max(LEAST,(props.room.height or 800)*0.55) end
    local function height(): number
        if M.full:get() then return math.max(LEAST,(props.room.height or 800)-36) end
        return math.clamp(M.height:get(),LEAST,limit())
    end
    local function size(h: number) M.set_full(false);M.height:set(math.clamp(h,LEAST,limit())) end
    -- How far open it is, 0 to 1: eased as it opens and closes, as the
    -- shell's own columns are (@ds/motion, at once with motion reduced); a
    -- drag sizes it at once.
    local motion=require("@ds/motion")
    local easing: any=nil;local first=true
    ui.effect(function()
        local to=if M.terminal:get() and route.session:get()~=nil then 1 else 0
        if easing then easing:cancel();easing=nil end
        -- (As it was left, at once, when the window opens.)
        if first or motion.reduced_now() then M.open:set(to) else easing=anime.animate(M.open,{value=to,duration=motion.BASE,ease=motion.EASE}) end
        first=false
    end)
    return ui.show(function() return M.open:get()>0 end,ui.column {
        id="fork-terminal-container",w_full=true,h=function() return height()*M.open:get() end,shrink=0,relative=true,overflow="hidden",
        border_sides={1,0,0,0},border_color="$border",
        require("./terminal_dock") {},
        -- Its top edge, dragged or keyed as the panel's is (screens/page).
        ui.div {id="fork-terminal-edge",absolute=true,left=0,right=0,top=0,h=ui.raw(6,"the edge's reach, clear of the toolbar's buttons"),cursor="row_resize",
            role="slider",label=ui.t("panel.dock.resize"),focusable=true,min=LEAST,max=8192,step=16,
            value=height,value_text=function() return `{math.floor(height())} points tall` end,
            on_change=size,focus={outline=0,bg="$border.strong"},
            on_key=function(e: any): boolean
                if e.key~="ArrowUp" and e.key~="ArrowDown" then return false end
                size(height()+(if e.shift then 64 else 16)*(if e.key=="ArrowUp" then 1 else -1));return true
            end,
            on_hover=function(inside: boolean) over:set(inside) end,
            on_press=function(e: any)
                if e.clicks==2 then M.set_full(false);M.height:set(280);return end
                from_y,from_h=e.y,height();dragging:set(true)
            end,
            on_pointer_move=function(e: any) if dragging:peek() then
                local want=from_h+from_y-e.y;drag.at(want,LEAST,limit());size(want)
            end end,
            on_release=function() dragging:set(false);drag.release() end,
            ui.div {absolute=true,left=0,right=0,top=0,h=2,pointer_events="none",bg="$border.strong",
                opacity=seam.lit(function() return over:get() or dragging:get() end,drag)}},
    })
end
return M
