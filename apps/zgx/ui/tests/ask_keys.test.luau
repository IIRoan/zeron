-- What Enter and Esc may do while the agent asks. A yes, a no and the end of a run are each only ever
-- what the person meant.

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

test("Enter on Deny denies: a key in the transcript is its button's, never a yes", function()
	local app = chat()
	app:command("ask_approval")
	past(app)
	app:click("#transcript")
	focus(app, 'button "Deny"')
	past(app)
	app:key("Enter")
	settle(app)
	expect(calls(app)).never.to_contain("approve:")
	expect(calls(app)).to_contain("deny:s1:r1")
end)

test("Enter on Always allow is that, not a yes for once", function()
	local app = chat()
	app:command("ask_scoped")
	past(app)
	app:click("#transcript")
	focus(app, 'button "Always allow')
	past(app)
	app:key("Enter")
	settle(app)
	expect(calls(app)).to_contain("approve:s1:r1:always")
	expect(calls(app)).never.to_contain("approve:s1:r1:once")
end)

test("Enter on a step in the transcript opens it, and answers nothing", function()
	local app = chat()
	app:command("ask_approval")
	past(app)
	local step = 'role:button ~"read 1 file"'
	app:click(`{step}[{app:count(step)}]`)
	settle(app)
	app:key("Enter")
	settle(app)
	expect(calls(app)).never.to_contain("approve:")
	expect(calls(app)).never.to_contain("deny:")
end)

test("an ask that comes as Enter goes down leaves the words to be queued as they are", function()
	local app = chat()
	app:command("start_reply")
	settle(app)
	app:type(BOX, "And the tests")
	app:command("ask_approval")
	app:frames(2)
	app:key("Enter")
	settle(app)
	expect(calls(app)).never.to_contain("deny:")
	expect(calls(app)).never.to_contain("approve:")
	expect(app:text(BOX)).to_be("And the tests")
end)

test("an ask that comes as Esc goes down isn't turned down, nor the run stopped", function()
	for _, ask in { "ask_approval", "ask_question" } do
		local app = chat()
		app:command("start_reply")
		settle(app)
		app:click(BOX)
		app:command(ask)
		app:frames(2)
		app:key("Escape")
		settle(app)
		expect(calls(app)).never.to_contain("deny:")
		expect(calls(app)).never.to_contain("interrupt:")
	end
end)

test("a queued message saved while it asks is saved: the ask stands, and the draft comes back", function()
	local app = chat()
	app:command("start_reply")
	app:type(BOX, "My own draft")
	app:command("queue_with_files")
	settle(app)
	app:click('role:tab "Open Queued"')
	settle(app)
	app:hover('role:listitem "1. Queued with files"')
	settle(app)
	app:click('role:button "Edit"')
	settle(app)
	app:command("ask_approval")
	past(app)
	app:click(BOX)
	app:key("Enter")
	settle(app)
	expect(calls(app)).to_contain("queue_finish:s1:q2:commit:Queued with files")
	expect(calls(app)).never.to_contain("deny:")
	expect(calls(app)).never.to_contain("approve:")
	expect(app:text(BOX)).to_be("My own draft")
end)

test("a command of Zeron's run while it asks answers nothing", function()
	local app = chat()
	app:command("start_reply")
	app:command("ask_approval")
	past(app)
	app:type(BOX, "/stop")
	settle(app)
	-- (The list put away: the box's own Enter sends it.)
	app:key("Escape")
	settle(app)
	expect(app:text(BOX)).to_be("/stop")
	app:key("Enter")
	settle(app)
	expect(calls(app)).never.to_contain("deny:")
	expect(calls(app)).to_contain("interrupt:s1")
end)

test("Esc never ends the run while it asks, wherever the keys are", function()
	for _, ask in { "ask_approval", "ask_question" } do
		local app = chat()
		app:command("start_reply")
		app:command(ask)
		past(app)
		expect(app:state("settings_escape_stops")).to_be(true)
		app:command("escape_anywhere")
		settle(app)
		expect(calls(app)).never.to_contain("interrupt:")
	end
end)

test("a side chat's Esc ends no run while it asks, its own or the page's", function()
	local app = mount("lanes_fixture.luau")
	app:resize(1200, 900)
	app:frames(30)
	app:click('#session-lanes >> role:button "Open side chat Looking at the tests"')
	app:frames(30)
	app:command("side_running")
	app:command("side_approval")
	past(app)
	-- A control in its transcript has the keys, not its box.
	focus(app, 'button "Allow"')
	app:key("Escape")
	app:frames(10)
	expect(app:state("bubbled_escape")).to_be(0)
	expect(app:state("calls") or "").never.to_contain("stop:")
end)

test("a long change asked about scrolls to its end", function()
	local app = chat()
	app:command("ask_long_change")
	past(app)
	app:scroll(".ask-card >> .ask-diff", 400)
	app:frames(10)
	app:click('.ask-card >> role:button "Show full diff"')
	settle(app)
	for _ = 1, 12 do
		app:scroll(".ask-card >> .ask-diff", 200)
		app:frames(5)
	end
	local y = tonumber(app:tree('.ask-card >> .ask-diff >> ~"line 60"'):match(" %-?%d+,(%-?%d+) "))
	local top, h = app:tree(".ask-diff"):match(" %-?%d+,(%-?%d+) %d+x(%d+)")
	expect(y ~= nil and y > tonumber(top) and y < tonumber(top) + tonumber(h)).to_be(true)
end)

test("a plan kept short says its end isn't shown", function()
	local app = chat()
	app:command("ask_long_plan")
	past(app)
	expect(app:has('.ask-card >> ~"its end isn"')).to_be(true)
end)

test("Fork stands on an older reply only where the host can end a copy there, and never on a stopped one", function()
	local app = chat("s8")
	app:hover('~"It passes now"')
	settle(app)
	expect(app:count('role:button "Fork from here"')).to_be(1)
	app:set_state("worktrees_answered", { here = true })
	app:command("on_known_host")
	settle(app)
	app:hover('~"It passes now"')
	settle(app)
	expect(app:count('role:button "Fork from here"')).to_be(2)
	local stopped = chat("s5")
	expect(stopped:has('role:button "Fork from here"')).to_be(false)
end)

-- Two chats wait with the same words: what is asked, and what a press answers, are the open chat's.
test("an approval is the open chat's, though another chat asks the same", function()
	local app = chat("s1")
	app:command("ask_same_edit")
	settle(app)
	app:command("go_s2")
	settle(app)
	app:command("ask_same_edit")
	past(app)
	-- (The first is the card in the conversation; the second, over the message box.)
	local strip = 'role:group "Edit limits.ts?"'
	local function said(own: string, other: string)
		local tree = app:tree()
		expect(tree).to_contain(`~/worktrees/{own}/limits.ts`)
		expect(tree).never.to_contain(`~/worktrees/{other}/limits.ts`)
	end
	said("s2", "s1")
	app:command("go_s1")
	settle(app)
	said("s1", "s2")
	app:click(`{strip} >> role:button "Allow"[2]`)
	settle(app)
	expect(calls(app)).to_contain("approve:s1:r1:once")
	expect(calls(app)).never.to_contain("approve:s2:")
	app:command("go_s2")
	settle(app)
	said("s2", "s1")
	app:click(`{strip} >> role:button "Deny"[2]`)
	settle(app)
	expect(calls(app)).to_contain("deny:s2:r1")
	expect(calls(app)).never.to_contain("deny:s1:")
end)
