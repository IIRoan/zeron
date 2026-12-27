--!strict
-- The open chats as plain lists of trees: each a tab, a chat alone (a leaf) or a split of them (a row or a column). No interface here,
-- so it's tested on its own; screens/shell/split keeps the list. A chat alone is the preview tab, which the next chat opened
-- replaces, until it's `kept`.

local M = {}

export type Node = { kind: string, id: string?, children: { Node }?, shares: { number }?, key: string?, kept: boolean? }
-- A tab closed, whole, where it stood, `focus` the chat it showed; with `side`, that side of the split `key` was.
export type Closed = { tree: Node, at: number, key: string, focus: string, side: string? }

local function leaf(id: string): Node
	return { kind = "leaf", id = id }
end

local function leaves(node: Node?, out: { string }?): { string }
	local list = out or {}
	if not node then
		return list
	end
	if node.kind == "leaf" then
		table.insert(list, node.id :: string)
	else
		for _, c in node.children or {} do
			leaves(c, list)
		end
	end
	return list
end

local function normalize(node: Node?): Node?
	if not node then
		return nil
	end
	if node.kind == "leaf" then
		return node
	end
	local kids: { Node } = {}
	for _, c in node.children or {} do
		local n = normalize(c)
		if n then
			if n.kind == node.kind then
				for _, g in n.children or {} do
					table.insert(kids, g)
				end
			else
				table.insert(kids, n)
			end
		end
	end
	if #kids == 0 then
		return nil
	elseif #kids == 1 then
		return kids[1]
	end
	local shares = node.shares
	return { kind = node.kind, children = kids, shares = if shares and #shares == #kids then shares else nil }
end

local function without(node: Node?, id: string): Node?
	if not node then
		return nil
	end
	if node.kind == "leaf" then
		return if node.id == id then nil else node
	end
	local kids: { Node } = {}
	for _, c in node.children or {} do
		local n = without(c, id)
		if n then
			table.insert(kids, n)
		end
	end
	return normalize({ kind = node.kind, children = kids, shares = node.shares })
end

local function insert(node: Node, target: string, id: string, side: string): Node?
	local want = if side == "left" or side == "right" then "row" else "col"
	local before = side == "left" or side == "top"
	local function walk(n: Node): Node
		if n.kind == "leaf" then
			if n.id == target then
				return { kind = want, children = if before then { leaf(id), n } else { n, leaf(id) } }
			end
			return n
		end
		if n.kind == want then
			for i, c in n.children or {} do
				if c.kind == "leaf" and c.id == target then
					local kids = table.clone(n.children :: { Node })
					table.insert(kids, if before then i else i + 1, leaf(id))
					return { kind = n.kind, children = kids }
				end
			end
		end
		local kids: { Node } = {}
		for _, c in n.children or {} do
			table.insert(kids, walk(c))
		end
		return { kind = n.kind, children = kids, shares = n.shares }
	end
	return normalize(walk(node))
end

local function key_of(t: Node): string
	return t.key or leaves(t)[1] or ""
end

local function holds(t: Node, id: string): boolean
	return table.find(leaves(t), id) ~= nil
end

local function tab_with_key(list: { Node }, key: string?): Node?
	for _, t in list do
		if key_of(t) == key then
			return t
		end
	end
	return nil
end

local function fresh_key(first: string, list: { Node }): string
	local key, n = first, 1
	while tab_with_key(list, key) do
		n += 1
		key = `{first}~{n}`
	end
	return key
end

local function keyed(tree: Node, key: string): Node
	local out = table.clone(tree)
	out.key = key
	-- (What a split leaves is a tab of its own, never the preview.)
	out.kept = if tree.kind == "leaf" then true else nil
	return out
end

local function taken_out(list: { Node }, id: string, except: string?): { Node }
	local out: { Node } = {}
	for _, t in list do
		local key = key_of(t)
		if key == except or not holds(t, id) then
			table.insert(out, t)
		else
			local rest = without(t, id)
			if rest then
				table.insert(out, keyed(rest, key))
			end
		end
	end
	return out
end


M.leaf, M.leaves, M.normalize, M.without, M.insert = leaf, leaves, normalize, without, insert
M.key_of, M.holds, M.with_key, M.fresh_key, M.keyed, M.taken_out = key_of, holds, tab_with_key, fresh_key, keyed, taken_out

function M.is_preview(t: Node): boolean
	return t.kind == "leaf" and not t.kept
end

function M.with_chat(list: { Node }, id: string): Node?
	for _, t in list do
		if holds(t, id) then
			return t
		end
	end
	return nil
end

-- The list as `id` is opened: its tab as it is, else a new one at the end in the preview's place.
function M.opened(list: { Node }, id: string, kept: boolean?): { Node }
	if M.with_chat(list, id) then
		return list
	end
	local out: { Node } = {}
	for _, t in list do
		if kept or not M.is_preview(t) then
			table.insert(out, t)
		end
	end
	local tab = leaf(id)
	tab.key = fresh_key(id, out)
	tab.kept = if kept then true else nil
	table.insert(out, tab)
	return out
end

function M.kept(list: { Node }, key: string): { Node }
	local t = tab_with_key(list, key)
	if not t or not M.is_preview(t) then
		return list
	end
	local out = table.clone(list)
	local tab = table.clone(t)
	tab.key, tab.kept = key, true
	out[table.find(list, t) :: number] = tab
	return out
end

-- At most one preview: the one showing `focused`, else the last.
function M.one_preview(list: { Node }, focused: string?): { Node }
	local keep: Node? = nil
	local n = 0
	for _, t in list do
		if M.is_preview(t) then
			n += 1
			if not (keep and focused and holds(keep, focused)) then
				keep = t
			end
		end
	end
	if n <= 1 then
		return list
	end
	local out: { Node } = {}
	for _, t in list do
		if not M.is_preview(t) or t == keep then
			table.insert(out, t)
		end
	end
	return out
end

-- Without the chats that are gone: a split keeps its other sides, a tab left with none goes.
function M.pruned(list: { Node }, gone: (id: string) -> boolean): { Node }
	local out: { Node } = {}
	local changed = false
	for _, t in list do
		local rest: Node? = t
		for _, id in leaves(t) do
			if gone(id) then
				rest = without(rest, id)
				changed = true
			end
		end
		if rest then
			table.insert(out, if rest == t then t else keyed(rest, key_of(t)))
		end
	end
	return if changed then out else list
end

-- As the strip has them: pinned first, the preview last.
function M.ordered(list: { Node }, pinned: (id: string) -> boolean): { Node }
	local first: { Node }, rest: { Node }, last: { Node } = {}, {}, {}
	for _, t in list do
		table.insert(if M.is_pinned(t, pinned) then first elseif M.is_preview(t) then last else rest, t)
	end
	for _, part in { rest, last } do
		table.move(part, 1, #part, #first + 1, first)
	end
	return first
end

function M.is_pinned(t: Node, pinned: (id: string) -> boolean): boolean
	local ids = leaves(t)
	for _, id in ids do
		if not pinned(id) then
			return false
		end
	end
	return #ids > 0
end

-- The list without the tabs `keys`, and those closed: the leftmost last, so they come back in place one by one.
function M.closed(list: { Node }, keys: { string }, focus: (key: string) -> string): ({ Node }, { Closed })
	local out: { Node }, gone: { Closed } = {}, {}
	for i, t in list do
		local key = key_of(t)
		if table.find(keys, key) then
			table.insert(gone, 1, { tree = t, at = i, key = key, focus = focus(key) })
		else
			table.insert(out, t)
		end
	end
	return out, gone
end

-- What was closed, back where it was, and the chat to show. A chat open elsewhere by now, or gone, stays out of it.
function M.reopened(list: { Node }, was: Closed, exists: (id: string) -> boolean): ({ Node }, string?)
	local tree: Node? = was.tree
	local here = if was.side then tab_with_key(list, was.key) else nil
	for _, id in leaves(was.tree) do
		local there = M.with_chat(list, id)
		if not exists(id) or (there and there ~= here) then
			tree = without(tree, id)
		end
	end
	if not tree then
		return list, if M.with_chat(list, was.focus) then was.focus else nil
	end
	-- (The split changed since: its side comes back beside what's there.)
	if here then
		for _, id in leaves(here) do
			if tree and not holds(tree, id) then
				tree = insert(tree, leaves(tree)[1], id, "right")
			end
		end
	end
	local ids = leaves(tree)
	local back = was.side or was.focus
	local show = if table.find(ids, back) then back else ids[1]
	local out = table.clone(list)
	if here then
		out[table.find(list, here) :: number] = keyed(tree :: Node, was.key)
	else
		if was.side and holds(tree :: Node, was.side) then
			tree = leaf(was.side)
		end
		table.insert(out, math.clamp(was.at, 1, #out + 1), keyed(tree :: Node, fresh_key(was.key, out)))
	end
	return out, show
end

return M
