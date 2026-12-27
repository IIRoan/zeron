-- Which level of tabs has the keys (screens/shell/levels).
local function asked_late(press: boolean): any
	local app = mount("levels_fixture.luau")
	app:resize(400, 300)
	app:frames(5)
	app:command("take_dock")
	app:frames(20)
	if press then
		app:click("#elsewhere")
	end
	app:set_state("test_dock_shown", true)
	app:frames(20)
	return app:state("test_dock_asked")
end

test("a level asked for before it's there takes the keys once it is", function()
	expect(asked_late(false)).to_be(1)
end)

test("not once something else was pressed meanwhile", function()
	expect(asked_late(true)).to_be(0)
end)
