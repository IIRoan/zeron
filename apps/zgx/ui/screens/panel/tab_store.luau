--!strict
-- What of a panel's or a dock's tabs outlives the app, and what a closed tab comes back as: plain functions over screens/panel/state's records.

local M = {}

-- As many chats' (and checkouts') tabs as are kept, the longest unused dropped first.
M.KEEP = 200
M.CLOSED = 10

-- What a tab is, without what only this run of the app knows (how to attach to its terminal, its badge).
local LASTING = { "id", "kind", "path", "url", "n", "terminal", "device", "run", "plugin", "plugin_kind", "title", "named", "icon", "data", "chat" }

local function lasting(tab: any): any
	local out: any = {}
	for _, field in LASTING do
		out[field] = tab[field]
	end
	return out
end

-- `transient`: a tab with nothing to come back to (a side chat never sent).
function M.saved(sessions: { [string]: any }, transient: ((tab: any) -> boolean)?): { [string]: any }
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
	for i = 1, math.min(#keys, M.KEEP) do
		local s = sessions[keys[i]]
		local tabs, kept = {}, {} :: { [string]: boolean }
		for _, tab in s.tabs do
			if tab.kind ~= "launcher" and not (transient and transient(tab)) then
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
			out[keys[i]] = { tabs = tabs, active = if s.active and kept[s.active] then s.active else visited[1] or tabs[#tabs].id, visited = visited, at = s.at }
		end
	end
	return out
end

-- What was saved, whatever it holds: tabs missing what they need are left out. And the next free tab number.
function M.restored(saved: any): ({ [string]: any }, number)
	local out: { [string]: any }, most = {}, 0
	for key, s in if type(saved) == "table" then saved else {} do
		local tabs, ids = {}, {} :: { [string]: boolean }
		for _, tab in if type(s) == "table" and type(s.tabs) == "table" then s.tabs else {} do
			if type(tab) == "table" and type(tab.id) == "string" and type(tab.kind) == "string" and not ids[tab.id] then
				local whole = (tab.kind ~= "plugin" or (type(tab.plugin) == "string" and type(tab.plugin_kind) == "string"))
					and ((tab.kind ~= "side_chat" and tab.kind ~= "subagent") or type(tab.chat) == "string")
				if whole then
					local t = lasting(tab)
					-- (Its terminal may be gone: looked for as it shows.)
					t.restored = if t.terminal then true else nil
					ids[t.id] = true
					table.insert(tabs, t)
				end
				most = math.max(most, tonumber(string.match(tab.id, "^tab(%d+)$")) or 0)
			end
		end
		if #tabs > 0 and type(key) == "string" then
			local visited = {}
			for _, id in if type(s.visited) == "table" then s.visited else {} do
				if ids[id] then
					table.insert(visited, id)
				end
			end
			out[key] = { tabs = tabs, active = if s.active and ids[s.active] then s.active else tabs[1].id, visited = visited, at = tonumber(s.at) or 0 }
		end
	end
	return out, most + 1
end

-- A closed tab as it opens again: the same thing, its terminal a new one (closing ended it).
function M.again(tab: any, id: string): any
	local t = lasting(tab)
	t.id, t.terminal = id, nil
	return t
end

return M
