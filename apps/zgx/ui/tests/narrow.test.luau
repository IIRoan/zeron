local function rect(app: any, target: string): { x: number, y: number, w: number, h: number }
	local x, y, w, h = (app:tree(target):match("[^\n]+") :: string):match(" (%-?[%d%.]+),(%-?[%d%.]+) ([%d%.]+)x([%d%.]+)")
	return { x = tonumber(x) :: number, y = tonumber(y) :: number, w = tonumber(w) :: number, h = tonumber(h) :: number }
end
-- The names under the slider; the one that's chosen stands above it too.
local function names(app: any): string
	local out = {}
	for _, l in { "Low", "Medium", "High", "Extra high", "Max", "Ultra", "Persistent" } do
		if app:count(`"{l}"`) > (if l == "High" then 1 else 0) then
			table.insert(out, l)
		end
	end
	return table.concat(out, ",")
end
local function mounted(): any
	local app = mount("narrow_fixture.luau")
	app:resize(900, 300)
	app:frames(40)
	return app
end

test("in a narrow strip the button after the tabs keeps its own place", function()
	local app = mounted()
	for _, w in { 700, 420, 360, 300, 260 } do
		app:set_state("test_narrow_w", w)
		app:frames(40)
		local add, owner, max = rect(app, "#add"), rect(app, "#owner"), rect(app, "#maximise")
		expect(`{w}: {add.x + add.w <= owner.x} {add.x + add.w <= max.x} {max.x + max.w <= w}`).to_be(`{w}: true true true`)
	end
	expect(app:error()).to_be_nil()
end)

test("levels' names are whole: all of them where they fit, the two ends where they don't", function()
	local app = mounted()
	expect(names(app)).to_be("Low,Persistent")
	app:set_state("test_narrow_levels", { "Low", "Medium", "High" })
	app:frames(20)
	expect(names(app)).to_be("Low,Medium,High")
	expect(app:error()).to_be_nil()
end)
