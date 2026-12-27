--!strict
local zeron = require("./fork_sdk")(require("./zeron")("project-services"), "project-services")
local Model = require("./model")(zeron)
local Running = require("./running")(zeron, Model)
local View, Setup = require("./view")(zeron, Model, Running)
local PanelHome = require("@ds/panel_home")
local Log = require("./log")(zeron, Model)

zeron.page {id="running-services",title="Running services",icon="widget",build=function(): Node
    return ui.scroll {w_full=true,h_full=true,
        ui.column {w_full=true,p="$space.4",max_w=900,gap="$space.3",
            Running {}}}
end}

-- Foreground chat selection owns the checkout handoff. Polling and opening
-- settings never activates an environment; shells can stay selected below.
-- (A chat's page is the route "session": zeron.route's names.) Only a
-- change of checkout claims one: another chat in the same checkout, the
-- window refocused or a return from another page claims nothing again, as
-- the old app's last activation (crates/ui/src/plugins/services/panel.rs).
local desired: any=nil;local last="";local handing_off=false
local function handoff()
    if handing_off or not desired then return end
    local context=desired
    local scope=`{context.scope.device}:{context.project}:{context.scope.cwd}`
    if last==scope then return end
    last=scope;handing_off=true
    local m=Model.get(context)
    -- Which app services ran elsewhere, asked before they move.
    local before: any=nil
    local function activate()
        m.activate(function(err: any?)
            handing_off=false
            if before and not err then Model.moved(context):set(before) end
            handoff()
        end)
    end
    zeron.workbench("ListActiveProjectServices",context,{}):after(function(runs: any)
        for _,run in runs or {} do
            if not run.shared and run.checkoutPath~=context.scope.cwd then
                before={from=if run.checkoutPath==context.root then "the main checkout" else string.match(run.checkoutPath,"([^/]+)/*$") or run.checkoutPath}
            end
        end
        local settings=if before then zeron.workbench("GetWorktreeSettings",context,{}) else nil
        if not settings then activate();return end
        settings:after(function(snapshot: any)
            -- (A group per worktree: nothing moves.)
            if snapshot.defaults and snapshot.defaults.serviceMode=="parallel" then before=nil end
            activate()
        end,activate)
    end,activate)
end
ui.effect(function()
    local route=zeron.read("route");local window=zeron.window()
    local session=zeron.read("session")
    desired=if route and route.name=="session" and window.shown and window.active and session then Model.context(session,nil) else nil
    handoff()
end)

-- On the tools rail (Linux Workbench's): a dot while one of the open chat's
-- services has failed, from what was last read of them.
zeron.place {at="slot:linux-workbench.rail.services",after=function(): Node
    -- (The rail's chat, held from the build: Settings has none of its own.)
    local live=zeron.live("session")
    local function chat(): string? local s=live();return if s then s.id else nil end
    local function failed(): boolean
        local session=chat()
        local context=if session then Model.context(session,nil) else nil
        local snapshot=if context then Model.get(context).snapshot:get() else nil
        for _,run in if snapshot then snapshot.runs or {} else {} do if run.status=="failed" then return true end end
        return false
    end
    -- (On its tab too.)
    ui.effect(function()
        local session,bad=chat(),failed()
        if session then zeron.badge(session,"services",if bad then {dot="failed"} else nil) end
    end)
    return ui.show(failed,ui.div {id="services-rail-failed",mt="$space.3",mr="$space.2",w="$zeron.size.dot",h="$zeron.size.dot",rounded="$radius.full",bg="$zeron.status.failed"})
end}

-- Its worktree settings, a section of the project's page in Settings →
-- Projects (Linux Workbench's).
zeron.place {at="slot:linux-workbench.project-settings",after=function(): Node
    local project=zeron.context("project")
    local context=Model.context(nil,if type(project)=="table" then project.id else project);if not context then return ui.div {} end
    context.key ..= ":settings-page"
    return Setup {model=Model.get(context)}
end}

zeron.tab("services", function(tab: any): Node
    return View { session = tab.data and tab.data.session, project = tab.data and tab.data.project, panel = zeron.context("panel") }
end)

zeron.tab(Log.KIND, function(tab: any): Node
    local data = tab.data or {}
    return Log.Log { service = data.service, session = data.session, project = data.project }
end)
-- (The shell dock has it while one of its tabs is a log.)
zeron.place { at = "slot:linux-workbench.dock", after = function(): Node
    local session = zeron.context("session")
    return if session then Log.Watch { session = session.id } else ui.div {}
end }

local function open(panel: any, session: string?, project: string?)
    panel.open_tab { kind = "services", title = "Services", icon = "widget",
        data = {session = session, project = project} }
end

zeron.place { at = "hook:panel.empty", after = function(): Node
    local session = zeron.context("session")
    local panel = zeron.context("panel")
    if not panel or not session or not session.project then return ui.div {} end
    return PanelHome.Choice { id = "services-open", icon = "widget", label = "Services", key = "S", kind = "services",
        on_click = function() open(panel, session.id, session.project) end }
end }
