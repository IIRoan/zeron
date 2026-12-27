-- The open chat's checkout, first in Source control's toolbar: whose changes
-- these are, and the way to the project's other checkouts.
local ds = require("@ds")
local control = require("@ds/control")
local locale = require("@ds/locale")
local route = require("@app/screens/shell/route")
local worktrees = require("@app/screens/worktrees/data")
local worktree_actions = require("@app/screens/worktrees/actions")
local Card = require("@app/screens/worktrees/card")

return ui.component(function(_: any): Node
	local function chat(): any
		return worktrees.chat(route.chat:get().session)
	end
	local function name(): string
		return worktrees.checkout_name(chat()) or ""
	end
	return ui.show(function(): boolean
		return name() ~= ""
	end, function(): Node
		return ui.button {
			id = "git-checkout",
			label = function(): string
				return locale.s("shell.header.checkout", { name = name() })
			end,
			h = "$zeron.size.button_sm",
			min_w = 0,
			px = "$zeron.space.tight",
			gap = "$zeron.space.tight",
			items = "center",
			rounded = "$radius.md",
			bg = "#00000000",
			border = 0,
			color = "$text.secondary",
			hover = { bg = "$hover", color = "$text.primary" },
			active = { bg = "$pressed" },
			focus = control.ring,
			tooltip = Card { chat = chat },
			tooltip_placement = { side = "bottom", align = "start", offset = 6 },
			on_click = function()
				local c = worktrees.chat(route.chat:peek().session)
				if c then
					worktree_actions.show(c)
				end
			end,
			ui.presence(function(): string
				local at = worktrees.checkout_of(chat())
				return if at and at.main then "folder" else "worktree"
			end, function(icon: string): Node
				return ds.Icon { name = icon :: any, size = 16 }
			end),
			ui.text { name, literal = true, truncate = true, min_w = 0, max_w = 120, text_size = "$font.size.sm" },
		}
	end)
end)
