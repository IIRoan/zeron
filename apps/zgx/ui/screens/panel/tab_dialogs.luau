--!strict
-- What a tab asks before it goes, and its new name: the same in the panel and the dock. `new()` for a strip; put its `node` beside it.

local ds = require("@ds")

local M = {}

export type Ask = { title: string, why: "unsaved" | "running", yes: () -> () }
export type Dialogs = { ask: (ask: Ask) -> (), rename: (title: string, done: (title: string) -> ()) -> (), node: Node }

function M.new(): Dialogs
	local asking, naming = ui.use_state(false), ui.use_state(false)
	-- (What to do on yes stays out of the state, which holds no functions.)
	local asked = ui.use_state({ title = "", why = "running" })
	local yes: (() -> ())? = nil
	local name = ui.use_state("")
	local named: ((title: string) -> ())? = nil
	local function save()
		naming:set(false)
		if named then
			named(string.match(name:peek(), "^%s*(.-)%s*$") or "")
		end
	end
	return {
		ask = function(ask: Ask)
			asked:set({ title = ask.title, why = ask.why })
			yes = ask.yes
			asking:set(true)
		end,
		rename = function(title: string, done: (title: string) -> ())
			named = done
			name:set(title)
			naming:set(true)
		end,
		node = ui.div {
			ds.Dialog {
				open = asking,
				title = function(): string
					return ui.t("panel.close_question.title", { title = asked:get().title }):get()
				end,
				body = function(): string
					return ui.t(`panel.close_question.{asked:get().why}`):get()
				end,
				confirm = {
					label = ui.t("panel.tab.close") :: any,
					on_click = function()
						if yes then
							yes()
						end
					end,
				},
			},
			ds.Dialog {
				open = naming,
				size = "sm",
				title = ui.t("panel.tab.rename") :: any,
				confirm = { label = ui.t("panel.tab.rename_save") :: any, on_click = save },
				ds.TextField { value = name, label = ui.t("panel.tab.name") :: any, w_full = true, autofocus = true },
			},
		},
	}
end

return M
