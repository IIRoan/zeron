-- Where a new chat works, as the shipping app's new-chat location picker has it (crates/ui pickers.rs, composer.rs; crates/proto view.rs `checkout_plan`): the dev

local sessions = require("@account/sessions")
local cloud = require("@account/cloud")
local route = require("@app/screens/shell/route")
local cloud_projects = require("@app/screens/shell/cloud_projects")
local store = require("@app/screens/chat/store")
local Worktrees = require("@app/screens/worktrees/data")

local M = {}

M.NO_PROJECT = "none"
M.CLOUD = "cloud"
local ONLINE_WINDOW = 70

M.remembered = ui.persist("chat_where", {
	device = nil :: string?,
	projects = {} :: { [string]: string },
})

export type Choices = {
	device: State<string?>,
	project: State<string?>,
	checkout: State<string?>,
	branch: State<string?>,
	existing: State<string?>?,
	active: () -> boolean,
	slot: string?,
	remember: boolean?,
	-- A chat that is there already: only its checkout is still to choose.
	stays: (() -> boolean)?,
	-- Its folder, when that is gone: another one is picked on purpose, never
	-- by just sending.
	gone: (() -> { id: string, name: string, branch: string? }?)?,
}

export type Plan = {
	project: string?,
	device: string?,
	branch: string?,
	cwd: string?,
	worktree: boolean,
	name: string?,
	own_branch: string?,
	cloud: boolean?,
}

local function ago(seconds: number): string
	local s = math.max(0, math.floor(seconds))
	local function near(unit: number): number
		return math.max(1, math.floor(s / unit + 0.5))
	end
	if s < 60 then
		return ui.t("chat.where.ago.just_now"):get()
	elseif s < 3570 then
		return ui.t("chat.where.ago.minutes", { n = near(60) }):get()
	elseif s < 84600 then
		return ui.t("chat.where.ago.hours", { n = near(3600) }):get()
	end
	return ui.t("chat.where.ago.days", { n = near(86400) }):get()
end

type Refs = { key: string, state: "idle" | "loading" | "ready" | "error" | "away", list: { store.Ref } }

