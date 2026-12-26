local Prefs=require("./prefs")
-- The Linux fork's workbench: tools at the left, project chats at the
-- right. Services is a left tool; ordinary shells have an optional dock.
local ds=require("@ds")
local route=require("@app/screens/shell/route")
local state=require("@app/screens/panel/state")
local levels=require("@app/screens/shell/levels")
local target_of=require("@app/screens/files/paths").target_of
local M={height=Prefs.persist("fork.terminal_height",280),open=ui.state("fork.terminal_open",0),full=ui.state("fork.terminal_full",false)}
local plugins=ui.shared("plugins",{list={}} :: any)
-- Which chats show the dock. Its tabs are their checkout's: chats on one share them.
local docks=Prefs.persist("fork.terminal_docks",{} :: {[string]: boolean})
-- (Before 2.0 it was one switch for every chat: on, the chat in front starts with it.)
local was_on=Prefs.persist("fork.terminal_dock",false)
ui.effect(function()
    local chat=route.session:get()
    if chat and was_on:peek() then was_on:set(false);docks:set_key(chat.id,true) end
end)
M.terminal=ui.computed(function(): boolean
    local chat=route.session:get();return chat~=nil and docks:get()[chat.id]==true
end)
function M.dock_key(): string?
    local chat=route.session:get();if not chat then return nil end
    local target=target_of(route.project,chat)
    return if target and target.root then `dock:{target.device or ""}:{target.root}` else `dock:{chat.id}`
end
function M.set_dock(on: boolean)
    local chat=route.session:peek()
    if chat then docks:set_key(chat.id,if on then true else nil) end
end
-- Opening the dock is an explicit request for a shell. Merely visiting
-- another chat whose dock is open must not start one there.
function M.show_dock()
    local key=M.dock_key();if not key then return end
    if #state.of(key).tabs==0 then state.open(key,"terminal") end
    M.set_dock(true);levels.take("dock")
end
function M.toggle_terminal()
    if M.terminal:peek() then M.set_dock(false) else M.show_dock() end
end
-- A project's action, as a tab of its own.
function M.run(title: string,run: any)
    local key=M.dock_key();if not key then return end
    state.open(key,"terminal",{title=title,run=run});M.set_dock(true);levels.take("dock")
end
-- A terminal from the panel, and back to it: the same one.
function M.take_in(from: string,id: string)
    local key=M.dock_key()
    if key and state.transfer(from,id,key) then M.set_dock(true);levels.take("dock") end
end
function M.give_back(id: string)
    local from,to=M.dock_key(),state.key(route.session:peek(),nil)
    if from and to and state.transfer(from,id,to) then
        require("@app/screens/shell/view").set_files(true);levels.take("panel")
    end
end
function M.enabled(id: string): boolean
    for _,plugin in plugins:get().list or {} do if plugin.id==id then return plugin.status=="on" end end
    return false
end
-- The chat list's width as it shows (none while folded, hidden for room,
-- or under settings).
function M.list_w(): number
    local fit=require("@app/screens/shell/fit");local view=require("@app/screens/shell/view")
    if view.collapsed:get() or not fit.current:get().sidebar or route.current:get().name=="settings" then return 0 end
    -- (Its width as the list keeps it (screens/sidebar), not its module:
    -- loaded from here, it would declare its commands twice.)
    return math.min(Prefs.persist("shell_sidebar_width",256):get(),fit.sidebar_room:get())
end
-- The title bar's box at the window's right (screens/title_bar): over the
-- chat list, or, folded, what its controls, the page's and the window's
-- buttons take (the panel toggle's 24 and its gap the page's).
function M.bar_w(): number
    return math.max(M.list_w(),ds.TitleBar.controls_end()+ds.TitleBar.actions_right()+32)
