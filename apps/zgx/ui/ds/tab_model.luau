--!strict
-- What a strip of tabs does with plain lists: the same at every level (chat tabs, panel tabs, dock tabs). No interface here, so it's tested on its own.

local M = {}

-- A tab's width: never under LEAST but for a pinned one, never over MOST. PINNED is a lead alone.
M.LEAST, M.MOST, M.PINNED, M.GAP = 120, 220, 28, 4

export type Fit = {
	list: { string },
	active: string?,
	-- The least each tab takes.
	least: (id: string) -> number,
	room: number,
	-- What the overflow button takes once it shows.
	more: number,
	-- What the strip showed last, and the tabs used last, newest first.
	shown: { string }?,
	recent: { string }?,
}

-- Which tabs the strip shows, in the list's order. It keeps those it showed while they fit, drops from the right,
-- and never drops the active one: one that was hidden takes the place of the shown tab used longest ago.
function M.fit(o: Fit): ({ string }, { string })
	local total = 0
	for i, id in o.list do
		total += o.least(id) + (if i > 1 then M.GAP else 0)
	end
	if o.room <= 0 or total <= o.room then
		return table.clone(o.list), {}
	end
	local room = o.room - o.more - M.GAP
	local on: { [string]: boolean } = {}
	local taken = 0
	local function add(id: string)
		on[id] = true
		taken += o.least(id) + M.GAP
	end
	local function drop(id: string)
		on[id] = nil
		taken -= o.least(id) + M.GAP
	end
	local was = o.shown or {}
	for _, id in o.list do
		if table.find(was, id) then
			add(id)
		end
	end
	local active = if o.active and table.find(o.list, o.active) then o.active else nil
	local came = active ~= nil and #was > 0 and not on[active]
	if active and not on[active] then
		add(active)
	end
	local function age(id: string): number
		return table.find(o.recent or {}, id) or math.huge
	end
	while taken - M.GAP > room do
		local out: string? = nil
		for i = #o.list, 1, -1 do
			local id = o.list[i]
			if on[id] and id ~= active and (out == nil or (came and age(id) > age(out))) then
				out = id
			end
		end
		if not out then
			break
		end
		drop(out)
		came = false
	end
	for _, id in o.list do
		if not on[id] then
			if taken + o.least(id) > room then
				break
			end
			add(id)
		end
	end
	local shown, hidden = {}, {}
	for _, id in o.list do
		table.insert(if on[id] then shown else hidden, id)
	end
	return shown, hidden
end

-- `id` put after `prev`, else before `next`: a drop on a strip that may not show every tab.
function M.moved(list: { string }, id: string, prev: string?, next: string?): { string }
	local out = {}
	for _, k in list do
		if k ~= id then
			table.insert(out, k)
		end
	end
	if #out == #list then
		return list
	end
	local after = if prev then table.find(out, prev) else nil
	local before = if next then table.find(out, next) else nil
	table.insert(out, if after then after + 1 elseif before then before else #out + 1, id)
	return out
end

-- Where to go as the tabs in `gone` close: the nearest left to the right of `from`, else to its left.
function M.neighbour(list: { string }, from: string, gone: { string }): string?
	local at = table.find(list, from)
	if not at then
		return nil
	end
	for i = at + 1, #list do
		if not table.find(gone, list[i]) then
			return list[i]
		end
	end
	for i = at - 1, 1, -1 do
		if not table.find(gone, list[i]) then
			return list[i]
		end
	end
	return nil
end

-- The tab `by` places along from `from`, round the ends.
function M.step(list: { string }, from: string?, by: number): string?
	if #list == 0 then
		return nil
	end
	local at = if from then table.find(list, from) else nil
	if not at then
		return if by > 0 then list[1] else list[#list]
	end
	return list[(at - 1 + by) % #list + 1]
end

-- ⌘1…8 are the tabs by place, ⌘9 the last.
function M.at(list: { string }, n: number): string?
	return if n == 9 then list[#list] else list[n]
end

function M.touch(recent: { string }, id: string, cap: number?): { string }
	local out = { id }
	for _, k in recent do
		if k ~= id and #out < (cap or 64) then
			table.insert(out, k)
		end
	end
	return out
end

-- A stack of closed tabs, the newest last, `cap` at most.
function M.push<T>(stack: { T }, entry: T, cap: number): { T }
	local out = table.clone(stack)
	table.insert(out, entry)
	while #out > cap do
		table.remove(out, 1)
	end
	return out
end

-- The tabs not shown, those that need you first, then as they stand.
function M.by_urgency(list: { string }, rank: (id: string) -> number): { string }
	local at: { [string]: number } = {}
	for i, id in list do
		at[id] = i
	end
	local out = table.clone(list)
	table.sort(out, function(a, b): boolean
		local x, y = rank(a), rank(b)
		return if x == y then at[a] < at[b] else x < y
	end)
	return out
end

return M
