--!strict
-- What a tab asks before it goes, and its new name: the same in the panel and the dock. `new()` for a strip; put its `node` beside it.

local ds = require("@ds")

local M = {}

-- A dialog's way out, before the next comes in.
local NEXT_MS = 200

-- `tab`: whose question it is, one a tab at a time; `still` whether it's still worth asking as its turn comes.
export type Ask = { tab: string, title: string, why: "unsaved" | "running", yes: () -> (), still: (() -> boolean)? }
export type Dialogs = { ask: (ask: Ask) -> (), rename: (title: string, done: (title: string) -> ()) -> (), node: Node }

function M.new(): Dialogs
	local asking, naming = ui.use_state(false), ui.use_state(false)
	local asked = ui.use_state({ title = "", why = "running" })
	-- (Asked one after the other. What to do on yes stays out of the state, which holds no functions.)
	local queue: { Ask } = {}
	local now: Ask? = nil
	local gone = false
	local function show()
		while now == nil and #queue > 0 do
			local next = table.remove(queue, 1) :: Ask
			if next.still == nil or next.still() then
				now = next
				asked:set({ title = next.title, why = next.why })
				asking:set(true)
			end
		end
	end
	ui.effect(function()
		if not asking:get() and now then
			-- (Answered or let go: the next, once this one has left.)
			ui.after(NEXT_MS, function()
				now = nil
				if not gone then
					show()
				end
			end)
		end
	end)
	ui.on_cleanup(function()
		gone = true
	end)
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
			if now and now.tab == ask.tab and asking:peek() then
				now = ask
				asked:set({ title = ask.title, why = ask.why })
				return
			end
			for i, other in queue do
				if other.tab == ask.tab then
					queue[i] = ask
					return
				end
			end
			table.insert(queue, ask)
			show()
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
						if now then
							now.yes()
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
