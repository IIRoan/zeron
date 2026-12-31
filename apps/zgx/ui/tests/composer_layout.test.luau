local Layout = require("@ds/composer_layout")

local function input(overrides: { [string]: any }?): Layout.Input
	local p = {
		width = 680,
		sample = { unwrapped_width = 0, wrapped_height = 20, line_height = 20 },
		header_height = 0,
		header_gap = 8,
		open = false,
		headed = false,
	} :: any
	for k, v in overrides or {} do
		p[k] = v
	end
	return p
end

test("composer geometry: docked it is one line over its bar, in a 4 inset", function()
	local g = Layout.calculate(input())
	expect(g.height).to_be(72)
	expect(g.text).to_equal({ top = 11, height = 20 })
	expect(Layout.measurement(680)).to_equal({ left = 11, width = 656 })
	expect(Layout.measurement(0)).to_equal({ left = 11, width = 0 })
end)

test("composer geometry: a new chat's is taller, with the same insets", function()
	local docked, home = Layout.calculate(input()), Layout.calculate(input({ open = true }))
	expect(home.height - docked.height).to_be(40)
	expect(home.text.top).to_be(docked.text.top)
	expect(home.text.height).to_be(60)
end)

test("composer geometry: it grows with its words, then they scroll", function()
	local p = input()
	p.sample = { unwrapped_width = 40, wrapped_height = 60, line_height = 20 }
	expect(Layout.calculate(p).height).to_be(112)
	p.sample.wrapped_height = 500
	local capped = Layout.calculate(p)
	expect(capped.text.height).to_be(Layout.TEXT_MAX_VIEWPORT)
	expect(capped.height).to_be(276)
	expect(capped.natural_height > capped.height).to_be(true)
	p.sample.wrapped_height = 700
	local more = Layout.calculate(p)
	expect(more.text).to_equal(capped.text)
	expect(Layout.same_target(more, capped)).to_be(true)
end)

test("composer geometry: strips and chips sit over the words, and only while they show", function()
	local p = input({ headed = true, header_height = 35 })
	local g = Layout.calculate(p)
	expect(g.text.top).to_be(43)
	expect(g.height).to_be(104)
	expect(g.text.height).to_be(20)
	p.header_gap = 16
	expect(Layout.calculate(p).height - g.height).to_be(8)
	expect(Layout.calculate(input({ header_height = 35 }))).to_equal(Layout.calculate(input()))
end)

test("composer geometry: no measurement yet reads as one line", function()
	local p = input()
	p.sample = nil
	expect(Layout.calculate(p).height).to_be(72)
	p.width = 0
	expect(Layout.calculate(p).width).to_be(0)
end)

test("composer geometry: calculation leaves inputs untouched", function()
	local p = input({ headed = true, header_height = 90 })
	table.freeze(p.sample :: any)
	table.freeze(p)
	local a = Layout.calculate(p)
	expect(Layout.calculate(p)).to_equal(a)
end)

test("composer geometry: a draft past the cap is estimated, and lays out as measured", function()
	expect(Layout.estimate("", 20)).to_be(nil)
	expect(Layout.estimate(string.rep("line\n", 9), 20)).to_be(nil)
	local est = Layout.estimate(string.rep("line\n", 5000), 20) :: Layout.Sample
	expect(est).never.to_be(nil)
	expect(Layout.estimate(string.rep("line\n", 12), 20)).to_equal(est)
	local estimated = Layout.calculate(input({ sample = est }))
	local measured = Layout.calculate(input({ sample = { unwrapped_width = 900, wrapped_height = 5000 * 20, line_height = 20 } }))
	expect(Layout.same_target(estimated, measured)).to_be(true)
	expect(Layout.estimate(string.rep("line\n", 12), 14)).to_be(nil)
end)

test("composer geometry: a target differs only where a view or the motion reads it", function()
	local a = Layout.calculate(input())
	expect(Layout.same_target(a, Layout.calculate(input({ width = 900 })))).to_be(true)
	expect(Layout.same_target(a, Layout.calculate(input({ open = true })))).to_be(false)
	expect(Layout.same_target(a, Layout.calculate(input({ headed = true, header_height = 31 })))).to_be(false)
end)
