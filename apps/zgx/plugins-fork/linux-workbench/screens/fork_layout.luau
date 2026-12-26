local Prefs=require("./prefs")
-- The shell dock under the page: which chats show it, how tall, its edge.
-- (The tools rail is ./rail.)
local route=require("@app/screens/shell/route")
local M={RAIL=44,terminal=Prefs.persist("fork.terminal_dock",false),height=Prefs.persist("fork.terminal_height",280),open=ui.state("fork.terminal_open",0)}
-- Opening the dock is an explicit request for a shell. Merely visiting
-- another chat while it is open must not start one there.
function M.toggle_terminal()
    if M.terminal:peek() then M.terminal:set(false);return end
    local chat=route.session:peek();if not chat then return end
    local state=require("@app/screens/panel/state")
    local key=`dock:{chat.id}`
    if #state.of(key).tabs==0 then state.open(key,"terminal") end
    M.terminal:set(true)
end
function M.Dock(props: any): Node
    local seam=require("@ds/seam");local LEAST=160
    local from_y,from_h=0,0;local drag=seam.drag()
    local dragging=ui.use_state(false);local over=ui.use_state(false)
    local function limit(): number return math.max(LEAST,(props.room.height or 800)*0.55) end
    local function height(): number return math.clamp(M.height:get(),LEAST,limit()) end
    local function size(h: number) M.height:set(math.clamp(h,LEAST,limit())) end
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
        require("./terminal_dock") {expanded=M.terminal},
        -- Its top edge, dragged or keyed as the panel's is (screens/page).
        ui.div {id="fork-terminal-edge",absolute=true,left=0,right=0,top=0,h=ui.raw(6,"the edge's reach, clear of the toolbar's buttons"),cursor="row_resize",
            role="slider",label="Resize terminal",focusable=true,min=LEAST,max=8192,step=16,
            value=height,value_text=function() return `{math.floor(height())} points tall` end,
            on_change=size,focus={outline=0,bg="$border.strong"},
            on_key=function(e: any): boolean
                if e.key~="ArrowUp" and e.key~="ArrowDown" then return false end
                size(height()+(if e.shift then 64 else 16)*(if e.key=="ArrowUp" then 1 else -1));return true
            end,
            on_hover=function(inside: boolean) over:set(inside) end,
            on_press=function(e: any)
                if e.clicks==2 then M.height:set(280);return end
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
