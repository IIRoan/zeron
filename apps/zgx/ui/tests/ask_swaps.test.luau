-- A press counts for what was read, and the keys said are the ones that answer.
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

-- Tab until a control in the transcript has the keys.
local function focus(app: any, label: string)
	for _ = 1, 80 do
		app:key("Tab")
		app:frames(2)
		for line in app:tree(".ask-card"):gmatch("[^\n]+") do
			if line:find(label, 1, true) and line:find(" focused", 1, true) then
				return
			end
		end
	end
	error(`{label} never had the keys`)
end

test("a press on its way as another command takes its place answers neither", function()
	for _, card in { false, true } do
		local app = chat()
		app:command("ask_approval")
		past(app)
		app:command("ask_next")
		app:frames(4)
		local at = if card then '.ask-card >> role:button "Allow"' else `role:button "Allow"[{app:count('role:button "Allow"')}]`
		app:click(at)
		settle(app)
		expect(calls(app)).never.to_contain("approve:")
		past(app)
		app:click(at)
		settle(app)
		expect(calls(app)).to_contain("approve:s1:r2:once")
	end
end)

test("the keys said are the ones that answer: Enter alone breaks a line where messages go with a modifier", function()
	local app = chat()
	app:command("send_with_mod_enter")
	app:command("ask_approval")
	past(app)
	app:click(BOX)
	settle(app)
	expect(app:tree(".ask-card")).to_contain("Ctrl")
	expect(calls(app)).never.to_contain("approve:")
end)

test("with the keys in the transcript the card says Esc denies, and it does", function()
	local app = chat()
	app:command("ask_approval")
	past(app)
	app:click("#transcript")
	focus(app, 'button "Deny"')
	settle(app)
	expect(app:tree(".ask-card")).to_contain("Esc")
	expect(app:tree(".ask-card")).never.to_contain("Enter")
	app:key("Escape")
	settle(app)
	expect(calls(app)).to_contain("deny:s1:r1")
end)
