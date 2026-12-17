--!strict
-- Resolve by repository first. Branch names alone are ambiguous across
-- projects, and an uninitialized submodule can report its parent's remote.
local function worktree(listing: string, branch: string): string?
	local path = nil
	for field in string.gmatch(listing, "[^%z]+") do
		if string.sub(field, 1, 9) == "worktree " then
			path = string.sub(field, 10)
		elseif field == "branch refs/heads/" .. branch then
			return path
		end
	end
	return nil
end

return function(zeron: any, pulls: any)
	return function(pr: any, done: (any) -> ())
		local repo = pr.headRepo or (not pr.isCrossRepository and string.match(pr.url, "^https://github.com/([^/]+/[^/]+)/pull/"))
		if not repo or not pr.headRefName or pr.headRefName == "" then
			done(nil)
			return
		end
		local function matches(name: string?): boolean
			return name ~= nil and string.lower(name) == string.lower(repo)
		end

		local projects = zeron.projects()
		local ids = {}
		for id, project in projects do
			if project.here and project.path and project.path ~= "" then
				table.insert(ids, id)
			end
		end
		table.sort(ids)
		-- Prefer an existing checkout even if an earlier clone also matched.
		local fallback = nil
		local function inspect(id: string, root: string, skip: () -> ())
			local opts = { cwd = root, timeout = 10 }
			zeron.run("git", { "worktree", "list", "--porcelain", "-z" }, opts):after(function(r: any)
				if r and r.status == 0 then
					local path = worktree(r.stdout or "", pr.headRefName)
					local target = { project = id, device = projects[id].device, cwd = path or root,
						branch = pr.headRefName, prepare = not path }
					if path then
						done(target)
						return
					end
					fallback = fallback or target
				end
				skip()
			end, skip)
		end

		-- Visit project roots in stable order, then matching submodules.
		-- Recheck each submodule's own remote before using its worktrees.
		local candidates = {}
		for _, id in ids do
			table.insert(candidates, { id = id, path = projects[id].path, root = true })
		end
		local function try(i: number)
			local candidate = candidates[i]
			if not candidate then
				done(fallback)
				return
			end
			local function skip()
				try(i + 1)
			end
			local function collect(subs: { any })
				for _, sub in subs do
					if matches(sub.repo) and string.sub(sub.path, 1, 1) ~= "/"
						and not table.find(string.split(sub.path, "/"), "..") then
						table.insert(candidates, { id = candidate.id, path = `{candidate.path}/{sub.path}`, root = false })
					end
				end
				skip()
			end
			pulls.repositories(candidate.path):after(function(names: { string })
				if matches(names[1]) then
					inspect(candidate.id, candidate.path, skip)
					return
				end
				if candidate.root then
					for _, name in names do
						if matches(name) then
							pulls.submodules(candidate.path):after(collect, skip)
							return
						end
					end
				end
				skip()
			end, skip)
		end
		try(1)
	end
end
