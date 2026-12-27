local function settle(app: any)
	app:frames(30)
end

local function past(app: any)
	app:wait("#never-shown", { timeout_ms = 900 })
	settle(app)
end

local function chat(id: string?): any
	local app = mount("chat_fixture.luau")
	app:resize(960, 800)
	app:command(`go_{id or "s1"}`)
	settle(app)
	return app
end

local function calls(app: any): string
	return app:state("calls")
end

local BOX = 'role:textbox "Message"'

-- What is asked is over the message box in one line. Where that line doesn't say all of it, a yes needs its card in sight.
local function away(app: any)
	app:scroll("#transcript", -6000)
	settle(app)
end
for ask, why in { ask_long_command = "is longer than the line", ask_two_lines = "has a second line", ask_flagged = "has a remark on it" } do
	for how, press in {
		Enter = function(app: any)
			app:click(BOX)
			past(app)
			app:key("Enter")
		end,
		["a click"] = function(app: any)
			app:click(`role:button "Allow"[{app:count('role:button "Allow"')}]`)
		end,
	} do
		test(`{how} allows a command that {why} only once its card is in sight`, function()
			local app = chat()
			away(app)
			app:command(ask)
			past(app)
			press(app)
			settle(app)
			expect(calls(app)).never.to_contain("approve:")
			expect(app:has(".ask-card")).to_be(true)
			app:click(BOX)
			past(app)
			app:key("Enter")
			settle(app)
			expect(calls(app)).to_contain("approve:s1:r1:once")
		end)
	end
end

test("a short command is allowed from the line over the box, wherever the transcript is", function()
	local app = chat()
	away(app)
	app:command("ask_approval")
	past(app)
	app:click(BOX)
	past(app)
	app:key("Enter")
	settle(app)
	expect(calls(app)).to_contain("approve:s1:r1:once")
end)
