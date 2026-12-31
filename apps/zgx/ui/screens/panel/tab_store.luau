--!strict
-- What of a panel's or a dock's tabs outlives the app, and what a closed tab comes back as: plain functions over screens/panel/state's records.

local M = {}

-- As many chats' (and checkouts') tabs as are kept, the longest unused dropped first.
M.KEEP = 200
M.CLOSED = 10

-- What a tab is, without what only this run of the app knows (how to attach to its terminal, its badge).
local LASTING = { "id", "kind", "path", "file", "url", "n", "terminal", "device", "run", "plugin", "plugin_kind", "title", "named", "icon", "data", "chat", "profile" }

local function lasting(tab: any): any
	local out: any = { history = tab.history }
	for _, field in LASTING do
		out[field] = tab[field]
	end
	return out
end

-- An action can be reattached by id. Without one, showing the tab would run it again.
local function can_restore(tab: any): boolean
	return tab.kind ~= "terminal" or not tab.run or (type(tab.terminal) == "string" and tab.terminal ~= "")
end

-- `transient`: a tab with nothing to come back to (a side chat never sent).
function M.saved(sessions: { [string]: any }, skip: ((tab: any) -> boolean)?): { [string]: any }
	local function transient(tab: any): boolean
		return not can_restore(tab) or (skip ~= nil and skip(tab))
	end
	local keys: { string } = {}
	for key, s in sessions do
		if #s.tabs > 0 then
			table.insert(keys, key)
		end
	end
	table.sort(keys, function(a, b): boolean
		local x, y = sessions[a].at or 0, sessions[b].at or 0
		return if x == y then a < b else x > y
	end)
	local out = {}
	-- Only sessions that actually persist count towards the limit.
	local saved = 0
	for i = 1, #keys do
		local s = sessions[keys[i]]
		local tabs, kept = {}, {} :: { [string]: boolean }
		for _, tab in s.tabs do
			-- (An agent's own browser tab: its session ends with the app.)
			if tab.kind ~= "launcher" and not tab.profile and not (transient and transient(tab)) then
				table.insert(tabs, lasting(tab))
				kept[tab.id] = true
			end
		end
		local visited = {}
		for _, id in s.visited do
			if kept[id] then
				table.insert(visited, id)
			end
		end
		if #tabs > 0 then
			saved += 1
			out[keys[i]] = { tabs = tabs, active = if s.active and kept[s.active] then s.active else visited[1] or tabs[#tabs].id, visited = visited, at = s.at }
			if saved >= M.KEEP then
				break
			end
		end
	end
	return out
end

local function number_of(id: any): number?
	return if type(id) == "string" then tonumber(string.match(id, "^tab(%d+)$")) else nil
end

-- What was saved, whatever it holds: tabs missing what they need are left out. And the next free tab number. An id is one tab's in the
-- whole window (its page and its terminal go by it): a second tab of an id, or one not of our making, gets a new one.
function M.restored(saved: any): ({ [string]: any }, number)
	local out: { [string]: any }, most = {}, 0
	saved = if type(saved) == "table" then saved else {}
	for _, s in saved do
		for _, tab in if type(s) == "table" and type(s.tabs) == "table" then s.tabs else {} do
			most = math.max(most, if type(tab) == "table" then number_of(tab.id) or 0 else 0)
		end
	end
	local used: { [string]: boolean } = {}
	for key, s in saved do
		local tabs, ids = {}, {} :: { [string]: string }
		for _, tab in if type(s) == "table" and type(s.tabs) == "table" then s.tabs else {} do
			if type(tab) == "table" and type(tab.id) == "string" and type(tab.kind) == "string" and not ids[tab.id] then
				local whole = (tab.kind ~= "plugin" or (type(tab.plugin) == "string" and type(tab.plugin_kind) == "string"))
					and ((tab.kind ~= "side_chat" and tab.kind ~= "subagent") or type(tab.chat) == "string")
				if whole and can_restore(tab) then
					local t = lasting(tab)
					-- (Its terminal may be gone: looked for as it shows.)
					t.restored = if t.terminal then true else nil
					if t.kind == "terminal" and (type(t.terminal) ~= "string" or t.terminal == "") then
						t.terminal, t.ended = nil, true
					end
					if used[t.id] or not number_of(t.id) then
						most += 1
						t.id = `tab{most}`
					end
					used[t.id] = true
					ids[tab.id] = t.id
					table.insert(tabs, t)
				end
			end
		end
		if #tabs > 0 and type(key) == "string" then
			local visited = {}
			for _, id in if type(s.visited) == "table" then s.visited else {} do
				if ids[id] then
					table.insert(visited, ids[id])
				end
			end
			out[key] = { tabs = tabs, active = if s.active then ids[s.active] or tabs[1].id else tabs[1].id, visited = visited, at = tonumber(s.at) or 0 }
		end
	end
	return out, most + 1
end

-- Explicit restart is the only way to repeat a closed action.
function M.again(tab: any, id: string): any
	local t = lasting(tab)
	t.id, t.terminal, t.history = id, nil, nil
	return t
end

-- A reopened action is a read-only result, even if it closed before its
-- terminal id arrived. Its output never goes into the persistent tab store.
function M.reopen(tab: any, id: string): any
	local t = M.again(tab, id)
	if t.kind == "terminal" and t.run then
		t.ended = true
		t.result = tab.result
	end
	return t
end

return M
