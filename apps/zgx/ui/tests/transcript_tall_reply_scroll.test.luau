local function settle(app: any)
	app:wait("#never-shown", { timeout_ms = 250 })
	app:frames(10)
end

local function offset(app: any): number
	return app:state("chat.transcript.offset")
end

local HEADINGS = { 'heading "Scope A', 'heading "Scope B', 'text "Verdict' }
local function places(app: any): { [string]: number }
	local out = {}
	for line in app:tree("#transcript"):gmatch("[^\n]+") do
		for _, what in HEADINGS do
			if line:find(what, 1, true) then
				out[what] = tonumber(line:match(" %-?%d+,(%-?%d+) %d+x")) :: number
			end
		end
	end
	return out
end

local function open(): any
	local app = mount("chat_fixture.luau")
	app:resize(960, 700)
	app:frames(20)
	app:command("tall_reply")
	app:command("go_s7")
	app:frames(30)
	settle(app)
	return app
end

for _, case in { { name = "a trackpad's steps", dy = 24, steps = 60 }, { name = "a trackpad's small steps", dy = 8, steps = 120 } } do
	test(`a tall reply scrolled up from its end stays where it was taken: {case.name}`, function()
		local app = open()
		local was = places(app)
		local jumps = {}
		for i = 1, case.steps do
			app:wheel("#transcript", { dy = -case.dy })
			app:frames(1)
			-- What is on screen moves by the wheel's step, whatever is laid out above it.
			local now = places(app)
			for what, y in now do
				if was[what] and math.abs((y - was[what]) - case.dy) > 1 then
					table.insert(jumps, `step {i}: {what} {was[what]} to {y}`)
				end
			end
			was = now
		end
		local rest = offset(app)
		expect(table.concat(jumps, "; ")).to_be("")
		settle(app)
		settle(app)
		expect(math.abs(offset(app) - rest) < 1).to_be(true)
	end)
end
