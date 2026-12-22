--!strict
-- GitHub's API as you, with the sign-in this plugin keeps (auth.luau): the
-- same calls as the GitHub plugin's gh.luau, so its pulls.luau reads and
-- writes through it unchanged, but over HTTPS with your token, not gh's
-- account. A private repository is read as the token may read it.
--
--   gh.graphql(query, variables, { background })   a task of `data`
--   gh.rest(method, path, body?)                    a task of the answer
--   gh.text(path, accept)                           the answer as text (a
--                                                   diff), ETag-cached
--   gh.cached(key, ok), gh.keep(key, value)         the plugin's database
--
-- A task is GitHub's answer to come: `task:after(ok, failed)`, `failed` told
-- what went wrong in words a person can act on.

export type Task = { after: (self: Task, ok: (value: any) -> (), failed: ((why: string) -> ())?) -> Task }

local API = "https://api.github.com/"

return function(zeron: any, auth: any)
	local M = {}

	-- A value to come: `start(resolve, reject)` runs at once; whoever asks
	-- after it settles hears straight away (gh.luau's).
	local function task(start: (resolve: (value: any) -> (), reject: (why: string) -> ()) -> ()): Task
		local settled, ok, value = false, false, nil :: any
		local waiting: { { ok: (value: any) -> (), failed: ((why: string) -> ())? } } = {}
		local function settle(good: boolean, v: any)
			if settled then
				return
			end
			settled, ok, value = true, good, v
			for _, w in waiting do
				if good then
					w.ok(v)
				elseif w.failed then
					(w.failed :: (why: string) -> ())(v)
				end
			end
			waiting = {}
		end
		local t = {} :: any
		function t.after(self: Task, on_ok: (value: any) -> (), on_failed: ((why: string) -> ())?): Task
			if not settled then
				table.insert(waiting, { ok = on_ok, failed = on_failed })
			elseif ok then
				on_ok(value)
			elseif on_failed then
				on_failed(value)
			end
			return self
		end
		start(function(v: any)
			settle(true, v)
		end, function(why: string)
			settle(false, why)
		end)
		return t :: Task
	end
	M.task = task

	-- Once GitHub says its limit is reached, nothing is asked until it
	-- resets (every ask fails at once, saying when).
	local limited_until = 0
	local in_flight: { [string]: Task } = {}

	-- A few at a time, what you asked ahead of what the plugin asks itself.
	local MAX_RUNNING = 4
	local running = 0
	local waiting: { { start: () -> (), background: boolean } } = {}
	local function next_waiting()
		while running < MAX_RUNNING and #waiting > 0 do
			local w = table.remove(waiting, 1) :: any
			running += 1
			w.start()
		end
	end
	local function queued(start: (finished: () -> ()) -> (), background: boolean?)
		local function go()
			local done = false
			start(function()
				if not done then
					done = true
					running -= 1
					next_waiting()
				end
			end)
		end
		local entry = { start = go, background = background == true }
		if background then
			table.insert(waiting, entry)
		else
			local at = #waiting + 1
			for i, w in waiting do
				if w.background then
					at = i
					break
				end
			end
			table.insert(waiting, at, entry)
		end
		next_waiting()
	end

	-- GitHub's word on a failed answer, as something to act on.
	local function said(status: number, headers: { [string]: string }, body: any): string
		local message = if type(body) == "table" and type(body.message) == "string" then body.message else nil
		if status == 401 then
			auth.rejected()
			return zeron.s("auth.rejected")
		end
		local sso = headers["x-github-sso"]
		if sso and string.find(sso, "required", 1, true) then
			return zeron.s("auth.sso", { url = string.match(sso, "url=(%S+)") or "https://github.com/settings/tokens" })
		end
		if (status == 403 or status == 429) and (headers["x-ratelimit-remaining"] == "0" or (message and string.find(string.lower(message), "rate limit", 1, true))) then
			local reset = tonumber(headers["x-ratelimit-reset"] or "")
			limited_until = reset or (os.time() + 15 * 60)
			return zeron.s("gh.rate_limit_until", { at = os.date("%H:%M", limited_until) })
		end
		if status == 404 then
			return zeron.s("auth.not_found")
		end
		return message or zeron.s("gh.said_no")
	end

	-- One request: a task of `{ status, headers, body, json }` for any answer
	-- GitHub gave (2xx and 304), else what went wrong. `share`: a read,
	-- joined by the same read asked meanwhile.
	local function request(method: string, url: string, headers: { [string]: string }, body: string?, share: boolean?, background: boolean?): Task
		local token = auth.token()
		if not token then
			return task(function(_, reject)
				reject(zeron.s("auth.signed_out"))
			end)
		end
		if os.time() < limited_until then
			return task(function(_, reject)
				reject(zeron.s("gh.rate_limit_until", { at = os.date("%H:%M", limited_until) }))
			end)
		end
		local key = if share then `{method} {url}\0{headers.Accept or ""}\0{body or ""}` else nil
		if key and in_flight[key] then
			return in_flight[key]
		end
		local all = table.clone(headers)
		all.Authorization = `Bearer {token}`
		all["X-GitHub-Api-Version"] = "2022-11-28"
		all["User-Agent"] = "Zeron-PR-Review"
		all.Accept = all.Accept or "application/vnd.github+json"
		local t = task(function(resolve, reject)
			queued(function(finished: () -> ())
				local function settle()
					finished()
					if key then
						in_flight[key] = nil
					end
				end
				ui.fetch(url, { method = method, headers = all, body = body }):after(function(r: any)
					settle()
					local status = tonumber(r and r.status) or 0
					if (status >= 200 and status < 300) or status == 304 then
						resolve(r)
					else
						local decoded = r and r.json
						if decoded == nil and r and type(r.body) == "string" then
							local ok, v = pcall(ui.json.decode, r.body)
							decoded = if ok then v else nil
						end
						reject(said(status, (r and r.headers) or {}, decoded))
					end
				end, function(err: any)
					settle()
					reject(tostring(if type(err) == "table" and err.message then err.message else err))
				end)
			end, background)
		end)
		if key then
			in_flight[key] = t
		end
		return t
	end

	local function json_of(r: any): any
		if r.json ~= nil then
			return r.json
		end
		if type(r.body) ~= "string" or string.match(r.body, "^%s*$") then
			return {}
		end
		local ok, v = pcall(ui.json.decode, r.body)
		return if ok then v else {}
	end

	function M.graphql(query: string, variables: { [string]: any }?, opts: { background: boolean? }?): Task
		return task(function(resolve, reject)
			local body = ui.json.encode({ query = query, variables = variables or {} })
			local read = not string.match(query, "^%s*mutation")
			request("POST", API .. "graphql", { ["Content-Type"] = "application/json" }, body, read, opts and opts.background):after(function(r: any)
				local answer = json_of(r)
				if type(answer) ~= "table" then
					reject(zeron.s("gh.unreadable"))
				elseif answer.errors and answer.errors[1] and (answer.data == nil or not read) then
					local first = answer.errors[1]
					if first.type == "RATE_LIMITED" then
						limited_until = os.time() + 15 * 60
					end
					reject(tostring(first.message or zeron.s("gh.said_no")))
				else
					resolve(answer.data or {})
				end
			end, reject)
		end)
	end

	function M.rest(method: string, path: string, body: { [string]: any }?): Task
		return task(function(resolve, reject)
			local headers: { [string]: string } = {}
			local text: string? = nil
			if body then
				headers["Content-Type"] = "application/json"
				text = ui.json.encode(body)
			end
			request(method, API .. path, headers, text, method == "GET"):after(function(r: any)
				resolve(json_of(r))
			end, reject)
		end)
	end

	-- REST reads asked before: each one's ETag and answer. An unchanged one is
	-- GitHub's 304, which costs none of the hour's quota.
	local MAX_TAGGED = 16
	local tagged: { [string]: { etag: string, body: string } } = {}
	local tagged_order: { string } = {}

	function M.text(path: string, accept: string): Task
		local key = `{accept}\0{path}`
		local known = tagged[key]
		local headers: { [string]: string } = { Accept = accept }
		if known then
			headers["If-None-Match"] = known.etag
		end
		return task(function(resolve, reject)
			request("GET", API .. path, headers, nil, true):after(function(r: any)
				if r.status == 304 and known then
					resolve(known.body)
					return
				end
				local body = if type(r.body) == "string" then r.body else ""
				local etag = r.headers and r.headers["etag"]
				if etag and etag ~= "" then
					if not tagged[key] then
						table.insert(tagged_order, key)
						if #tagged_order > MAX_TAGGED then
							tagged[table.remove(tagged_order, 1) :: string] = nil
						end
					end
					tagged[key] = { etag = etag, body = body }
				end
				resolve(body)
			end, reject)
		end)
	end

	-- A diff is asked for once per pair of commits, so each push leaves one
	-- nobody reads again. The latest are kept: a full database (100 MB)
	-- refuses every write, the lists' and pull requests' too.
	local KEPT_DIFFS = 40
	local PRUNE = `DELETE FROM cache WHERE key LIKE 'diff:%' AND key NOT IN (SELECT key FROM cache WHERE key LIKE 'diff:%' ORDER BY at DESC, rowid DESC LIMIT {KEPT_DIFFS})`

	-- The cache: one table, made once; every read and write waits for it.
	local ready = task(function(resolve, reject)
		zeron.db.exec("CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, value TEXT NOT NULL, at INTEGER NOT NULL)"):after(function()
			resolve(true)
			zeron.db.exec(PRUNE)
		end, function(err: any)
			reject(tostring(if type(err) == "table" and err.message then err.message else err))
		end)
	end)

	-- (Not diffs: they are large, and whoever shows one holds it already.)
	local memory: { [string]: { value: any, at: number } } = {}
	local function is_diff(key: string): boolean
		return string.sub(key, 1, 5) == "diff:"
	end

	function M.cached(key: string, ok: (value: any?, at: number?) -> ())
		local known = memory[key]
		if known then
			ok(known.value, known.at)
			return
		end
		ready:after(function()
			zeron.db.query("SELECT value, at FROM cache WHERE key = ?", { key }):after(function(rows: any)
				local row = type(rows) == "table" and rows[1] or nil
				if row then
					local ok_decode, value = pcall(ui.json.decode, row.value)
					if ok_decode and value ~= nil and not memory[key] and not is_diff(key) then
						memory[key] = { value = value, at = row.at }
					end
					ok(if ok_decode then value else nil, row.at)
				else
					ok(nil, nil)
				end
			end, function()
				ok(nil, nil)
			end)
		end, function()
			ok(nil, nil)
		end)
	end

	function M.keep(key: string, value: any)
		local diff = is_diff(key)
		if not diff then
			memory[key] = { value = value, at = os.time() }
		end
		ready:after(function()
			zeron.db.exec("INSERT OR REPLACE INTO cache (key, value, at) VALUES (?, ?, ?)", { key, ui.json.encode(value), os.time() })
			if diff then
				zeron.db.exec(PRUNE)
			end
		end)
	end

	-- What was kept goes with a sign-out: another account may not see it.
	function M.forget()
		memory = {}
		tagged, tagged_order = {}, {}
		ready:after(function()
			zeron.db.exec("DELETE FROM cache")
		end)
	end

	return M
end
