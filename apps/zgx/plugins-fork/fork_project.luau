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

function Project.context(zeron: any, session: string?, project: string?): any?
	local context = resolve(zeron, session, project)
	return context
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

	function m.invalidate()
		revision += 1
		last = nil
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
