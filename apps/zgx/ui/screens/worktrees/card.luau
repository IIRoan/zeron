-- What a checkout's name stands for, under the pointer: its folder, branch,
-- changes, the chats in it, its services and when it was last used. It says
-- what the last read found; opening it costs the engine nothing but services.

local HoverCard = require("@ds/hover_card")
local StatusGlyph = require("@ds/status_glyph")
local data = require("@app/screens/worktrees/data")
local pane = require("@app/screens/worktrees/pane")

local function s(key: string, args: { [string]: any }?): string
	return ui.t(`worktrees.{key}`, args):get()
end

local function line(key: string, text: () -> string, mono: boolean?, lead: Node?): Node
	return ui.show(function(): boolean
		return text() ~= ""
	end, ui.row {
		w_full = true,
		gap = "$space.2",
		items = "start",
		ui.text { ui.t(`worktrees.{key}`), w = 72, shrink = 0, text_size = "$font.size.sm", line_height = "$font.line.sm", color = "$text.tertiary" },
		lead,
		ui.text {
			text,
			literal = true,
			grow = 1,
			min_w = 0,
			wrap = true,
			lines = 3,
			font = if mono then "$font.mono" else nil,
			text_size = "$font.size.sm",
			line_height = "$font.line.sm",
			color = "$text.secondary",
		},
	})
end

return ui.component(function(props: { chat: () -> any }): Node
	local at = ui.computed(function(): data.Checkout?
		return data.checkout_of(props.chat())
	end)
	local function row(): data.Row?
		local now = at:get()
		return if now then data.row(now.project.id, now.path) else nil
	end
	ui.effect(function()
		local now = at:get()
		local list = if now then data.list(now.project.id) else nil
		if now and list and list.at > 0 then
			ui.after(0, function()
				data.read_services(now.project, now.path)
			end)
		end
	end)
	local function services(): string?
		local now = at:get()
		return if now then data.services(now.path) else nil
	end
	return HoverCard.Card {
		class = "checkout-card",
		w = 360,
		p = "$space.3",
		gap = "$space.1",
		ui.text {
			function(): string
				return data.checkout_name(props.chat()) or ""
			end,
			literal = true,
			w_full = true,
			truncate = true,
			pb = "$space.1",
			text_size = "$font.size.md",
			weight = "$font.weight.medium",
			color = "$text.primary",
		},
		line("folder", function(): string
			local now = at:get()
			return if now then now.path else ""
		end, true),
		line("branch", function(): string
			local now = row()
			if not now then
				local c = props.chat()
				return if c then c.branch or "" else ""
			end
			return pane.branch_line(now)
		end),
		line("changes", function(): string
			local now = row()
			return if not now or now.missing or now.error then "" elseif now.changes == 0 then s("no_changes") else s("some_changes", { n = now.changes })
		end),
		line("chats", function(): string
			local now = at:get()
			local titles = {}
			for _, c in if now then data.chats_in(now.project.device, now.path) else {} do
				table.insert(titles, if c.title ~= "" then c.title else s("untitled"))
			end
			return table.concat(titles, "\n")
		end),
		line(
			"services",
			function(): string
				local kind = services()
				return if kind then s(`services_{kind}`) else ""
			end,
			nil,
			ui.div { shrink = 0, StatusGlyph { kind = function(): any
				return services() or "idle"
			end } }
		),
		line("last_used", function(): string
			local now, known = at:get(), row()
			local used = if now and known then data.used(now.project.device, known) else nil
			return if used then pane.ago(used, os.time()) else ""
		end),
	}
end)
