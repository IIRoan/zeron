local Diff = require("@ds/line_diff")

local function lines(text: string): { string }
	return string.split(text, "")
end
-- The hunks applied to the old lines are the new ones.
local function applied(old: { string }, new: { string }): string
	local out, at = {}, 1
	for _, h in Diff.hunks(old, new) do
		for i = at, h.old - 1 do
			table.insert(out, old[i])
		end
		expect(#out + 1).to_be(h.new)
		for i = h.new, h.new + h.news - 1 do
			table.insert(out, new[i])
		end
		at = h.old + h.olds
	end
	for i = at, #old do
		table.insert(out, old[i])
	end
	return table.concat(out)
end

test("line diff: its changes make the one text of the other, whatever they are", function()
	for _, pair in { { "abcabba", "cbabac" }, { "abc", "abc" }, { "", "abc" }, { "abc", "" }, { "abcdef", "abXdefY" }, { "aaaa", "aa" }, { "xaxbxc", "abc" } } do
		expect(applied(lines(pair[1]), lines(pair[2]))).to_be(pair[2])
	end
	local seed = 7
	local function roll(n: number): number
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed // 65536 % n
	end
	for _ = 1, 200 do
		local a, b = {}, {}
		for _ = 1, roll(14) do
			table.insert(a, string.char(97 + roll(3)))
		end
		for _ = 1, roll(14) do
			table.insert(b, string.char(97 + roll(3)))
		end
		expect(applied(a, b)).to_be(table.concat(b))
	end
end)

test("line diff: lines put in are added, lines in others' place modified", function()
	local old, new = Diff.split("one\ntwo\nthree\n"), Diff.split("one\r\n2\r\nthree\r\nfour\r\n")
	expect(Diff.marks(Diff.hunks(old, new))).to_equal({ [2] = "modified", [4] = "added" })
	expect(Diff.patch(old, new, Diff.hunks(old, new))).to_equal({ "@@ -1,3 +1,4 @@", " one", "-two", "+2", " three", "+four" })
end)
