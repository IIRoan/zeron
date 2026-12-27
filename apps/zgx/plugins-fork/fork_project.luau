--!strict
-- Shared by project tools. Each plugin gets a private copy at bundle time.
local Project = {}

function Project.message(err: any): string
	return if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
end

-- Sandbox and VM live at the project root. Services follow the chat's
-- checkout, with a separate selection for the worktree settings page.
local function resolve(zeron: any, session: string?, project: string?): (any?, any?)
	local chat = if session then zeron.context_of("session", session) else nil
	project = (chat and chat.project) or project
	local p = if project then zeron.context_of("project", project) else nil
	if not p or not p.path or not p.device then
		return nil, nil
	end
	return {
		project = project,
		name = p.name or "Project",
		root = p.path,
		scope = { device = p.device, project = project, cwd = p.path },
		key = `{p.device}:{project}`,
	}, chat
end

-- One Sandbox or VM model per project, shared by its panel and settings.
function Project.environment(zeron: any)
	local models: { [string]: any } = {}
	local M: any = {}
	function M.context(session: string?, project: string?): any?
		local context = resolve(zeron, session, project)
		return context
	end
	function M.get(context: any): any
		if not models[context.key] then
			models[context.key] = M.create(context)
		end
		return models[context.key]
	end
	return M
end

-- Whether the person can see `box` now. A closed panel keeps its tab built
-- (hidden, with no size) and a hidden window keeps every tab, so a view's
-- timers ask this before they read the engine or start a process.
function Project.showing(zeron: any, box: any): boolean
	return zeron.window(true).shown and (box.width or 0) > 0 and (box.height or 0) > 0
end

-- What a model's error is to a notice (fork_notice). An action's (`title`)
-- can be dismissed; a failed read's (`unread`) goes once a read succeeds,
-- so it offers one now.
function Project.problem(m: any, title: string, unread: string): { any }
	local text = m.error:get()
	if text == "" then
		return {}
	elseif m.asked() then
		return { { title = title, body = text, dismiss = function() m.error:set("") end } }
	end
	return { { title = unread, body = text, action = Project.again(m) } }
end

function Project.again(m: any): any
	return { label = require("@ds/locale").t("common.try_again"), on_click = function()
		m.error:set("")
		m.refresh()
	end }
end

-- What a tab shows when its first read failed.
function Project.unread(m: any, icon: string, title: string): Node
	return require("@ds/empty_state") {
		icon = icon :: any, size = "sm", fill = true, title = title,
		body = function() return m.error:get() end,
		action = Project.again(m),
	}
end

-- A row picked from a list or a page's sections, as Zeron's settings draw
-- theirs. `row` is a ui.button's props.
function Project.choice(on: () -> boolean, row: any): Node
	row.role, row.w_full, row.items, row.justify = "tab", true, "center", "start"
	row.rounded = "$radius.md"
	row.selected = on
	row.bg = function() return if on() then "$zeron.selected.flat.bg" else "#00000000" end
	row.color = function() return if on() then "$text.primary" else "$text.secondary" end
	row.hover = { color = "$text.primary" }
	row.focus = { outline = "$zeron.focus.width", outline_color = "$zeron.focus.ring", outline_offset = -2 }
	return ui.button(row)
end

function Project.loading(text: string | () -> string): Node
	return ui.row {
		gap = "$space.2", items = "center",
		require("@ds/status").Spinner { size = 14 },
		ui.text { text, literal = true, grow = 1, min_w = 0, wrap = true, color = "$text.secondary", text_size = "$font.size.sm" },
	}
end

function Project.panel(Model: any, Pane: any, icon: string, empty: string?)
	local fm = require("./fork_motion")
	return ui.component(function(p: any): Node
		local context = ui.computed(function() return Model.context(p.session, p.project) end)
		return ui.presence(function()
			local c = context:get()
			return if c then c.key else ""
		end, function(key: string): Node
			local c = context:peek()
			if key == "" or not c then
				return require("@ds/empty_state") { icon = icon :: any, size = "sm", fill = true, title = "No project open", body = empty }
			end
			return Pane { context = c, panel = p.panel, service = p.service }
		end, fm.swap { w_full = true, h_full = true })
	end)
end

function Project.services(zeron: any, session: string?, project: string?, checkout: string?): any?
	local context, chat = resolve(zeron, session, project)
	if not context then return nil end
	context.session = session
	context.checkoutPath = checkout
	context.scope.cwd = (chat and chat.cwd) or context.root
	context.key = `{context.key}:{checkout or context.scope.cwd}:{session or "project"}`
	return context
end

-- Settings and the panel share one model. Keep timers owned by their
-- views, but issue only one read per interval across both of them.
function Project.reader(m: any, read: () -> any, blocked: (() -> boolean)?)
	local revision, loading = 0, false
	local last: number? = nil
	local poll_error: string? = nil

	-- Whether the error is an action's the person took, not a read's in the
	-- background (`m.quiet`: the last of those, until something is pressed).
	function m.asked(): boolean
		local text = m.error:get()
		return text ~= "" and text ~= m.quiet
	end

	function m.invalidate()
		revision += 1
		last = nil
	end

	-- A reply an action brought back with it: as good as a read just made.
	function m.accept(reply: any)
		m.reply:set(reply)
		last = os.time()
	end

	function m.refresh()
		if loading or (blocked and blocked()) then return end
		loading = true
		last = os.time()
		local started = revision
		local function current(): boolean
			loading = false
			if started == revision then return true end
			m.refresh()
			return false
		end
		read():after(function(reply: any)
			if not current() then return end
			if poll_error and m.error:peek() == poll_error then m.error:set("") end
			poll_error = nil
			m.reply:set(reply)
		end, function(err: any)
			if not current() then return end
			poll_error = Project.message(err)
			m.quiet = poll_error
			m.error:set(poll_error)
		end)
	end

	function m.poll()
		local interval = if m.building_now and m.building_now() then 1 else 5
		local now = os.time()
		if not last or now < last or now - last >= interval then m.refresh() end
	end
end

return Project
