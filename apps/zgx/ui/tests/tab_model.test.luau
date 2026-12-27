local model = require("../ds/tab_model")
local list = require("../screens/shell/tab_list")

local function said(t: { string }): string
	return table.concat(t, ",")
end
local function fit(o: any): (string, string)
	o.least = o.least or function(): number
		return 120
	end
	o.more = 80
	local shown, hidden = model.fit(o)
	return said(shown), said(hidden)
end

test("tabs that fit are all shown; what doesn't goes from the right, never the active one", function()
	local all = { "a", "b", "c", "d", "e" }
	local shown, hidden = fit { list = all, active = "a", room = 5 * 124 }
	expect(shown).to_be("a,b,c,d,e")
	expect(hidden).to_be("")
	shown, hidden = fit { list = all, active = "a", room = 500 }
	expect(shown).to_be("a,b,c")
	expect(hidden).to_be("d,e")
	shown, hidden = fit { list = all, active = "e", room = 500 }
	expect(shown).to_be("a,b,e")
	expect(hidden).to_be("c,d")
	shown = fit { list = all, active = "c", room = 60 }
	expect(shown).to_be("c")
	expect((fit { list = all, active = "a", room = 0 })).to_be("a,b,c,d,e")
end)

test("a hidden tab opened takes the place of the one used longest ago, and stays as others are opened", function()
	local all = { "a", "b", "c", "d", "e" }
	local shown, hidden = fit { list = all, active = "e", room = 500, shown = { "a", "b", "c" }, recent = { "e", "a", "c", "b" } }
	expect(shown).to_be("a,c,e")
	expect(hidden).to_be("b,d")
	shown = fit { list = all, active = "a", room = 500, shown = { "a", "c", "e" }, recent = { "a", "e", "c", "b" } }
	expect(shown).to_be("a,c,e")
	shown = fit { list = all, active = "a", room = 5 * 124, shown = { "a", "c", "e" } }
	expect(shown).to_be("a,b,c,d,e")
end)

test("a drop on a strip that hides some goes beside the tab it was dropped by", function()
	expect(said(model.moved({ "a", "b", "c", "d" }, "d", "a", "c"))).to_be("a,d,b,c")
	expect(said(model.moved({ "a", "b", "c", "d" }, "c", nil, "a"))).to_be("c,a,b,d")
	expect(said(model.moved({ "a", "b" }, "x", "a", nil))).to_be("a,b")
end)

test("closing goes right, else left; stepping goes round; ⌘9 is the last", function()
	local all = { "a", "b", "c" }
	expect(model.neighbour(all, "b", { "b" })).to_be("c")
	expect(model.neighbour(all, "c", { "c" })).to_be("b")
	expect(model.neighbour(all, "b", { "b", "c" })).to_be("a")
	expect(model.neighbour({ "a" }, "a", { "a" })).to_be_nil()
	expect(model.step(all, "c", 1)).to_be("a")
	expect(model.step(all, "a", -1)).to_be("c")
	expect(model.step({}, nil, 1)).to_be_nil()
	expect(model.at(all, 2)).to_be("b")
	expect(model.at(all, 9)).to_be("c")
	expect(model.at(all, 5)).to_be_nil()
end)

test("a stack of closed tabs keeps the newest", function()
	local stack: { any } = {}
	for i = 1, 5 do
		stack = model.push(stack, `{i}`, 3)
	end
	expect(said(stack)).to_be("3,4,5")
end)

local function row(...: string): list.Node
	local kids = {}
	for _, id in { ... } do
		table.insert(kids, list.leaf(id))
	end
	return { kind = "row", children = kids }
end
local function keys(of: { list.Node }): string
	local out = {}
	for _, t in of do
		table.insert(out, `{table.concat(list.leaves(t), "+")}{if list.is_preview(t) then "?" else ""}`)
	end
	return said(out)
end
local function yes(): boolean
	return true
end

test("a chat opened takes the preview's place at the end; kept, it stays", function()
	local tabs = list.opened({}, "a")
	expect(keys(tabs)).to_be("a?")
	tabs = list.opened(tabs, "b")
	expect(keys(tabs)).to_be("b?")
	tabs = list.kept(tabs, "b")
	tabs = list.opened(tabs, "c")
	expect(keys(tabs)).to_be("b,c?")
	expect(list.opened(tabs, "b")).to_be(tabs)
	expect(keys(list.opened(tabs, "d", true))).to_be("b,c?,d")
	expect(keys(list.one_preview({ list.leaf("a"), list.leaf("b"), row("c", "d") }, "a"))).to_be("a?,c+d")
end)

test("pinned tabs stand first and the preview last; a split is pinned when each side is", function()
	local tabs = { list.leaf("p"), list.keyed(list.leaf("a"), "a"), list.keyed(list.leaf("b"), "b"), row("c", "d") }
	expect(keys(list.ordered(tabs, function(id: string): boolean
		return id == "b" or id == "c"
	end))).to_be("b,a,c+d,p?")
	expect(keys(list.ordered(tabs, function(id: string): boolean
		return id == "c" or id == "d"
	end))).to_be("c+d,a,b,p?")
end)

test("closed tabs come back where they were, a split whole", function()
	local tabs = { list.keyed(list.leaf("a"), "a"), list.keyed(row("b", "c"), "b"), list.keyed(list.leaf("d"), "d") }
	local left, gone = list.closed(tabs, { "a", "b" }, function(key: string): string
		return if key == "b" then "c" else key
	end)
	expect(keys(left)).to_be("d")
	local back, show = list.reopened(left, table.remove(gone) :: list.Closed, yes)
	expect(keys(back)).to_be("a,d")
	expect(show).to_be("a")
	back, show = list.reopened(back, table.remove(gone) :: list.Closed, yes)
	expect(keys(back)).to_be("a,b+c,d")
	expect(show).to_be("c")
end)

test("a chat gone, or open in another tab, stays out of what comes back", function()
	local was = { tree = list.keyed(row("b", "c"), "b"), at = 1, key = "b", focus = "b" }
	local back, show = list.reopened({ list.keyed(list.leaf("c"), "c") }, was, yes)
	expect(keys(back)).to_be("b,c")
	expect(show).to_be("b")
	back, show = list.reopened({}, was, function(id: string): boolean
		return id == "c"
	end)
	expect(keys(back)).to_be("c")
	expect(show).to_be("c")
	back, show = list.reopened({}, was, function(): boolean
		return false
	end)
	expect(#back).to_be(0)
	expect(show).to_be_nil()
end)

test("a split's side closed comes back beside the others, or on its own once the split is gone", function()
	local whole = list.keyed(row("a", "b", "c"), "a")
	local was = { tree = whole, at = 1, key = "a", focus = "b", side = "b" }
	local left = { list.keyed(list.without(whole, "b") :: list.Node, "a") }
	local back, show = list.reopened(left, was, yes)
	expect(keys(back)).to_be("a+b+c")
	expect(show).to_be("b")
	back, show = list.reopened({}, was, yes)
	expect(keys(back)).to_be("b")
	expect(show).to_be("b")
end)

test("a chat that's gone takes its tab, and leaves a split its other sides", function()
	local tabs = { list.leaf("a"), row("b", "c"), row("d", "e") }
	local function gone(id: string): boolean
		return id == "a" or id == "c" or id == "d" or id == "e"
	end
	local left = list.pruned(tabs, gone)
	expect(keys(left)).to_be("b")
	expect(list.key_of(left[1])).to_be(list.key_of(tabs[2]))
	expect(list.pruned(left, gone)).to_be(left)
end)
