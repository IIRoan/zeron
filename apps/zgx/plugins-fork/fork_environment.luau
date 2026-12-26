--!strict
-- Register an environment beside the project's settings and on the chat panel.
return function(zeron: any, tab: { kind: string, title: string, icon: string, key: string })
	local Model = require("./model")(zeron)
	local Settings = require("./settings")(zeron, Model)
	local View = require("./view")(zeron, Model)
	local PanelHome = require("@ds/panel_home")
	zeron.place {
		at = "slot:linux-workbench.project-environment",
		after = function(): Node
			local project = zeron.context("project")
			local context = Model.context(nil, if type(project) == "table" then project.id else project)
			return if context then Settings { model = Model.get(context) } else ui.div {}
		end,
	}

	zeron.tab(tab.kind, function(current: any): Node
		local data = current.data or {}
		return View { session = data.session, project = data.project, panel = zeron.context("panel") }
	end)

	zeron.place {
		at = "hook:panel.empty",
		after = function(): Node
			local session = zeron.context("session")
			local panel = zeron.context("panel")
			if not panel or not session or not session.project then return ui.div {} end
			return PanelHome.Choice {
				id = tab.kind .. "-open",
				icon = tab.icon,
				label = tab.title,
				key = tab.key,
				kind = tab.kind,
				on_click = function()
					panel.open_tab {
						kind = tab.kind,
						title = tab.title,
						icon = tab.icon,
						data = { session = session.id, project = session.project },
					}
				end,
			}
		end,
	}
end
