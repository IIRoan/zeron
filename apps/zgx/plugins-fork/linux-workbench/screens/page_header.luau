-- The page's menu, for the title bar, and the header of a plugin's page. (A
-- chat has none: its row in the list says its title, the line under its
-- message box where it works and with what.)
local ds = require("@ds")
local MenuAt = require("@ds/menu_at")
local locale = require("@ds/locale")
local lanes = require("@app/screens/chat/lanes")
local boundary = require("@app/screens/shell/boundary")
local keys = require("@app/screens/shell/keys")
local route = require("@app/screens/shell/route")
local fit = require("@app/screens/shell/fit")
local fork_layout = require("./fork_layout")
local rail = require("./rail")

local pages = ui.shared("plugins.pages", {} :: { any })
local plugins = ui.shared("plugins", { list = {} } :: any)

type Head = { title: string, icon: string, by: string? }

-- The plugin's page in view.
local head = ui.computed(function(): Head
	local c = route.chat:get() :: any
	local out: Head = { title = locale.s("shell.page.plugin"), icon = "widget", by = nil }
	for _, p in pages:get() or {} do
		if p.plugin == c.plugin and p.id == c.page then
			out.title, out.icon = p.title, p.icon or out.icon
		end
	end
	for _, p in plugins:get().list or {} do
		if p.id == c.plugin then
			out.by = p.name
		end
	end
	return out
end)

-- What the page adds to its menu: a chat beside this one, the panel, the dock.
local function switches(): { any }
	local out: { any } = {}
	local chat = route.session:peek()
	if chat then
		table.insert(out, {
			label = locale.s("chat.turn.new_side_chat"),
			icon = "side-chat",
			on_select = function()
				lanes.new_side_chat(chat.id)
			end,
		})
		table.insert(out, {
			label = locale.s("shell.header.fork"),
			icon = "git-branch",
			on_select = function()
				lanes.fork(chat.id)
			end,
		})
		table.insert(out, { separator = true })
	end
	if chat and rail.details.any() then
		table.insert(out, {
			label = locale.s(if rail.details.shown:peek() then "shell.title_bar.hide_details" else "shell.title_bar.show_details"),
			icon = "side-chat",
			on_select = rail.details.toggle,
		})
	end
	table.insert(out, { label = keys.title(keys.get("shell.toggle_files") :: any), icon = "split-columns", shortcut = keys.combo("shell.toggle_files"), on_select = fit.toggle_panel })
	if chat then
		table.insert(out, { label = keys.title(keys.get("shell.toggle_terminal") :: any), icon = "terminal", shortcut = keys.combo("shell.toggle_terminal"), on_select = fork_layout.toggle_terminal })
	end
	return out
end

local function more(): { any }?
	local chat = route.session:peek()
	local s = boundary.load("@app/screens/shell/sidebar") :: any
	return if chat and s then s.session_menu(chat.id, switches()) else switches()
end

local M = {}

-- The page's menu, under its button, their right edges in line.
function M.More(): Node
	local box = ui.ref()
	return ds.IconButton {
		id = "page-more",
		ref = box,
		icon = "more-horizontal",
		tone = "bar",
		label = function(): string
			return locale.s(if route.session:get() then "shell.header.more" else "shell.header.page_more")
		end,
		tooltip = locale.s("shell.header.more"),
		tooltip_side = "bottom",
		on_click = function()
			local el = box:peek()
			if not el then
				return
			end
			local w = (ui.theme.get("zeron.menu.width") :: number?) or 232
			MenuAt.show({ x = (el.x or 0) + (el.width or 0) - w, y = (el.y or 0) + (el.height or 0) + 2 } :: any, more())
		end,
	}
end

function M.Header(): Node
	return ui.row {
		id = "session-header",
		w_full = true,
		h = "$zeron.size.bar",
		shrink = 0,
		pl = "$space.4",
		pr = "$space.1",
		gap = "$space.1",
		items = "center",
		border_sides = { 0, 0, 1, 0 },
		border_color = "$border",
		ui.presence(function(): string
			return head:get().icon
		end, function(name: string): Node
			return ui.div { shrink = 0, mr = "$space.1", color = "$text.secondary", ds.Icon { name = name, size = 16 } }
		end),
		ui.text {
			function(): string
				return head:get().title
			end,
			id = "page-title",
			role = "heading",
			literal = true,
			truncate = true,
			min_w = 0,
			text_size = "$font.size.lg",
			line_height = 20,
			weight = "$font.weight.semibold",
			color = "$text.primary",
		},
		ui.show(function(): boolean
			return head:get().by ~= nil
		end, ui.text {
			function(): string
				return head:get().by or ""
			end,
			literal = true,
			shrink = 0,
			ml = "$space.1",
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		}),
		ui.div { grow = 1, min_w = 0 },
		ui.slot("linux-workbench.page-header", { direction = "row", items = "center", gap = "$space.1", shrink = 0 }),
	}
end

return M
