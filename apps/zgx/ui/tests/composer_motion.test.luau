local Layout = require("@ds/composer_layout")
local Motion = require("@ds/composer_motion")

local function geometry(height: number, header: number?): Layout.Geometry
	return Layout.calculate {
		width = 680,
		sample = { unwrapped_width = 40, wrapped_height = height, line_height = 20 },
		header_height = header or 0,
		header_gap = 8,
		open = false,
		headed = (header or 0) > 0,
	}
end

test("composer transition: every frame between two sizes is a valid box", function()
	local small, tall = geometry(20), geometry(500, 90)
	for _, pair in { { small, tall }, { tall, small } } do
		local from, to = pair[1], pair[2]
		local prev = Motion.frame(from, to, 0)
		for i = 0, 100 do
			local g = Motion.frame(from, to, i / 100)
			expect(g.header_height <= g.text.top + 0.001).to_be(true)
			expect(g.text.height >= 20).to_be(true)
			-- The words stay clear of the bar under them.
			expect(g.text.top + g.text.height + 8 + 28 + Layout.INSET <= g.height - Layout.BORDER * 2 + 0.001).to_be(true)
			expect(math.abs(g.text.top - prev.text.top) < 2).to_be(true)
			expect(math.abs(g.height - prev.height) < 5).to_be(true)
			prev = g
		end
		expect(Motion.frame(from, to, 1)).to_equal(to)
	end
end)

test("composer transition: interrupted, it starts from what was shown", function()
	local shown = Motion.frame(geometry(20), geometry(500, 90), 0.3)
	local g = Motion.frame(shown, geometry(100, 30), 0)
	expect(g.height).to_be(shown.height)
	expect(g.header_height).to_be(shown.header_height)
	expect(g.text).to_equal(shown.text)
end)

test("composer transition: changes above the cap do not change the visual destination", function()
	local a, b = geometry(500), geometry(900)
	expect(a.natural_height == b.natural_height).to_be(false)
	expect(Motion.same_destination(a, b)).to_be(true)
	expect(Motion.same_destination(a, geometry(100))).to_be(false)
	expect(Motion.same_destination(a, geometry(500, 30))).to_be(false)
end)

test("composer transition: the editor holds the room it is growing into", function()
	local three, six, capped = geometry(60), geometry(120), geometry(500)
	local function pending(h: number): Layout.Sample
		return { unwrapped_width = 40, wrapped_height = h, line_height = 20 }
	end
	expect(Motion.editor_height(three, three, pending(60))).to_be(60)
	expect(Motion.editor_height(capped, capped, pending(500))).to_be(Layout.TEXT_MAX_VIEWPORT)
	expect(Motion.editor_height(Motion.frame(three, six, 0.25), six, pending(120))).to_be(120)
	local shrinking = Motion.frame(six, three, 0.25)
	expect(Motion.editor_height(shrinking, three, pending(60))).to_be(shrinking.text.height)
	expect(Motion.editor_height(three, three, pending(100))).to_be(100)
	expect(Motion.editor_height(three, three, nil)).to_be(60)
end)
