local function box(app: any, id: string): (number, number, number, number)
	for line in app:tree(`#{id}`):gmatch("[^\n]+") do
		if line:find(`#{id}`, 1, true) then
			local x, y, w, h = line:match(" (%-?[%d.]+),(%-?[%d.]+) ([%d.]+)x([%d.]+)")
			if x then
				return tonumber(x) :: number, tonumber(y) :: number, tonumber(w) :: number, tonumber(h) :: number
			end
		end
	end
	error(`no #{id} in the tree:\n{app:tree()}`)
end

local function open(): any
	local app = mount("pane_fixture.luau")
	app:resize(700, 500)
	app:frames(20)
	expect(app:error()).to_be_nil()
	return app
end

test("pane: a 36 toolbar over 28 rows, 4 in from the pane's edges", function()
	local app = open()
	local rx, ry = box(app, "pane-room")
	local x, y, w, h = box(app, "pane-row")
	expect(h).to_be(28)
	expect(x - rx).to_be(4)
	expect(w).to_be(400 - 8)
	expect(y - ry).to_be(36 + 4)
	expect(app:has('~"Services toolbar"')).to_be(true)
end)

test("pane: a state takes the body's place, its action works, and the body comes back", function()
	local app = open()
	app:click('"Empty"')
	app:frames(30)
	expect(app:has("#pane-row")).to_be(false)
	expect(app:has('~"No files here"')).to_be(true)
	expect(app:has('~"Services toolbar"')).to_be(true)
	app:click('"Set up"')
	app:frames(5)
	expect(app:has('~"set up"')).to_be(true)
	app:click('"Error"')
	app:frames(30)
	expect(app:has('~"ERR_REFUSED"')).to_be(true)
	app:click('"Loading"')
	app:frames(30)
	expect(app:has('~"Loading rows"')).to_be(true)
	app:click('"Rows"')
	app:frames(30)
	expect(app:has("#pane-row")).to_be(true)
	expect(app:has('~"Loading rows"')).to_be(false)
	expect(app:error()).to_be_nil()
end)
