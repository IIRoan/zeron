--!strict
-- What lines changed between two texts: the editor's marks beside changed lines, and Compare's diff.
local M = {}

export type Hunk = { old: number, olds: number, new: number, news: number }

-- ponytail: past this many lines apart the middle is one change, not matched line by line.
local MOST = 400

function M.split(text: string): { string }
	local out = string.split(text, "\n")
	for i, line in out do
		if string.byte(line, #line) == 13 then
			out[i] = string.sub(line, 1, -2)
		end
	end
	-- (A last newline ends the last line, it starts none.)
	if out[#out] == "" then
		table.remove(out)
	end
	return out
end

-- (Myers' shortest edit, between what the two share at either end.)
function M.hunks(old: { string }, new: { string }): { Hunk }
	local head = 0
	local least = math.min(#old, #new)
	while head < least and old[head + 1] == new[head + 1] do
		head += 1
	end
	local tail = 0
	while tail < least - head and old[#old - tail] == new[#new - tail] do
		tail += 1
	end
	local n, m = #old - head - tail, #new - head - tail
	if n == 0 and m == 0 then
		return {}
	elseif n == 0 or m == 0 then
		return { { old = head + 1, olds = n, new = head + 1, news = m } }
	end
	local v: { [number]: number } = { [1] = 0 }
	local trace: { { [number]: number } } = {}
	local found: number? = nil
	for d = 0, math.min(n + m, MOST) do
		table.insert(trace, table.clone(v))
		for k = -d, d, 2 do
			local x = if k == -d or (k ~= d and (v[k - 1] or -1) < (v[k + 1] or -1)) then v[k + 1] or 0 else (v[k - 1] or 0) + 1
			local y = x - k
			while x < n and y < m and old[head + x + 1] == new[head + y + 1] do
				x += 1
				y += 1
			end
			v[k] = x
			if x >= n and y >= m then
				found = d
				break
			end
		end
		if found then
			break
		end
	end
	if not found then
		return { { old = head + 1, olds = n, new = head + 1, news = m } }
	end
	-- Back along it: each step takes a line away or adds one; those with no
	-- shared line between them are one change.
	local out: { Hunk } = {}
	local x, y = n, m
	for d = found, 1, -1 do
		local was = trace[d + 1]
		local k = x - y
		local down = k == -d or (k ~= d and (was[k - 1] or -1) < (was[k + 1] or -1))
		local from_k = if down then k + 1 else k - 1
		local px = was[from_k] or 0
		local py = px - from_k
		local ex, ey = if down then px else px + 1, if down then py + 1 else py
		-- (The step ends at ex, ey; shared lines run from there on.)
		local last = out[#out]
		if last and last.old == head + ex + 1 and last.new == head + ey + 1 then
			last.old, last.new = head + px + 1, head + py + 1
			last.olds += ex - px
			last.news += ey - py
		else
			table.insert(out, { old = head + px + 1, olds = ex - px, new = head + py + 1, news = ey - py })
		end
		x, y = px, py
	end
	local ordered = {}
	for i = #out, 1, -1 do
		table.insert(ordered, out[i])
	end
	return ordered
end

-- The new text's lines, each "added" or "modified".
function M.marks(hunks: { Hunk }): { [number]: string }
	local out = {}
	for _, h in hunks do
		for i = h.new, h.new + h.news - 1 do
			out[i] = if h.olds == 0 then "added" else "modified"
		end
	end
	return out
end

-- As a patch's lines, `around` unchanged ones either side.
function M.patch(old: { string }, new: { string }, hunks: { Hunk }, around: number?): { string }
	local ctx = around or 3
	local out: { string } = {}
	local i = 1
	while i <= #hunks do
		local j = i
		while j < #hunks and hunks[j + 1].old - (hunks[j].old + hunks[j].olds) <= ctx * 2 do
			j += 1
		end
		local first, last = hunks[i], hunks[j]
		local before = math.min(ctx, first.old - 1)
		local after = math.min(ctx, #old - (last.old + last.olds - 1))
		local a, b = first.old - before, first.new - before
		local a_n, b_n = last.old + last.olds + after - a, last.new + last.news + after - b
		table.insert(out, `@@ -{a},{a_n} +{b},{b_n} @@`)
		local at = a
		for k = i, j do
			local h = hunks[k]
			while at < h.old do
				table.insert(out, " " .. old[at])
				at += 1
			end
			for q = 0, h.olds - 1 do
				table.insert(out, "-" .. old[h.old + q])
			end
			for q = 0, h.news - 1 do
				table.insert(out, "+" .. new[h.new + q])
			end
			at = h.old + h.olds
		end
		while at < a + a_n do
			table.insert(out, " " .. old[at])
			at += 1
		end
		i = j + 1
	end
	return out
end

return M
