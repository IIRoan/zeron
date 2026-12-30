-- GitHub for the PR Review tests: the plugin's own github.luau (its tasks
-- and cache), answered from `world` instead of the network. Nothing leaves
-- the test, and every request is counted by its name in `world.asked`.
local world = require("./world")

local function has(text: string, words: string): boolean
	return string.find(text, words, 1, true) ~= nil
end

local function named(query: string): string
	if string.match(query, "^%s*mutation") then return "mutation" end
	if has(query, "viewerViewedState") then return if has(query, "viewer { login }") then "detail" else "files" end
	if has(query, "search(") then return "search" end
	if has(query, "defaultBranchRef") then return "stack" end
	return "branch"
end

-- A page of 100 of a list, as GraphQL pages one.
local function paged(list: { any }, after: string?): any
	local from = tonumber(after or "") or 0
	local to = math.min(#list, from + 100)
	return { nodes = { table.unpack(list, from + 1, to) }, totalCount = #list, pageInfo = { hasNextPage = to < #list, endCursor = tostring(to) } }
end

return function(zeron: any, auth: any)
	local M = require("./github_real")(zeron, auth)
	local function answer(name: string, detail: any, value: () -> any): any
		world.asked[name] = (world.asked[name] or 0) + 1
		table.insert(world.log, { name = name, detail = detail })
		return M.task(function(resolve, reject)
			local function go()
				local why = world.fail[name] or world.fail.all
				if why then reject(why) else resolve(value()) end
			end
			if world.hold[name] then world.held[name] = go else go() end
		end)
	end
	function M.graphql(query: string, vars: any?, opts: any?): any
		local v = vars or {}
		local name = named(query)
		return answer(name, { query = query, vars = v, background = opts ~= nil and opts.background == true }, function(): any
			if name == "detail" then
				local pr = table.clone(world.pr)
				pr.files = paged(world.pr.files, nil)
				return { viewer = { login = "ada" }, repository = { viewerPermission = "WRITE", pullRequest = pr } }
			elseif name == "files" then
				return { repository = { pullRequest = { headRefOid = world.pr.headRefOid, baseRefOid = world.pr.baseRefOid, files = paged(world.pr.files, v.after) } } }
			elseif name == "search" then
				local found = world.search(v.q)
				return { search = { nodes = found, issueCount = #found, pageInfo = { hasNextPage = false } } }
			elseif name == "branch" then
				local pr = world.branches[v.branch]
				return { repository = { pullRequests = { nodes = if pr then { pr } else {} } } }
			elseif name == "stack" then
				return { repository = { defaultBranchRef = { name = "main" }, under = { nodes = {} }, over = { nodes = {} } } }
			end
			return { ok = true }
		end)
	end
	function M.rest(method: string, path: string, body: any?): any
		if method == "GET" and has(path, "/compare/") and world.compare then
			return answer("compare", { path = path }, function(): any return world.compare(path) end)
		end
		return answer(`{method} rest`, { path = path, body = body }, function(): any return {} end)
	end
	function M.text(path: string, accept: string): any
		return answer(if has(accept, "diff") then "diff" else "contents", { path = path }, function(): any
			return if has(accept, "diff") then world.diff else world.contents
		end)
	end
	return M
end
