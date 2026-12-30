-- Find in Files' replace (the Linux workbench's screens/files_replace).
local Replace = require("../../plugins-fork/linux-workbench/screens/files_replace")

local function hit(path: string, line: number, text: string, ...: { number }): any
	local ranges = {}
	for _, r in { ... } do
		table.insert(ranges, { from = r[1], to = r[2] })
	end
	return { path = path, line = line, text = text, ranges = ranges }
end

local function settled(value: any): any
	return { await = function() return value end }
end

test("replace: every match on a line, past its indentation, keeping the lines' ends", function()
	local text = "limit = 1\r\n\tif limit then limit() end\r\n"
	local out, n = Replace.apply(text, { hit("a", 1, "limit = 1\r", { 0, 5 }), hit("a", 2, "if limit then limit() end", { 3, 8 }, { 14, 19 }) }, "max", false)
	expect(out).to_be("max = 1\r\n\tif max then max() end\r\n")
	expect(n).to_be(3)
end)

test("replace: a line that changed since it was found stops the whole file", function()
	local out = Replace.apply("one\ntwo\n", { hit("a", 1, "one", { 0, 3 }), hit("a", 2, "tow", { 0, 3 }) }, "x", false)
	expect(out).to_be_nil()
	expect((Replace.apply("one\n", { hit("a", 9, "one", { 0, 3 }) }, "x", false))).to_be_nil()
end)

test("replace: keep case follows what it replaces; an empty one deletes", function()
	expect(Replace.cased("limit", "rate", true)).to_be("rate")
	expect(Replace.cased("Limit", "rate", true)).to_be("Rate")
	expect(Replace.cased("LIMIT", "rate", true)).to_be("RATE")
	expect(Replace.cased("LIMIT", "rate", false)).to_be("rate")
	expect((Replace.apply("a limit b", { hit("a", 1, "a limit b", { 2, 8 }) }, "", true))).to_be("a b")
end)

test("replace: files with unsaved edits are left alone, and one undo puts the rest back", function()
	local disk: { [string]: { text: string, rev: number } } = { a = { text = "x = 1", rev = 1 }, b = { text = "x = 2", rev = 1 } }
	local api = {
		read = function(_, path: string)
			return settled({ text = disk[path].text, hash = tostring(disk[path].rev), checkout = "c" })
		end,
		write = function(_, r: any)
			local f = disk[r.path]
			if tostring(f.rev) ~= r.hash then
				return settled({ status = "conflict" })
			end
			f.text, f.rev = r.text, f.rev + 1
			return settled({ status = "written", hash = tostring(f.rev) })
		end,
	}
	local edits: { [string]: boolean } = { b = true }
	local function edited(path: string): boolean
		return edits[path] == true
	end
	local done = Replace.run(api, {}, { hit("a", 1, "x = 1", { 0, 1 }), hit("b", 1, "x = 2", { 0, 1 }) }, "y", false, edited)
	expect(disk.a.text).to_be("y = 1")
	expect(disk.b.text).to_be("x = 2")
	expect(done.matches).to_be(1)
	expect(table.concat(done.skipped, ",")).to_be("b")
	expect(#Replace.undo(api, {}, done.written, edited)).to_be(0)
	expect(disk.a.text).to_be("x = 1")
	-- Changed again since: the undo leaves it, and says so.
	expect(table.concat(Replace.undo(api, {}, done.written, edited), ",")).to_be("a")
end)

test("replace: an edit made while a file is being read prevents a write", function()
	local dirty, wrote = false, false
	local api = {
		read = function()
			return { await = function()
				dirty = true
				return { text = "one", hash = "1" }
			end }
		end,
		write = function()
			wrote = true
			return settled({ status = "written", hash = "2" })
		end,
	}
	local done = Replace.run(api, {}, { hit("a", 1, "one", { 0, 3 }) }, "two", false, function() return dirty end)
	expect(wrote).to_be(false)
	expect(table.concat(done.skipped, ",")).to_be("a")
end)

test("replace: a match that starts in the indentation, or a line cut short, leaves the file as it is", function()
	-- (The engine answers `    foo` as the text after the indentation, from its start.)
	local inside = hit("a", 1, "foo", { 0, 3 })
	inside.column = 1
	expect((Replace.apply("    foo\n", { inside }, "    bar", false))).to_be_nil()
	inside.column = 5
	expect((Replace.apply("    foo\n", { inside }, "bar", false))).to_be("    bar\n")
	local line = `foo {string.rep("x", 505)} foo and foo`
	local cut = string.sub(line, 1, 512)
	expect((Replace.apply(line, { hit("a", 1, cut, { 0, 3 }) }, "bar", false))).to_be_nil()
	expect((Replace.apply("foo  ", { hit("a", 1, "foo", { 0, 3 }) }, "bar", false))).to_be_nil()
	local api = {
		read = function()
			return settled({ text = line, hash = "1", checkout = "c" })
		end,
		write = function()
			error("written")
		end,
	}
	local done = Replace.run(api, {}, { hit("long.js", 1, cut, { 0, 3 }) }, "bar", false, function()
		return false
	end)
	expect(table.concat(done.skipped, ",")).to_be("long.js")
end)

test("replace: a changed indentation leaves an ambiguous match alone", function()
	-- A search for "  foo" in "    foo" loses the spaces in its preview.
	-- The file was dedented after the search and no longer matches.
	local found = hit("a", 1, "foo", { 0, 3 })
	found.column = 3
	expect((Replace.apply("foo\n", { found }, "bar", false))).to_be_nil()
	-- A hit made entirely of spaces loses both ends of its range.
	local spaces = hit("a", 1, "foo", { 0, 0 })
	spaces.column = 1
	expect((Replace.apply("foo\n", { spaces }, "bar", false))).to_be_nil()
end)

test("replace: pending saves and later edits in the original folder protect a batch and its undo", function()
	local w = { dirty = {}, saving = { a = true }, drafts = { peek = function() return {} end } }
	local edited = Replace.edited_in(w)
	local writes = 0
	local api = {
		read = function() return settled({ text = "one", hash = "1" }) end,
		write = function()
			writes += 1
			return settled({ status = "written", hash = "2" })
		end,
	}
	local hits = { hit("a", 1, "one", { 0, 3 }), hit("b", 1, "one", { 0, 3 }) }
	local done = Replace.run(api, {}, hits, "two", false, edited)
	expect(table.concat(done.skipped, ",")).to_be("a")
	w.dirty.b = true
	expect(table.concat(Replace.undo(api, {}, done.written, edited), ",")).to_be("b")
	expect(writes).to_be(1)
end)
