--!strict
-- A tab's menu, as the panel's and the dock's tabs share it.

local locale = require("@ds/locale")
local keys = require("@app/screens/shell/keys")

local M = {}

function M.entries(does: { close: () -> (), close_side: (side: string?) -> (), reopen: (() -> ())? }): { any }
	local function shortcut(id: string): string?
		local combo = keys.combo(id)
		return if combo ~= "" then combo else nil
	end
	local function side(which: string?): () -> ()
		return function()
			does.close_side(which)
		end
	end
	return {
		{ label = locale.s("panel.tab.close"), icon = "close-thin", shortcut = shortcut("shell.close"), on_select = does.close },
		{ label = locale.s("panel.tab.close_others"), on_select = side(nil) },
		{ label = locale.s("panel.tab.close_left"), on_select = side("left") },
		{ label = locale.s("panel.tab.close_right"), on_select = side("right") },
		{ label = locale.s("panel.tab.reopen"), icon = "restart", shortcut = shortcut("shell.reopen_tab"), disabled = does.reopen == nil, on_select = does.reopen or function() end },
	}
end

return M
