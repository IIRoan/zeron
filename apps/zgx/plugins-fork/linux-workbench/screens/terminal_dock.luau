local ds=require("@ds")
local route=require("@app/screens/shell/route")
local state=require("@app/screens/panel/state")
local Terminal=require("@app/screens/panel/terminal")
local fm=require("../ui/fork_motion")
local TabStrip=require("@ds/tab_strip")
return ui.component(function(p: any): Node
    local asking=ui.use_state(false);local pending: any=nil
    local function key(): string local c=route.session:get();return `dock:{if c then c.id else ""}` end
    local function active(): any local s=state.of(key());return if s.active then state.find(key(),s.active) else nil end
    local function add() state.open(key(),"terminal") end
    -- The tabs' keys, and the refs they move the focus by, as the panel's.
    local refs: {[string]: any}={}
    local function order(): {string} local ids={};for _,tab in state.of(key()).tabs do table.insert(ids,tab.id) end;return ids end
    local function show(id: string) state.activate(key(),id) end
    local function empty(): boolean return state.of(key()).active==nil end
    -- Switching chats with the dock open must not create unused shells.
    -- Its empty state offers New terminal; only an explicit action opens one.
    local function close()
        local tab=active();if not tab then return end
        local k=key()
        Terminal.closing(tab,function(busy: boolean)
            if busy then pending={key=k,tab=tab};asking:set(true)
            else Terminal.close(tab);state.close(k,tab.id) end
        end)
    end
    return ui.column {id="fork-terminal-dock",w_full=true,h_full=true,min_h=0,on_key=function(e: any): boolean
        if e.cmd and string.lower(e.key)=="w" then close();return true end;return false
    end,
        ui.row {id="fork-terminal-toolbar",w_full=true,h=36,shrink=0,pl="$space.2",pr="$space.2",gap="$space.1",items="center",border_sides={0,0,1,0},border_color="$border.subtle",
            ui.text {"Terminals",text_size="$font.size.sm",weight="$font.weight.semibold"},
            ui.scroll_x {grow=1,min_w=0,h=30,
                ui.row {role="tablist",label="Terminals",h_full=true,items="center",gap="$space.1",ui.each(ui.computed(function() return state.of(key()).tabs end),function(tab: any): Node
                    local ref=ui.ref();refs[tab.id]=ref
                    ui.on_cleanup(function() if refs[tab.id]==ref then refs[tab.id]=nil end end)
                    local function on(): boolean return state.of(key()).active==tab.id end
                    return ds.IconButton {ref=ref,role="tab",label=`Terminal {tab.n or 1}`,size="sm",lit=on,selected=on,
                        on_click=function() show(tab.id) end,on_key=TabStrip.keys(tab.id,order,show,function(id: string) return refs[id] end),
                        ui.text {`{tab.n or 1}`,text_size="$font.size.xs",tabular=true}}
                end,fm.rows {key=function(tab: any) return tab.id end,direction="row"})}},
            ds.IconButton {icon="plus",label="New terminal",size="sm",tone="quiet",on_click=add},
            ds.IconButton {icon="close",label="Close terminal",size="sm",tone="quiet",disabled=empty,on_click=close},
            ds.IconButton {icon="alt-arrow-down",label="Hide terminals",size="sm",tone="quiet",on_click=function() p.expanded:set(false) end}},
        ui.show(p.expanded,ui.presence(function() local t=active();return if t then `{key()}:{t.id}` else "" end,function(which: string): Node
            local tab=active();if not tab then return ds.EmptyState {title="No terminal open",size="sm",fill=true,action={label="New terminal",on_click=add}} end
            return Terminal.Terminal {key=key(),tab=tab.id,session=route.session,project=route.project}
        end,fm.swap {w_full=true,grow=1,min_h=0})),
        ds.Dialog {open=asking,title="Close running terminal?",body="The terminal still has a running process. Closing it stops that process.",tone="danger",confirm={label="Close terminal",on_click=function()
            if pending then Terminal.close(pending.tab);state.close(pending.key,pending.tab.id);pending=nil end
        end}},
    }
end)
