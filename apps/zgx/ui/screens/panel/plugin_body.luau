--!strict
-- A plugin's tab, in the panel or the shell dock: a place the plugin draws in (`zeron.tab`), and what stands there while it's off.
local ds = require("@ds")

return function(tab: any): Node
	return ui.column {
		grow = 1,
		w_full = true,
		provide = { tab = { kind = tab.plugin_kind, title = tab.title, data = tab.data } },
		ui.column {
			class = `plugin-tab plugin-{tab.plugin or ""}`,
			grow = 1,
			w_full = true,
			ds.EmptyState {
				icon = "widget",
				size = "sm",
				fill = true,
				title = (tab.title or ui.t("panel.tab.plugin")) :: any,
				body = ui.t("panel.plugin_off") :: any,
			},
		},
	}
end
