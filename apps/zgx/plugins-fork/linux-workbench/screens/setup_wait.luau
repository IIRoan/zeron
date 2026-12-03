-- Checkout- and turn-scoped setup progress, shared by the chat view and its regression fixture.
return function(call: any, projects: () -> any)
-- A turn can only report setup for its own checkout. A different worktree
-- preparing in the same project does not delay this chat.
local waiting = ui.state("linux_workbench_checkout_wait", {} :: { [string]: any })
local watches: { [string]: any } = {}
local POLL_MS = 1500

local function join(names: { string }): string
	if #names <= 1 then
		return names[1] or ""
	end
	return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end

-- The setup's step in words, for a snapshot of the project's worktrees.
local function words(snapshot: any, checkout: string): string
	local now: any = nil
	for _, w in snapshot.worktrees or {} do
		if w.path == checkout and w.state and w.state.phase == "preparing" then
			now = w
			break
		end
	end
	if not now then
		return ""
	end
	local step = tostring(now.state.step or "")
	local doing: string
	if step == "Waiting for project services" then
		local names = {}
		for _, d in snapshot.databases or {} do
			table.insert(names, tostring(d.name))
		end
		return if #names > 0 then `Waiting for {join(names)} to be ready…` else "Waiting for the project's services…"
	elseif step == "Installing dependencies" then
		local settings = snapshot.settings or {}
		local command = if type(settings.installCommand) == "string" and settings.installCommand ~= ""
			then settings.installCommand
			else snapshot.detectedInstallCommand
		doing = if type(command) == "string" and command ~= "" then `installing dependencies ({command})` else "installing dependencies"
	elseif step ~= "" then
		doing = string.lower(string.sub(step, 1, 1)) .. string.sub(step, 2)
	else
		doing = "setting it up"
	end
	local name = string.match(tostring(now.path or ""), "([^/]+)$") or "a worktree"
	return `Preparing worktree {name}: {doing}…`
end

local function poll(key: string, watch: any)
	local function current(): boolean
		return watches[key] == watch
	end
	local function later(delay: number)
		if not current() then return end
		if watch.asked < os.time() - 5 then
			watches[key] = nil
			local next = table.clone(waiting:peek()); next[key] = nil; waiting:set(next)
			return
		end
		ui.after(delay, function() if current() then poll(key, watch) end end)
	end
	call({ method = "GetWorktreeSettings", params = { spaceId = watch.project, cwd = watch.root, checkoutPath = watch.checkout } }):after(function(snapshot: any)
		if not current() then return end
		local said = if type(snapshot) == "table" then words(snapshot, watch.checkout) else ""
		local previous = waiting:peek()[key]
		if type(previous) ~= "table" or previous.turn ~= watch.turn or previous.text ~= said then
			local next = table.clone(waiting:peek())
			next[key] = {turn = watch.turn, text = said}
			waiting:set(next)
		end
		later(POLL_MS)
	end, function()
		if not current() then return end
		local next = table.clone(waiting:peek()); next[key] = nil; waiting:set(next)
		later(POLL_MS * 2)
	end)
end

-- What a local project's setup is doing (nil: nothing to say), polled
-- from now on while it's asked.
local function setup_of(session: any, turn: any): string?
	if type(session.cwd) ~= "string" or session.cwd == "" then return nil end
	local key = `{session.device}:{session.project}:{session.cwd}:{session.id}`
	local watch = watches[key]
	if not watch or watch.turn ~= turn then
		local root: string? = nil
		for _, p in projects() do if p.id == session.project then root = p.path end end
		if not root then return nil end
		watch = {project = session.project, root = root, checkout = session.cwd, turn = turn, polling = false}
		watches[key] = watch
	end
	watch.asked = os.time()
	if not watch.polling then
		-- (Asked from the transcript's turn state, a computed: a timer
		-- started here lasts only until its next run, which a new chat's
		-- first send brings at once. So a poll counts as started when it
		-- starts, and until then each run arms one again.)
		ui.after(0, function()
			if watches[key] == watch and not watch.polling then
				watch.polling = true
				poll(key, watch)
			end
		end)
	end
	local said = waiting:get()[key]
	return if type(said) == "table" and said.turn == turn and said.text ~= "" then said.text else nil
end

return setup_of
end
