-- A chat's composer holds that chat's model, access and place, or says none until they're known.
local function open(app: any, id: string)
	app:command(`go_{id}`)
	app:frames(1)
end

local function rest(app: any)
	app:wait("#never-shown", { timeout_ms = 900 })
end

local function chip(app: any, name: string): string
	local out = {}
	for line in app:tree(`role:button "{name}"`):gmatch("[^\n]+") do
		local text = if line:find(" hidden", 1, true) then nil else line:match('text "([^"]+)"')
		if text then
			table.insert(out, text)
		end
	end
	return table.concat(out, " ")
end

local function shown(app: any, sel: string): boolean
	return app:has(sel) and app:tree(`{sel}[1]`):match("[^\n]+"):find(" hidden", 1, true) == nil
end

local function mounted(how: string): any
	local app = mount("chat_fixture.luau")
	app:resize(900, 700)
	open(app, "s1")
	rest(app)
	expect(chip(app, "Model")).to_contain("Opus")
	expect(chip(app, "Access")).to_contain("Full access")
	app:command(how)
	return app
end

test("a chat that isn't known yet shows no other chat's model or access, and sends nothing", function()
	local app = mounted("slow_open")
	open(app, "s2")
	expect(chip(app, "Model")).never.to_contain("Opus")
	expect(chip(app, "Access")).never.to_contain("Full access")
	expect(shown(app, "#composer-place")).to_be(false)
	app:type('role:textbox "Message"', "To the second chat")
	expect(app:tree('role:button "Send message"')).to_contain("disabled")
	app:key("Enter")
	app:frames(2)
	expect(app:state("calls")).never.to_contain("send:")
	expect(app:text('role:textbox "Message"')).to_contain("To the second chat")
	rest(app)
	expect(chip(app, "Model")).to_contain("Sonnet")
	expect(chip(app, "Access")).to_contain("Auto-accept edits")
	app:key("Enter")
	app:frames(2)
	expect(app:state("calls")).to_contain("send:s2:To the second chat")
	expect(app:state("calls")).never.to_contain("took:")
	expect(app:error()).to_be(nil)
end)

test("a chat known before its transcript shows its own model and access from its first frame", function()
	local app = mounted("told_open")
	app:command("never_open")
	open(app, "s2")
	expect(chip(app, "Model")).to_contain("Sonnet")
	expect(chip(app, "Access")).to_contain("Auto-accept edits")
	expect(app:error()).to_be(nil)
end)

test("back in a chat, its own values are there", function()
	local app = mounted("slow_open")
	open(app, "s2")
	open(app, "s1")
	expect(chip(app, "Access")).never.to_contain("Auto-accept")
	rest(app)
	expect(chip(app, "Model")).to_contain("Opus")
	expect(chip(app, "Access")).to_contain("Full access")
	expect(app:state("calls")).never.to_contain("configure:")
	expect(app:error()).to_be(nil)
end)

test("a side chat in another's tab takes nothing of its model or access, and sends once its own are known", function()
	local app = mount("lanes_fixture.luau")
	app:resize(1200, 900)
	app:frames(30)
	app:click('#session-lanes >> role:button "Open side chat Looking at the tests"')
	app:frames(30)
	app:command("sides_late")
	app:click('#session-lanes >> role:button "Open side chat New side chat"')
	app:frames(30)
	app:type(".side-chat-tab >> role:textbox", "too soon")
	app:key("Enter")
	app:frames(10)
	expect(app:state("calls")).never.to_contain("too soon")
	expect(app:text(".side-chat-tab >> role:textbox")).to_contain("too soon")
	app:wait("#never-shown", { timeout_ms = 3500 })
	app:key("Enter")
	app:frames(10)
	expect(app:state("calls")).to_contain("too soon")
	expect(app:state("calls")).to_contain(":claude-code/opus-5.5:claude-code:high:supervised")
	expect(app:error()).to_be(nil)
end)

test("a chat just made keeps what it was sent with, though the host says it a moment later", function()
	local app = mount("chat_fixture.luau")
	app:resize(900, 700)
	app:command("config_late")
	app:command("go_new")
	app:frames(30)
	app:set_state("chat_access", "supervised")
	app:frames(5)
	app:type('role:textbox "Message"', "Go")
	app:key("Enter")
	local model = ""
	for frame = 1, 20 do
		app:frames(1)
		expect(`{frame}: {chip(app, "Access")}`).to_be(`{frame}: Supervised`)
		model = if model == "" then chip(app, "Model") else model
		expect(`{frame}: {chip(app, "Model")}`).to_be(`{frame}: {model}`)
	end
	app:wait("#never-shown", { timeout_ms = 1800 })
	expect(chip(app, "Access")).to_be("Supervised")
	expect(chip(app, "Model")).to_be(model)
	expect(app:state("calls")).never.to_contain("configure:")
	expect(app:error()).to_be(nil)
end)

for how, change in {
	access = function(app: any)
		app:click('role:button "Access"')
		app:frames(20)
		app:click('role:option "Supervised"')
	end,
	plan = function(app: any)
		app:command("made_plans")
	end,
} do
	for _, wait in { 200, 5500 } do
		test(`a chat just made whose {how} is changed is known when it is come back to, {wait} ms on`, function()
			local app = mount("chat_fixture.luau")
			app:resize(900, 700)
			app:command("go_new")
			app:frames(30)
			app:type('role:textbox "Message"', "Go")
			app:key("Enter")
			app:frames(20)
			change(app)
			app:frames(20)
			app:wait("#never-shown", { timeout_ms = wait })
			open(app, "s1")
			rest(app)
			app:command("go_made")
			app:frames(1)
			rest(app)
			expect(chip(app, "Access")).to_contain(if how == "access" then "Supervised" else "Full access")
			app:type('role:textbox "Message"', "Then this")
			app:key("Enter")
			app:frames(10)
			expect(app:state("calls")).to_contain("Then this")
			expect(app:error()).to_be(nil)
		end)
	end
end