end
-- The tools rail: the theme's background, a hairline at its right, its
-- tools from under the title bar's line down (the desktop app's 44 wide,
-- a tool 44 high).
function M.Activity(): Node
    local function panel(): any return require("@app/screens/panel") end
    local view=require("@app/screens/shell/view");local fit=require("@app/screens/shell/fit")
    local search=require("./files_search")
    -- The tab in front of the tools panel, while the panel shows: its tool
    -- is lit. (Settings stand in the panel's place.)
    local front=ui.computed(function(): any
        local chat=route.session:get()
        if not chat or route.current:get().name=="settings" or not view.files:get() or not fit.current:get().right then return nil end
        local s=state.of(state.key(chat,nil))
        for _,tab in s.tabs do if tab.id==s.active then return tab end end
        return nil
    end)
    local function plugin_in_front(id: string): () -> boolean
        return function() local tab=front:get();return tab~=nil and tab.kind=="plugin" and tab.plugin==id end
    end
    local function exploring(mode: string): () -> boolean
        return function() local tab=front:get();return tab~=nil and tab.kind=="files" and search.mode:get()==mode end
    end
    -- One tool. `needs`: what it's for, said while no chat is open to use it on.
    local function tool(icon: string,label: string,needs: string?,on: () -> boolean,run: (chat: any) -> ()): Node
        -- (A tooltip that is plain words is Zeron's own chip; one that is a
        -- function is a card. So: a button for each of the two.)
        local function button(idle: boolean): Node
            return ds.IconButton {icon=icon,label=label,lit=on,selected=on,disabled=idle,tooltip_side="right",
                tooltip=if idle then `{label} · open a chat {needs}` else label,
                on_click=function() run(route.session:peek()) end}
        end
        if not needs then return button(false) end
        return ui.show(function() return route.session:get()~=nil end,button(false),button(true))
    end
    local function plugin_tool(plugin: string,kind: string,icon: string,label: string,needs: string?,title: string?): Node
        return ui.show(function() return M.enabled(plugin) end,tool(icon,label,needs,plugin_in_front(plugin),function(chat: any)
            if not chat then route.plugin_page(plugin,"running-services");return end
            panel().open_plugin_tab(chat,{plugin=plugin,kind=kind,title=title or label,data={session=chat.id,project=chat.project}})
        end))
    end
    return ui.column {id="fork-activity",role="toolbar",label="Tools",w=44,h_full=true,shrink=0,items="center",gap=0,bg="$zeron.window",border_sides={0,1,0,0},border_color="$border",
        theme={["zeron.icon_button.md"]=44},
        -- The mark at its top, as tall as the title bar, a hairline under
        -- it (the desktop app's workbench brand).
        ui.div {id="fork-brand",w=44,h=ui.raw(38,"the title bar's line"),shrink=0,items="center",justify="center",
            border_sides={0,0,1,0},border_color="$border",role="img",label="Solace",tooltip="Solace",tooltip_placement={side="right",align="center",offset=6},
            ui.svg {src=`code:{require("../ui/solace_logo")}`,w=26,h=26,tint="$text.primary",aria_hidden=true}},
        tool("folder","Explorer","to use its checkout",exploring("files"),function() search.mode:set("files");panel().show_files() end),
        tool("magnifer","Find in Files","to search its checkout",exploring("code"),function() search.show() end),
        plugin_tool("zeron-git","git-changes","git-branch","Source control","to use its checkout"),
        -- A browser tab beside the chat, in one click (the panel's home offers
        -- it too). The globe is the browser's alone: Services wear their grid.
        tool("global","Browser","to browse beside it",function() local tab=front:get();return tab~=nil and tab.kind=="browser" end,function(chat: any)
            if chat then panel().open_url(chat,nil) end
        end),
        -- (With no chat, the services running anywhere.)
        plugin_tool("project-services","services","widget","Project services",nil,"Services"),
        -- The project's environment (the Linux fork's Sandbox and Windows VM
        -- plugins): their tabs beside the chat.
        plugin_tool("project-sandbox","sandbox","shield-check","Sandbox","to see its project's sandbox"),
        plugin_tool("windows-vm","windows-vm","monitor","Windows VM","to see its project's Windows machine"),
        tool("terminal","Shell terminal","to use its checkout",function() return M.terminal:get() and route.session:get()~=nil end,M.toggle_terminal),
    }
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
    local function size(h: number) M.full:set(false);M.height:set(math.clamp(h,LEAST,limit())) end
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
        border_sides={1,0,0,0},border_color="$border.subtle",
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
                if e.clicks==2 then M.full:set(false);M.height:set(280);return end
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
