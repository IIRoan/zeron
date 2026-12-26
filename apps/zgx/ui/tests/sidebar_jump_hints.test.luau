local SIDE = "#shell-sidebar"

local mac = false

local function open(): any
	local app = mount("shell_fixture.luau")
	app:resize(1200, 900)
	app:frames(30)
	mac = app:has(`{SIDE} >> "⌘N"`)
	expect(mac or app:has(`{SIDE} >> "Ctrl+N"`)).to_be(true)
	return app
end

local function keys(n: number): string
	return if mac then `⌘{n}` else `Ctrl+{n}`
end

local function wears(app: any, title: string): string
	local row = app:tree(`{SIDE} >> role:button "{title}"`)
	for n = 1, 9 do
		if row:find(`"{keys(n)}" `, 1, true) then
			return keys(n)
		end
	end
	return ""
end

local function hold(app: any, on: boolean)
	app:set_state("shell_jump_hints", on)
end

test("⌘ held alone says on a chat's row which key goes to its tab; a chat with no tab says nothing", function()
	local app = open()
	expect(wears(app, "Fix the build")).to_be("")
	app:set_state("inset_split_trees", {
		{ kind = "leaf", id = "b1", kept = true },
		{ kind = "row", children = { { kind = "leaf", id = "a1" }, { kind = "leaf", id = "a2" } } },
	})
	hold(app, true)
	app:frames(4)
	expect(wears(app, "Ship the release")).to_be(keys(1))
	expect(wears(app, "Fix the build")).to_be(keys(2))
	expect(wears(app, "Write the docs")).to_be(keys(2))
	expect(wears(app, "Tidy the tests")).to_be("")
	hold(app, false)
	app:frames(2)
	expect(wears(app, "Fix the build")).to_be("")
	expect(app:has(".jump-hint")).to_be(false)
end)

local function box(app: any, sel: string): (number, number, number, number)
	local line = app:tree(sel):match("[^\n]+") or ""
	local x, y, w, h = line:match(" (%-?[%d.]+),(%-?[%d.]+) ([%d.]+)x([%d.]+)")
	assert(x, `no box for {sel}:\n{app:tree(sel)}`)
	return tonumber(x) :: number, tonumber(y) :: number, tonumber(w) :: number, tonumber(h) :: number
end

test("a jump's keys take the corner's width, the pill beside it never under them", function()
	local app = open()
	app:set_state("inset_split_trees", { { kind = "leaf", id = "a1", kept = true } })
	app:command("subagents_3")
	app:frames(30)
	local row = `{SIDE} >> role:button "Fix the build"`
	local pill = `{row} >> "3 subagents running"`
	expect(app:has(pill)).to_be(true)
	for _, width in { 0, 242 } do
		if width > 0 then
			app:set_state("shell_sidebar_width", width)
			app:frames(40)
		end
		hold(app, true)
		app:frames(4)
		expect(wears(app, "Fix the build")).to_be(keys(1))
		local hx, _, hw = box(app, `{row} >> "{keys(1)}"`)
		local px, _, pw = box(app, pill)
		local rx, _, rw = box(app, row)
		expect(`{width}: pill ends {px + pw}, keys start {hx}`).to_be(`{width}: pill ends {px + pw}, keys start {math.max(hx, px + pw)}`)
		expect(hx + hw <= rx + rw).to_be(true)
		hold(app, false)
		app:frames(4)
	end
end)