function M.bind(c: Choices)
	local clock = ui.state("chat_where_clock", ui.now() / 1000)
	ui.effect(function()
		if not c.active() then
			return
		end
		clock:set(ui.now() / 1000)
		ui.every(15000, function()
			clock:set(ui.now() / 1000)
		end)
	end)
	local function online(d: sessions.Device): boolean
		if d.here then
			return true
		end
		if d.seen then
			return clock:get() - d.seen <= ONLINE_WINDOW
		end
		return d.online == true
	end

	local function computers(): { sessions.Device }
		return sessions.computers(sessions.devices:get())
	end
	local function device_row(id: string?): sessions.Device?
		for _, d in computers() do
			if d.id == id then
				return d
			end
		end
		return nil
	end
	local function project_row(id: string?): sessions.Project?
		if id == nil or id == M.NO_PROJECT then
			return nil
		end
		for _, p in sessions.projects:get() do
			if p.id == id then
				return p
			end
		end
		return nil
	end
	local function lives_on_cloud(p: sessions.Project?): boolean
		return p ~= nil and string.sub(p.device, 1, 6) == "cloud-"
	end
	local function cloud_repo(p: sessions.Project?): cloud.Repo?
		if not p then
			return nil
		end
		local found = cloud.reaches(p.github)
		if not found and lives_on_cloud(p) and p.github and cloud.on() then
			return { name = p.github :: string, private = false, pushed = 0 }
		end
		return found
	end
	local function on_cloud(): boolean
		return c.device:get() == M.CLOUD
	end
	local function on_device(device: string?): { sessions.Project }
		local out = {}
		for _, p in sessions.projects:get() do
			if if device == M.CLOUD then cloud_repo(p) ~= nil else p.device == device then
				table.insert(out, p)
			end
		end
		return out
	end
	local function cloud_offered(): boolean
		if not cloud.on() then
			return false
		end
		return #on_device(M.CLOUD) > 0
	end

	local devices = ui.computed(function(): { any }
		local out = {}
		for _, d in computers() do
			local up = online(d)
			table.insert(out, {
				value = d.id,
				label = d.name,
				you = d.here or nil,
				offline = not up or nil,
				disabled = not up or nil,
				description = if up
					then nil
					elseif d.seen then ui.t("chat.where.device.offline_seen", { ago = ago(clock:get() - d.seen) }):get()
					else ui.t("chat.where.device.offline"):get(),
			})
		end
		if cloud_offered() then
			table.insert(out, { value = M.CLOUD, label = "Cloud", cloud = true })
		end
		return out
	end)

	local projects = ui.computed(function(): { any }
		local out = {}
		local chosen = c.project:get()
		local list = on_device(c.device:get())
		local copies: { [string]: { sessions.Project } } = {}
		if c.device:get() == M.CLOUD then
			for _, p in list do
				if lives_on_cloud(p) then
					local key = cloud_projects.key(p)
					copies[key] = copies[key] or {}
					table.insert(copies[key], p)
				end
			end
		end
		local listed: { [string]: boolean } = {}
		for _, p in list do
			local key = if lives_on_cloud(p) then cloud_projects.key(p) else nil
			local group = if key then copies[key] else nil
			if group then
				if listed[key :: string] then
					continue
				end
				listed[key :: string] = true
				local lead = cloud_projects.lead(group)
				local value = lead.id
				for _, q in group do
					if q.id == chosen then
						value = q.id
					end
				end
				local l = route.look(lead.id) or { hue = route.hue(lead.id) }
				table.insert(out, { value = value, label = lead.name, hue = l.hue, src = l.src, emoji = l.emoji, project = lead.id, plain = not lead.git or nil })
				continue
			end
			local l = route.look(p.id) or { hue = route.hue(p.id) }
			table.insert(out, { value = p.id, label = p.name, hue = l.hue, src = l.src, emoji = l.emoji, project = p.id, plain = not p.git or nil })
		end
		if chosen and chosen ~= M.NO_PROJECT then
			local found = false
			for _, p in out do
				if p.value == chosen then
					found = true
				end
			end
			if not found then
				local p = project_row(chosen)
				table.insert(out, {
					value = chosen,
					label = if p then p.name else ui.t("chat.where.project.missing"):get(),
					warn = true,
					disabled = true,
					description = if p then ui.t("chat.where.project.elsewhere"):get() else ui.t("chat.where.project.gone"):get(),
				})
			end
		end
		return out
	end)

	ui.effect(function()
		if not c.active() then
			return
		end
		local p = project_row(c.project:get())
		if lives_on_cloud(p) then
			if cloud_repo(p) and c.device:peek() ~= M.CLOUD then
				c.device:set(M.CLOUD)
			end
			return
		end
		if c.device:peek() == M.CLOUD and cloud_repo(p) then
			return
		end
		if p and p.device ~= c.device:peek() and device_row(p.device) then
			c.device:set(p.device)
		end
	end)
	ui.effect(function()
		if not c.active() or not on_cloud() or cloud.now:get().phase ~= "ready" then
			return
		end
		if not cloud_offered() then
			local p = project_row(c.project:peek())
			c.device:set(if p and device_row(p.device) then p.device else sessions.now:peek().here)
		end
	end)
	ui.effect(function()
		if not c.active() then
			return
		end
		local d = c.device:get()
		if d and (device_row(d) or d == M.CLOUD) then
			return
		end
		local last = M.remembered:peek().device
		local pick = if last and device_row(last) then last else sessions.here:get()
		if pick and pick ~= d then
			c.device:set(pick)
		end
	end)
	local device_was: string? = c.device:peek()
	ui.effect(function()
		local d = c.device:get()
		if not c.active() or d == device_was then
			device_was = d
			return
		end
		-- (Before the projects are in, none is "not there": the one chosen
		-- last time stays until they are.)
		if #sessions.projects:get() == 0 then
			return
		end
		device_was = d
		local chosen = c.project:peek()
		local here = on_device(d)
		local function there(id: string?): boolean
			if id == M.NO_PROJECT then
				return d ~= M.CLOUD
			end
			for _, p in here do
				if p.id == id then
					return true
				end
			end
			return false
		end
		if chosen ~= nil and there(chosen) then
			return
		end
		local last = if d then M.remembered:peek().projects[d] else nil
		local pick = if last and there(last) then last elseif here[1] then here[1].id else M.NO_PROJECT
		c.project:set(pick)
	end)
	ui.effect(function()
		local d = c.device:get()
		if not c.active() or c.project:get() ~= nil or not d or sessions.state:get() ~= "ready" then
			return
		end
		local here = on_device(d)
		local last = M.remembered:peek().projects[d]
		local pick = M.NO_PROJECT
		if last == M.NO_PROJECT then
			pick = last
		elseif last then
			for _, p in here do
				if p.id == last then
					pick = last
				end
			end
		end
		if pick == M.NO_PROJECT and last ~= M.NO_PROJECT and here[1] then
			pick = here[1].id
		end
		c.project:set(pick)
	end)
	ui.effect(function()
		if not c.active() or c.remember == false then
			return
		end
		local d, p = c.device:get(), c.project:get()
		if not d or sessions.state:get() ~= "ready" then
			return
		end
		local r = M.remembered:peek()
		if d == M.CLOUD then
			if p and p ~= M.NO_PROJECT and project_row(p) and r.projects[M.CLOUD] ~= p then
				local next = table.clone(r.projects)
				next[M.CLOUD] = p
				M.remembered:set { device = r.device, projects = next }
			end
			return
		end
		if not device_row(d) then
			return
		end
		local projects = r.projects
		local keep_project = p ~= nil and (p == M.NO_PROJECT or project_row(p) ~= nil)
		if r.device == d and (not keep_project or projects[d] == p) then
			return
		end
		local next = table.clone(projects)
		if keep_project then
			next[d] = p :: string
		end
		M.remembered:set { device = d, projects = next }
	end)

	local refs = ui.state(if c.slot then `chat_where_refs.{c.slot}` else "chat_where_refs", { key = "", state = "idle", list = {} } :: Refs)
	local project_was: string? = c.project:peek()
	local asked: string? = nil
	local reread = ui.state(`chat_where_reread.{c.slot or "main"}`, 0)
	local read_at = -1
	ui.effect(function()
		local id = c.project:get()
		if not c.active() then
			return
		end
		local due = reread:get() ~= read_at
		read_at = reread:peek()
		if id ~= project_was then
			local moved = project_was ~= nil
			project_was = id
			if moved and c.branch:peek() ~= nil then
				c.branch:set(nil)
			end
		end
		local p = project_row(id)
		local repo = if on_cloud() then cloud_repo(p) else nil
		if p and repo then
			local key = `cloud|{repo.name}`
			local was = refs:peek()
			if was.key == key and not due and (was.state == "ready" or was.state == "error" or (was.state == "loading" and asked == key)) then
				return
			end
			asked = key
			refs:set { key = key, state = if was.key == key and was.state == "ready" then "ready" else "loading", list = if was.key == key then was.list else {} }
			cloud.branches(repo.name, repo.branch):after(function(list: any)
				if refs:peek().key == key then
					refs:set { key = key, state = "ready", list = list or {} }
				end
			end, function()
				if refs:peek().key == key then
					refs:set { key = key, state = "error", list = {} }
				end
			end)
			return
		end
		if not p or not p.git then
			if refs:peek().key ~= "" then
				refs:set { key = "", state = "idle", list = {} }
			end
			return
		end
		local d = device_row(p.device)
		local key = `{p.id}|{p.device}|{p.path}`
		if d and not online(d) then
			if refs:peek().key ~= key or refs:peek().state ~= "away" then
				refs:set { key = key, state = "away", list = {} }
			end
			return
		end
		local was = refs:peek()
		if was.key == key and not due and (was.state == "ready" or was.state == "error" or (was.state == "loading" and asked == key)) then
			return
		end
		asked = key
		-- (What was read stays to choose from while it is read again.)
		refs:set { key = key, state = if was.key == key and was.state == "ready" then "ready" else "loading", list = if was.key == key then was.list else {} }
		local here = sessions.now:peek().here
		local ok, answer = pcall(store.refs, p.path, if p.device ~= here then p.device else nil)
		if not ok or answer == nil then
			refs:set { key = key, state = "error", list = {} }
			return
		end
		answer:after(function(list: any)
			if refs:peek().key == key then
				refs:set { key = key, state = "ready", list = list or {} }
			end
		end, function()
			if refs:peek().key == key then
				refs:set { key = key, state = "error", list = {} }
			end
		end)
	end)
	local guessed: string? = nil
	local proposal = ui.state(`chat_where_proposal.{c.slot or "main"}`, nil :: { project: string, name: string, prefix: string, folder: string, base: string }?)
	ui.effect(function()
		local r = refs:get()
		if not c.active() or r.state ~= "ready" or #r.list == 0 then
			return
		end
		local chosen = c.branch:get()
		if chosen and string.sub(chosen, 1, 5) == "chat:" then
			return -- (On its way to being that chat's branch.)
		end
		-- The branch finished work goes into, once the engine has said which;
		-- the one the project's folder is on until then.
		local now = proposal:get()
		local base = if now and now.project == c.project:peek() and not on_cloud() then now.base else nil
		if chosen ~= nil and (chosen ~= guessed or base == nil or chosen == base) then
			for _, ref in r.list do
				if ref.name == chosen then
					return
				end
			end
		end
		local pick = r.list[1]
		for _, ref in r.list do
			if ref.current then
				pick = ref
			end
		end
		for _, ref in r.list do
			if ref.name == base then
				pick = ref
			end
		end
		guessed = pick.name
		c.branch:set(pick.name)
	end)

	local branches = ui.computed(function(): { any }
		local out = {}
		local seen: { [string]: boolean } = {}
		for _, ref in refs:get().list do
			if type(ref) == "table" and ref.name ~= nil and not seen[ref.name] then
				seen[ref.name] = true
				table.insert(out, {
					value = ref.name,
					label = ref.name,
					icon = "git-branch",
					tag = if ref.current
						then ui.t(if on_cloud() then "chat.where.branch.default" else "chat.where.branch.current"):get()
						elseif ref.worktree then ui.t("chat.where.branch.worktree"):get()
						else nil,
				})
			end
		end
		return out
	end)
	-- Another chat's worktree to begin from: its branch, by the chat's title.
	local FROM_CHAT = "chat:"
	local bases = ui.computed(function(): { any }
		local out = table.clone(branches:get())
		local p = project_row(c.project:get())
		if not p or on_cloud() then
			return out
		end
		local known: { [string]: boolean } = {}
		for _, ref in refs:get().list do
			known[ref.name] = true
		end
		for _, chat in sessions.now:get().chats do
			local at = if chat.project == p.id then Worktrees.checkout_of(chat) else nil
			if at and not at.main and chat.branch and known[chat.branch] then
				table.insert(out, { value = FROM_CHAT .. chat.id, label = chat.title, icon = "chat-round-line", tag = at.name })
			end
		end
		return out
	end)
	ui.effect(function()
		local value = c.branch:get()
		if value and string.sub(value, 1, #FROM_CHAT) == FROM_CHAT then
			local chat = Worktrees.chat(string.sub(value, #FROM_CHAT + 1))
			c.branch:set(if chat then chat.branch else nil)
		end
	end)
	local function branches_empty(query: string): any
		local r = refs:peek()
		if query ~= "" then
			return { title = ui.t("chat.where.branches_empty.no_matches"), hint = ui.t("chat.where.branches_empty.no_matches_hint", { query = query }) }
		elseif r.state == "loading" then
			return { title = ui.t("chat.where.branches_empty.loading") }
		elseif r.state == "away" then
			return { title = ui.t("chat.where.branches_empty.offline"), hint = ui.t("chat.where.branches_empty.offline_hint") }
		elseif r.state == "error" then
			if on_cloud() then
				return { title = ui.t("chat.where.branches_empty.error"), hint = ui.t("chat.where.branches_empty.error_cloud_hint") }
			end
			return { title = ui.t("chat.where.branches_empty.error"), hint = ui.t("chat.where.branches_empty.error_hint") }
		end
		return { title = ui.t("chat.where.branches_empty.none"), hint = ui.t("chat.where.branches_empty.none_hint") }
	end

	-- The checkouts the project has already, and what a new one would be.
	local slot = c.slot or "main"
	local existing = c.existing or ui.state(`chat_where_existing.{slot}`, nil :: string?)
	local wanted = ui.state(`chat_where_name.{slot}`, "")
	local name_error = ui.state(`chat_where_name_error.{slot}`, false)
	local own_branch = ui.state(`chat_where_own_branch.{slot}`, "")
	-- What is wrong with the branch typed, as the engine last said.
	local branch_problem = ui.state(`chat_where_branch_problem.{slot}`, nil :: { branch: string, kind: string, checkout: string? }?)

	local function here(): sessions.Project?
		local p = project_row(c.project:get())
		return if p and p.git and not on_cloud() then p else nil
	end
	local function main_ref(): store.Ref?
		for _, ref in refs:get().list do
			if ref.current then
				return ref
			end
		end
		return nil
	end
	local worktrees = ui.computed(function(): { any }
		local out = {}
		local p = here()
		if p then
			for _, ref in refs:get().list do
				if ref.worktree and ref.worktree ~= p.path and not ref.current then
					local chats = #Worktrees.chats_in(p.device, ref.worktree)
					table.insert(out, {
						value = ref.worktree,
						label = Worktrees.folder(ref.worktree),
						hint = ref.name,
						icon = "worktree",
						tag = if chats > 0 then ui.t("chat.where.checkout.chats", { n = chats }):get() else nil,
					})
				end
			end
		end
		return out
	end)
	-- Joining a worktree is its own choice now. It used to be made by picking
	-- a branch that was checked out in one, and is still saved that way.
	ui.effect(function()
		local r, p = refs:get(), here()
		if not c.active() or r.state ~= "ready" or not p then
			return
		end
		local kind = c.checkout:get()
		if kind == "local" and existing:peek() == nil then
			for _, ref in r.list do
				if ref.name == c.branch:peek() and ref.worktree and ref.worktree ~= p.path and not ref.current then
					existing:set(ref.worktree)
					c.checkout:set("existing")
					return
				end
			end
		elseif kind == "existing" then
			for _, item in worktrees:get() do
				if item.value == existing:get() then
					return
				end
			end
			c.checkout:set("worktree")
		end
	end)

	local function propose(asked: string?)
		local p = here()
		if not p then
			return
		end
		Worktrees.ask(p, "propose", { name = asked }, function(made: any)
			if type(made) ~= "table" or c.project:peek() ~= p.id then
				return
			end
			if asked and asked ~= wanted:peek() then
				return
			end
			local at = table.clone(made)
			at.project = p.id
			if asked then
				name_error:set(made.taken == true)
				at.name = asked
				at.folder = string.gsub(made.folder, "[^/\\]+$", (string.gsub(asked, "%%", "%%%%")))
			else
				name_error:set(false)
			end
			proposal:set(at)
			if not asked then
				wanted:set(made.name)
			end
		end)
	end
	-- A name to show as soon as a new worktree is what sending would make.
	ui.effect(function()
		local p = here()
		if not c.active() or not p or c.checkout:get() == "local" or c.checkout:get() == "existing" then
			return
		end
		local now = proposal:peek()
		if not now or now.project ~= p.id then
			ui.after(0, function()
				own_branch:set("")
				wanted:set("")
				propose(nil)
			end)
		end
	end)
	ui.effect(function()
		local typed = wanted:get()
		local now = proposal:peek()
		if now and typed ~= now.name and typed ~= "" then
			ui.after(250, function()
				if wanted:peek() == typed then
					propose(typed)
				end
			end)
		end
	end)

	local function typed_branch(): string
		return string.match(own_branch:get(), "^%s*(.-)%s*$") or ""
	end
	ui.effect(function()
		local typed, p = typed_branch(), here()
		if typed == "" or not p then
			return
		end
		ui.after(250, function()
			Worktrees.ask(p, "propose", { branch = typed }, function(made: any)
				local problem = if type(made) == "table" then made.branchProblem else nil
				branch_problem:set(if problem then { branch = typed, kind = problem.kind, checkout = problem.checkout } else nil)
			end)
		end)
	end)
	-- (Of the branch as it reads now, not one typed before.)
	local function problem(): { branch: string, kind: string, checkout: string? }?
		local known = branch_problem:get()
		return if known and known.branch == typed_branch() and c.checkout:get() ~= "local" and c.checkout:get() ~= "existing" then known else nil
	end
	local function branch_error(): string?
		local now = problem()
		if not now then
			return nil
		elseif now.kind == "invalid" then
			return ui.t("chat.where.checkout.branch_invalid"):get()
		elseif now.checkout then
			local p = here()
			local name = if p and p.path == now.checkout then ui.t("ds.where.main"):get() else Worktrees.folder(now.checkout)
			return ui.t("chat.where.checkout.branch_out", { name = name }):get()
		end
		return ui.t("chat.where.checkout.branch_exists"):get()
	end

	-- The project's own default for new chats, once each time one is begun
	-- there, and only while nothing was picked meanwhile.
	local defaulted: string? = nil
	ui.effect(function()
		local p = here()
		if not c.active() then
			defaulted = nil
			return
		end
		if not p or c.remember == false then
			return
		end
		ui.after(0, function()
			Worktrees.read_settings(p)
		end)
		local s = Worktrees.settings(p.id)
		if not s or defaulted == p.id then
			return
		end
		defaulted = p.id
		local starts = s.defaults and s.defaults.newChatsIn
		if starts then
			c.checkout:set(if starts == "main" then "local" else "worktree")
		end
	end)

	local function main_row(): Worktrees.Row?
		local p = here()
		return if p then Worktrees.row(p.id, p.path) else nil
	end
	local function main_chats(): number
		local p = here()
		return if p then #Worktrees.chats_in(p.device, p.path) else 0
	end
	local picked = ui.state(`chat_where_picked.{slot}`, "")
	local function unpicked(): { id: string, name: string, branch: string? }?
		local lost = if c.gone then c.gone() else nil
		return if lost and picked:get() ~= lost.id then lost else nil
	end
	local work = {
		lost = unpicked,
		on_pick = function()
			local lost = if c.gone then c.gone() else nil
			picked:set(if lost then lost.id else "")
		end,
		stays = function(): boolean
			return c.stays ~= nil and c.stays()
		end,
		existing = existing,
		worktrees = function(): { any }
			return worktrees:get()
		end,
		main_branch = function(): string?
			local ref = main_ref()
			return if ref then ref.name else nil
		end,
		main = function(): string
			local said: { string } = {}
			local ref, row, chats = main_ref(), main_row(), main_chats()
			if ref then
				table.insert(said, ref.name)
			end
			if row and not row.error then
				table.insert(said, if row.changes > 0
					then ui.t("chat.where.checkout.changed", { n = row.changes }):get()
					else ui.t("chat.where.checkout.clean"):get())
			end
			if chats > 0 then
				table.insert(said, ui.t("chat.where.checkout.chats", { n = chats }):get())
			end
			return table.concat(said, " · ")
		end,
		main_warning = function(): string?
			local row, chats = main_row(), main_chats()
			if row and row.changes > 0 then
				return ui.t("chat.where.checkout.on_top", { n = row.changes }):get()
			end
			return if chats > 0 then ui.t("chat.where.checkout.shared", { n = chats }):get() else nil
		end,
		shared = function(): string?
			local p, path = here(), existing:get()
			local chats = if p and path then #Worktrees.chats_in(p.device, path) else 0
			return if chats > 0 then ui.t("chat.where.checkout.shared", { n = chats }):get() else nil
		end,
		name = wanted,
		name_error = function(): string?
			return if name_error:get() then ui.t("chat.where.checkout.taken"):get() else nil
		end,
		shown_name = function(): string
			local now = proposal:get()
			return if now then now.name else ""
		end,
		reroll = function()
			propose(nil)
		end,
		own_branch = own_branch,
		branch_error = branch_error,
		-- The way out of a branch checked out already: work where it is.
		branch_use = function(): { label: string, run: () -> () }?
			local now, p = problem(), here()
			local at = now and now.checkout
			if not at or not p then
				return nil
			end
			local main = at == p.path
			return {
				label = ui.t("chat.where.checkout.branch_use", { name = if main then ui.t("ds.where.main"):get() else Worktrees.folder(at) }):get(),
				run = function()
					own_branch:set("")
					if main then
						c.checkout:set("local")
					else
						existing:set(at)
						c.checkout:set("existing")
					end
				end,
			}
		end,
		prefix = function(): string
			local now = proposal:get()
			return if now then now.prefix else ""
		end,
		renames = function(): boolean
			local p = here()
			local s = if p then Worktrees.settings(p.id) else nil
			return s == nil or s.defaults == nil or s.defaults.renameFromTitle ~= false
		end,
		folder = function(): string?
			-- (Its end: which of the folders the project's go in, and its name.)
			local now = proposal:get()
			local tail = if now then string.match(now.folder, "[^/\\]+[/\\][^/\\]+$") else nil
			return if tail then `…/{tail}` elseif now then now.folder else nil
		end,
		-- Another worktree's branch is taken as committed.
		from_note = function(): string?
			local p, base = here(), c.branch:get()
			local list = if p then Worktrees.list(p.id) else nil
			for _, row in if list then list.rows else {} do
				if row.branch == base and row.changes > 0 then
					return ui.t("chat.where.checkout.left_behind", { n = row.changes, name = if row.main then ui.t("ds.where.main"):get() else row.name }):get()
				end
			end
			return nil
		end,
		setup = function(): string?
			local p = here()
			return if p then M.setup_words(Worktrees.settings(p.id)) else nil
		end,
		on_setup = function()
			local p = here()
			if p then
				route.settings(`project:{p.id}`)
			end
		end,
		on_open = function()
			local p = here()
			if p then
				Worktrees.refresh(p.id)
				Worktrees.read_settings(p, true)
				reread:set(reread:peek() + 1)
			end
		end,
	}

	local blocked = ui.computed(function(): string?
		if not c.active() then
			return nil
		end
		local id = c.project:get()
		if id and id ~= M.NO_PROJECT then
			local p = project_row(id)
			if not p then
				return ui.t("chat.where.blocked.project_gone"):get()
			end
		end
		if on_cloud() and (id == nil or id == M.NO_PROJECT) then
			return ui.t("chat.where.blocked.cloud_needs_project"):get()
		end
		local lost = unpicked()
		if lost then
			return ui.t("chat.composer.folder_gone", { name = lost.name }):get()
		end
		local wrong = if here() then branch_error() else nil
		if wrong then
			return `{typed_branch()}: {wrong}`
		end
		return nil
	end)
	local function plan(): Plan
		local p = project_row(c.project:peek())
		if not p then
			return { project = nil, device = c.device:peek(), branch = nil, cwd = nil, worktree = false }
		end
		local name = c.branch:peek()
		if c.device:peek() == M.CLOUD and cloud_repo(p) then
			return { project = p.id, device = nil, branch = name, cwd = nil, worktree = false, cloud = true }
		end
		local kind = c.checkout:peek()
		if kind == "existing" and existing:peek() then
			for _, item in worktrees:peek() do
				if item.value == existing:peek() then
					return { project = p.id, device = p.device, branch = item.hint, cwd = item.value, worktree = false }
				end
			end
		end
		if kind ~= "local" and p.git then
			local offered = proposal:peek()
			local shown = if name_error:peek() then nil elseif wanted:peek() ~= "" then wanted:peek() elseif offered then offered.name else nil
			local own = string.match(own_branch:peek(), "^%s*(.-)%s*$")
			return { project = p.id, device = p.device, branch = name, cwd = p.path, worktree = true, name = shown, own_branch = if own ~= "" then own else nil }
		end
		local ref = main_ref()
		return { project = p.id, device = p.device, branch = if ref then ref.name else name, cwd = p.path, worktree = false }
	end

	return {
		devices = devices,
		projects = projects,
		branches = bases,
		branches_empty = branches_empty,
		blocked = blocked,
		plan = plan,
		refs = refs,
		work = work,
		-- Sent: the next new chat gets a name of its own.
		sent = function()
			proposal:set(nil)
			own_branch:set("")
			c.branch:set(nil)
			reread:set(reread:peek() + 1)
		end,
		-- Where it would work, said: the page's header says it too.
		at = function(): { branch: string?, checkout: string? }
			local p = here()
			local kind = c.checkout:get()
			if not p then
				return { branch = c.branch:get() }
			elseif kind == "local" then
				local ref = main_ref()
				return { branch = if ref then ref.name else nil, checkout = ui.t("ds.where.main"):get() }
			elseif kind == "existing" then
				for _, item in worktrees:get() do
					if item.value == existing:get() then
						return { branch = item.hint, checkout = item.label }
					end
				end
			end
			local now, own = proposal:get(), typed_branch()
			local name = if wanted:get() ~= "" then wanted:get() elseif now then now.name else ""
			return { branch = if own ~= "" then own elseif name ~= "" and now then now.prefix .. name else c.branch:get(), checkout = if name ~= "" then name else nil }
		end,
	}
end

-- What preparing a worktree will do, in a line. Nil until it's known.
function M.setup_words(snapshot: any?): string?
	if not snapshot then
		return nil
	end
	local s = snapshot.defaults or snapshot.settings or {}
	local out: { string } = {}
	for _, d in snapshot.databases or {} do
		table.insert(out, d.name)
	end
	for _, file in s.envFiles or {} do
		if file.mode ~= "skip" then
			table.insert(out, file.path)
		end
	end
	if s.dependencies == "install" then
		table.insert(out, if (s.installCommand or "") ~= "" then s.installCommand else snapshot.detectedInstallCommand or "")
	elseif s.dependencies ~= "skip" then
		for _, path in s.dependencyPaths or {} do
			table.insert(out, path)
		end
	end
	if (s.setupCommand or "") ~= "" then
		table.insert(out, (string.match(s.setupCommand, "^%s*([^\r\n]+)")))
	end
	for i = #out, 1, -1 do
		if out[i] == "" then
			table.remove(out, i)
		end
	end
	return if #out > 0 then table.concat(out, " · ") else ui.t("chat.where.checkout.no_setup"):get()
end

return M
