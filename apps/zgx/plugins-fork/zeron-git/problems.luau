--!strict
-- What's wrong with a checkout, said by one control in the panel's head
-- (fork_notice), so the lists under it stay where they are.
local Notice=require("./fork_notice")

return function(zeron: any,words: any)
    return function(m: any,view: string): Node
        local w=m.workbench
        return Notice {id="git-problem",align="start",items=function(): {any}
            local list={}
            local here=view=="changes" and m.scope:get()=="working"
            local repo=w.repo()
            local said=w.error:get()
            -- (With nothing read, the working tree itself says so.)
            if said~="" and not (here and repo==nil) then
                -- A read's in the background is asked again; what you did is only put away.
                table.insert(list,{title=if said==w.quiet_error then "Couldn't refresh Git" else "Git couldn't finish",body=said,
                    action=if said==w.quiet_error then {label=zeron.t("try_again"),on_click=function() w.error:set("");m.refresh(true) end} else nil,
                    dismiss=function() w.error:set("") end})
            end
            local act=m.act_problem:get()
            if act then
                local why=words(act.problem,m.status:get())
                table.insert(list,{title=if act.what=="fetch" then zeron.s("history.fetch_failed") else why.title,body=why.body,dismiss=function() m.act_problem:set(nil) end})
            end
            if repo and not repo.complete then
                table.insert(list,{tone="warning",title="Repository status is incomplete",body="Refresh before changing files.",
                    action={label="Refresh",on_click=function() m.refresh(true) end}})
            end
            -- (The working tree shows a merge and its conflicts itself.)
            local s=m.status:get()
            if view=="changes" and not here and s and (s.state or (s.conflicts or 0)>0) then
                local conflicts=(s.conflicts or 0)>0
                table.insert(list,{tone="warning",title=if conflicts then zeron.s("conflicts.title",{n=s.conflicts}) else zeron.s(`state.{s.state or "merge"}`),
                    body=if conflicts then zeron.s("conflicts.body") else zeron.s("state.commit_to_finish")})
            end
            return list
        end,eager=function(): boolean
            local said=w.error:get()
            return (said~="" and said~=w.quiet_error) or m.act_problem:get()~=nil
        end,since=function(): number? return if m.act_problem:get() then nil else w.began end}
    end
end
