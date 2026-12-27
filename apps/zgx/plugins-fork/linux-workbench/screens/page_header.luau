-- The page's header, on the panel's header line: what the page is (a chat's
-- title, project, checkout, branch, agent and model; a new chat's target; a
-- plugin's page), each part a way to change it, and the page's menu.
local ds = require("@ds")
local MenuAt = require("@ds/menu_at")
local Mark = require("@ds/mark")
local control = require("@ds/control")
local Tooltip = require("@ds/tooltip")
local locale = require("@ds/locale")
local sessions = require("@account/sessions")
local store = require("@app/screens/chat/store")
local lanes = require("@app/screens/chat/lanes")
local chat_shared = require("@app/screens/chat/shared")
local boundary = require("@app/screens/shell/boundary")
local keys = require("@app/screens/shell/keys")
local look = require("@app/screens/shell/project_look")
local route = require("@app/screens/shell/route")
local fit = require("@app/screens/shell/fit")
local fork_layout = require("./fork_layout")
local rail = require("./rail")
local StatusGlyph = require("@ds/status_glyph")
local worktrees = require("@app/screens/worktrees/data")
local worktree_actions = require("@app/screens/worktrees/actions")
local checkouts = require("@app/screens/worktrees/pane")
local CheckoutCard = require("@app/screens/worktrees/card")

-- What gives way first as the page narrows: the checkout's name (the main
-- folder's says least), the model, then the agent's name.
local MAIN_FROM, CHECKOUT_FROM, MODEL_FROM, FULL_FROM = 860, 700, 600, 520
-- And of what is left, who is cut first when it doesn't fit, each to an
-- ellipsis: the device, the checkout, the branch, the project, and only then the title.
-- (Shares of the shortfall, far enough apart to read as an order.)
local CUT = { device = 1e6, checkout = 1e6, branch = 1e4, project = 1e2, title = 1 }
local GLYPH_ONLY = 28

-- A text that ends in an ellipsis, with 2 of air that go first: the sliver
-- that falls to it while another part is being cut costs it no letter.
-- With no room for a few letters none are drawn: its icon says it alone.
local FEW = 32
local function cut(text: { [any]: any }): Node
	local words, room = text[1], ui.use_state(FEW)
	text.literal, text.truncate, text.min_w = true, true, 0
	return ui.row {
		min_w = 0,
		on_resize = function(size: { w: number, h: number })
			room:set(size.w)
		end,
		opacity = function(): number
			return if room:get() < FEW and #words() > 4 then 0 else 1
		end,
		ui.text(text),
		ui.div { w = ui.raw(2, "air, not a gap"), shrink = 1e6 },
	}
end

type Head = {
	kind: "session" | "home" | "plugin",
	id: string?,
	title: string,
	project: string?,
	cwd: string?,
	branch: string?,
	agent: string?,
	harness: string?,
	model: string?,
	icon: string?,
	by: string?,
}

local open_chat = ui.computed(function(): sessions.Chat?
	local s = route.session:get()
	if not s then
		return nil
	end
	local now = sessions.now:get()
	for _, list in { now.chats, now.archived or {} } do
		for _, c in list do
			if c.id == s.id then
				return c
			end
		end
	end
	return nil
end)

local pages = ui.shared("plugins.pages", {} :: { any })
local plugins = ui.shared("plugins", { list = {} } :: any)
local pull_requests = ui.shared("plugin.github.github", {} :: { [string]: any })

-- A model as the picker names it: its own name, its agent's and its mark. (A
-- chat with none chosen runs on its agent's default.)
local function named(model: string?, harness: string?): (string?, string?, string?)
	local cat = store.catalog:get()
	local label: string? = nil
	for _, m in cat.models do
		if if model then m.value == model or m.value == `{harness or ""}/{model}` else harness ~= nil and m.harness == harness and m.default == true then
			label, harness = m.label, m.harness
			break
		end
	end
	for _, h in cat.harnesses do
		if h.id == harness then
			return label, h.label, h.mark
		end
	end
	return label, nil, nil
end

local head = ui.computed(function(): Head
	local c = route.chat:get()
	if c.name == "plugin" then
		local title, icon, by = locale.s("shell.page.plugin"), "widget", nil :: string?
		for _, p in pages:get() or {} do
			if p.plugin == c.plugin and p.id == c.page then
				title, icon = p.title, p.icon or icon
			end
		end
		for _, p in plugins:get().list or {} do
			if p.id == c.plugin then
				by = p.name
			end
		end
		return { kind = "plugin", title = title, icon = icon, by = by }
	end
	if c.name ~= "session" then
		local target = chat_shared.target:get()
		return { kind = "home", title = locale.s("ds.sidebar.new_chat"), project = target.project, branch = target.branch, model = target.model }
	end
	local chat = open_chat:get()
	if not chat then
		return { kind = "session", id = c.session, title = "" }
	end
	local s = store.session:get()
	local live = s ~= nil and s.id == chat.id
	return {
		kind = "session",
		id = chat.id,
		title = if chat.title ~= "" then chat.title else locale.s("shell.sidebar.session.new_session"),
		project = chat.project,
		cwd = chat.cwd,
		-- (Without a folder it is on no branch; the message box asks for one.)
		branch = if chat.unplaced == nil then chat.branch else nil,
		agent = chat.agent,
		harness = chat.harness,
		model = if live and (s :: any).model then (s :: any).model else chat.model,
	}
end)

local project = ui.computed(function(): sessions.Project?
	local id = head:get().project
	for _, p in sessions.projects:get() do
		if p.id == id then
			return p
		end
	end
	return nil
end)

local function sidebar(): any
	return boundary.load("@app/screens/shell/sidebar")
end

-- A menu under what was pressed, its right edges in line when asked.
local function drop(ref: any, entries: { any }?, right: boolean?)
	local el = ref:peek()
	if not el then
		return
	end
	local w = (ui.theme.get("zeron.menu.width") :: number?) or 232
	local x = if right then (el.x or 0) + (el.width or 0) - w else el.x or 0
	MenuAt.show({ x = x, y = (el.y or 0) + (el.height or 0) + 2 } :: any, entries)
end

local function chip(props: { [any]: any }): Node
	local own: { [any]: any } = {
		h = "$zeron.size.button_sm",
		shrink = 0,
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
		tooltip_placement = { side = "bottom", align = "center", offset = 6 },
	}
	for k, v in props do
		own[k] = v
	end
	own.tooltip = Tooltip.of(own.tooltip)
	return ui.button(own)
end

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
	local h = head:peek()
	local s = sidebar()
	if h.kind == "session" and h.id and s then
		return s.session_menu(h.id, switches())
	end
	return switches()
end

-- The title; double-clicked, its name to change in place.
local function title(): Node
	local editing = ui.use_state(nil :: string?)
	local draft = ui.use_state("")
	ui.effect(function()
		local id = head:get().id
		if editing:peek() ~= nil and editing:peek() ~= id then
			editing:set(nil)
		end
	end)
	local function done(keep: boolean)
		local id = editing:peek()
		if not id then
			return
		end
		editing:set(nil)
		local v = string.match(draft:peek(), "^%s*(.-)%s*$") or ""
		if keep and v ~= "" and v ~= head:peek().title then
			sessions.rename(id, string.sub(v, 1, 200))
		end
	end
	return ui.show(
		function(): boolean
			return editing:get() ~= nil
		end,
		function(): Node
			return ui.input {
				id = "page-title-input",
				value = draft,
				label = ui.t("shell.sidebar.session.name"),
				grow = 1,
				min_w = 0,
				h = 24,
				px = 0,
				border = 0,
				bg = "#00000000",
				focus = { border = 0, outline = 0 },
				text_size = "$font.size.lg",
				weight = "$font.weight.semibold",
				color = "$text.primary",
				select_on_focus = true,
				on_mount = function(el: any)
					if not el:focus() then
						ui.after(16, function()
							el:focus()
						end)
					end
				end,
				on_key = function(e: any): boolean
					if e.key == "Enter" or e.key == "Escape" then
						done(e.key == "Enter")
						return true
					end
					return false
				end,
				on_blur = function()
					done(true)
				end,
			}
		end,
		ui.div {
			id = "page-title",
			min_w = 0,
			shrink = CUT.title,
			role = "heading",
			on_press = function(e: any)
				local h = head:peek()
				if e.clicks == 2 and h.kind == "session" and h.id then
					draft:set(h.title)
					ui.after(0, function()
						editing:set(h.id)
					end)
				end
			end,
			cut {
				function(): string
					return head:get().title
				end,
				text_size = "$font.size.lg",
				line_height = 20,
				weight = "$font.weight.semibold",
				color = "$text.primary",
			},
		}
	)
end

local M = {}

-- The page's menu, for the title bar.
function M.More(): Node
	local box = ui.ref()
	return ds.IconButton {
		id = "page-more",
		ref = box,
		icon = "more-horizontal",
		tone = "bar",
		label = function(): string
			return locale.s(if head:get().kind == "session" then "shell.header.more" else "shell.header.page_more")
		end,
		tooltip = locale.s("shell.header.more"),
		tooltip_side = "bottom",
		on_click = function()
			drop(box, more(), true)
		end,
	}
end

function M.Header(props: { width: () -> number }): Node
	local function full(): boolean
		local w = props.width()
		return w <= 0 or w >= FULL_FROM
	end
	local project_box = ui.ref()
	local function shows(what: () -> boolean, node: () -> Node): Node
		return ui.show(what, node)
	end
	local project_chip = shows(function(): boolean
		return project:get() ~= nil
	end, function(): Node
		local function art(): any
			local p = project:get()
			return if p then look.of(p) else {}
		end
		return chip {
			id = "page-project",
			ref = project_box,
			shrink = CUT.project,
			min_w = GLYPH_ONLY,
			label = function(): string
				local p = project:get()
				return locale.s("shell.header.project", { name = if p then p.name else "" })
			end,
			on_click = function()
				local p, s = project:peek(), sidebar()
				if p and s then
					drop(project_box, s.project_menu(p.id))
				end
			end,
			ds.Tile {
				size = 16,
				label = function(): string?
					local p = project:get()
					return if p then p.name else nil
				end,
				hue = function(): string?
					return art().hue
				end,
				src = function(): string?
					return art().src
				end,
				emoji = function(): string?
					return art().emoji
				end,
				project = function(): string?
					local p = project:get()
					return if p then p.id else nil
				end,
			},
			ui.show(full, cut {
				function(): string
					local p = project:get()
					return if p then p.name else ""
				end,
				max_w = 160,
				text_size = "$font.size.sm",
			}),
		}
	end)
	-- The checkout, by its folder's name: the way to everything about it.
	local checkout_box = ui.ref()
	local checkout = ui.computed(function(): any
		return worktrees.checkout_of(open_chat:get())
	end)
	local listed = ui.computed(function(): string
		local at = checkout:get()
		return if at then at.project.id else ""
	end)
	ui.effect(function()
		local id = listed:get()
		if id ~= "" then
			ui.after(0, function()
				worktrees.refresh(id)
			end)
		end
	end)
	local function checkout_state(): string
		local at = checkout:get()
		local row = if at then worktrees.row(at.project.id, at.path) else nil
		return if row then checkouts.glyph(row) else "idle"
	end
	local function checkout_name(): string
		local at = checkout:get()
		return if not at then "" elseif at.main then ui.t("ds.where.main"):get() else at.name or ""
	end
	-- Where it runs, when that isn't this device.
	local device = ui.computed(function(): sessions.Device?
		local chat = open_chat:get()
		if head:get().kind ~= "session" or not chat then
			return nil
		end
		for _, d in sessions.devices:get() do
			if d.id == chat.device then
				return if d.here then nil else d
			end
		end
		-- (One no longer listed.)
		local here = sessions.here:get()
		return if chat.device and here and chat.device ~= here then { id = chat.device, name = locale.s("chat.where.project.elsewhere"), platform = "", here = false } else nil
	end)
	local function reached(): boolean
		local d = device:get()
		return d == nil or d.online ~= false
	end
	local function device_name(): string
		local d = device:get()
		return if not d then "" elseif reached() then d.name else `{d.name} · {locale.s("chat.where.device.offline")}`
	end
	local device_chip = shows(function(): boolean
		return device:get() ~= nil
	end, ui.row {
		id = "page-device",
		h = "$zeron.size.button_sm",
		shrink = CUT.device,
		min_w = GLYPH_ONLY,
		px = "$zeron.space.tight",
		gap = "$zeron.space.tight",
		items = "center",
		color = "$text.secondary",
		role = "img",
		label = device_name,
		tooltip = Tooltip { device_name },
		tooltip_placement = { side = "bottom", align = "center", offset = 6 },
		ui.presence(function(): string
			local d = device:get()
			return if not reached() then "wifi-off" elseif d and d.cloud then "cloud" else "remote-server"
		end, function(name: string): Node
			return ds.Icon { name = name :: any, size = 16 }
		end),
		ui.show(function(): boolean
			local w = props.width()
			return w <= 0 or w >= CHECKOUT_FROM
		end, cut { device_name, max_w = 160, text_size = "$font.size.sm" }),
	})
	local worktree_chip = shows(function(): boolean
		return head:get().kind == "session" and checkout:get() ~= nil
	end, function(): Node
		return chip {
			id = "page-worktree",
			ref = checkout_box,
			shrink = CUT.checkout,
			min_w = GLYPH_ONLY,
			label = function(): string
				return locale.s("shell.header.checkout", { name = checkout_name() })
			end,
			tooltip = CheckoutCard { chat = function(): any
				return open_chat:get()
			end },
			on_click = function()
				local at, chat = checkout:peek(), open_chat:peek()
				if at and chat then
					drop(checkout_box, worktree_actions.menu(at.project, at.path, chat.id))
				end
			end,
			ui.presence(function(): string
				local state = checkout_state()
				local at = checkout:get()
				return if state ~= "idle" then state elseif at and at.main then "folder" else "worktree"
			end, function(kind: string): Node
				return if kind == "folder" or kind == "worktree" then ds.Icon { name = kind :: any, size = 16 } else StatusGlyph { kind = kind :: any }
			end),
			ui.show(function(): boolean
				local w, at = props.width(), checkout:get()
				return w <= 0 or w >= (if at ~= nil and at.main then MAIN_FROM else CHECKOUT_FROM)
			end, cut { checkout_name, max_w = 160, text_size = "$font.size.sm" }),
			ui.show(function(): boolean
				local at = checkout:get()
				return props.width() >= MAIN_FROM and at ~= nil and not at.main and #worktrees.chats_in(at.project.device, at.path) > 1
			end, ui.text {
				function(): string
					local at = checkout:get()
					return if at then locale.s("worktrees.chats_here", { n = #worktrees.chats_in(at.project.device, at.path) }) else ""
				end,
				literal = true,
				shrink = 0,
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			}),
		}
	end)
	local branch_chip = shows(function(): boolean
		local h = head:get()
		return (h.branch or "") ~= "" and (h.kind == "session" or project:get() ~= nil)
	end, function(): Node
		local function name(): string
			return head:get().branch or ""
		end
		local function inside(): (Node, Node)
			return ds.Icon { name = "git-branch", size = 16 },
				cut {
					name,
					max_w = function(): number
						return if full() then 240 else 104
					end,
					text_size = "$font.size.sm",
					font = "$font.mono",
				}
		end
		-- (A new chat has no checkout yet: its branch is only said.)
		return ui.presence(function(): string
			return if head:get().kind == "session" and rail.enabled("zeron-git") then "opens" else "says"
		end, function(kind: string): Node
			if kind == "says" then
				return ui.row { id = "page-branch", min_w = 0, px = "$zeron.space.tight", gap = "$zeron.space.tight", items = "center", color = "$text.secondary", inside() }
			end
			return chip {
				id = "page-branch",
				label = name,
				shrink = 1,
				min_w = 0,
				tooltip = locale.s("shell.header.branch_tip"),
				on_click = function()
					rail.run("git")
				end,
				inside(),
			}
		end, { shrink = CUT.branch, min_w = GLYPH_ONLY })
	end)
	-- Its pull request, as the host's GitHub watch last heard it (what the chat
	-- list's tag reads): asked for nowhere here.
	local pull_request = ui.computed(function(): any
		local h = head:get()
		local pr = if h.id then pull_requests:get()[h.id] else nil
		return if type(pr) == "table" and pr.number and pr.url then pr else nil
	end)
	local pull_request_chip = ui.presence(function(): string?
		local pr = pull_request:get()
		return if pr then `{pr.number}:{pr.state}` else nil
	end, function(): Node
		local pr = pull_request:peek()
		return ui.button {
			id = "page-pull-request",
			h = "$zeron.size.button_sm",
			shrink = 0,
			px = 0,
			bg = "#00000000",
			border = 0,
			rounded = "$radius.sm",
			focus = control.ring,
			label = `#{pr.number} {pr.title or ""}`,
			on_click = function()
				ui.open_url(pr.url)
			end,
			ds.PullRequestBadge { state = pr.state or "open", number = pr.number, title = pr.title },
		}
	end, { shrink = 0 })
	local agent_chip = shows(function(): boolean
		local h = head:get()
		return h.kind ~= "plugin" and (h.model ~= nil or h.harness ~= nil)
	end, function(): Node
		local function said(): (string, string)
			local h = head:get()
			local model, agent = named(h.model, h.harness)
			-- (Until the catalog says their names, the mark alone.)
			return agent or "", model or ""
		end
		return chip {
			id = "page-model",
			label = function(): string
				local agent, model = said()
				return if model ~= "" then `{agent} · {model}` else agent
			end,
			tooltip = function(): string
				local agent, model = said()
				return `{agent} · {model}  {ui.shortcut_text(keys.combo("shell.model_picker"))}`
			end,
			on_click = function()
				local chat: any = boundary.load("@app/screens/chat")
				if chat then
					chat.open_model_picker()
				end
			end,
			ui.presence(function(): string
				local h = head:get()
				local _, _, mark = named(h.model, h.harness)
				return h.agent or mark or h.harness or ""
			end, function(name: string): Node
				return Mark { name = name, size = 16, bare = true }
			end),
			ui.show(full, ui.text {
				function(): string
					return (said())
				end,
				literal = true,
				shrink = 0,
				text_size = "$font.size.sm",
			}),
			ui.show(function(): boolean
				local w = props.width()
				return w <= 0 or w >= MODEL_FROM
			end, ui.text {
				function(): string
					local _, model = said()
					return if model ~= "" then `· {model}` else ""
				end,
				literal = true,
				truncate = true,
				shrink = 0,
				max_w = 200,
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			}),
		}
	end)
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
		-- (What another plugin adds to a chat's header reads which chat.)
		provide = {
			session = ui.computed(function(): string?
				local s = route.session:get()
				return if s then s.id else nil
			end),
		},
		ui.show(function(): boolean
			return head:get().kind == "plugin"
		end, ui.presence(function(): string
			return head:get().icon or "widget"
		end, function(name: string): Node
			return ui.div { shrink = 0, mr = "$space.1", color = "$text.secondary", ds.Icon { name = name, size = 16 } }
		end)),
		title(),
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
		ui.div { w = "$space.1", shrink = 0 },
		device_chip,
		project_chip,
		worktree_chip,
		branch_chip,
		pull_request_chip,
		ui.div { grow = 1, min_w = 0 },
		ui.slot("linux-workbench.page-header", { direction = "row", items = "center", gap = "$space.1", shrink = 0 }),
		agent_chip,
	}
end

return M
