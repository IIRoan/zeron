local function settle(app: any)
	app:frames(30)
end

local function past(app: any)
	app:wait("#never-shown", { timeout_ms = 900 })
	settle(app)
end

local function chat(id: string): any
	local app = mount("chat_fixture.luau")
	app:resize(960, 800)
	app:command(`go_{id}`)
	settle(app)
	return app
end

local BOX = 'role:textbox "Message"'

test("the second question of an ask starts with nothing picked: Enter doesn't answer it", function()
	local app = chat("s1")
	app:command("ask_question")
	past(app)
	app:click('.ask-card >> role:radio "main"')
	settle(app)
	app:command("ask_question_next")
	settle(app)
	expect(app:tree(".ask-card")).never.to_contain(" checked")
	expect(app:tree('.ask-card >> role:button "Next"')).to_contain("disabled")
	app:click(BOX)
	past(app)
	app:key("Enter")
	settle(app)
	expect(app:state("calls")).never.to_contain("answer:")
end)

test("running out is told from an agent's own words, and when it's over is said as written", function()
	local app = chat("s2")
	local function said(text: string): string
		app:set_state("chat.messages", {
			{ id = "u", role = "user", text = "Go" },
			{ id = "a", role = "assistant", text = "", blocks = { { id = "e", kind = "error", text = text } } },
		})
		settle(app)
		return app:tree(".turn-error")
	end
	for text, at in {
		["You've hit your Fable limit · resets Dec 5, 8am (UTC). Switch to another model, or manage usage credits at https://claude.ai/settings/usage, to continue."] = "Resets Dec 5, 8am (UTC)",
		["You've hit your session limit · resets 3pm"] = "Resets 3pm",
		["API Error: rate limit reached (resets 3pm)"] = "Resets 3pm",
		["Claude usage limit reached — try again after the limit resets."] = "",
	} do
		local tree = said(text)
		expect(tree).to_contain('"Usage limit reached"')
		expect(tree).to_contain('button "Use another account"')
		if at ~= "" then
			expect(tree:lower()).to_contain(`"{at:lower()}"`)
			expect(tree).to_contain(at:sub(8))
		end
	end
	expect(said("The build hit your disk. No limit was set.")).never.to_contain("Usage limit")
end)

test("a step turned down is neither work done nor work that failed", function()
	local app = chat("s10")
	expect(app:has('role:button ~"read 2 files · edited 2 files"')).to_be(true)
	expect(app:has('role:button ~"failed"')).to_be(false)
end)

test("steps under way together each say so, and one that failed doesn't", function()
	local app = chat("s1")
	app:command("parallel_steps")
	settle(app)
	expect(app:has('role:button ~"Working · ran a subagent"')).to_be(true)
	expect(app:count('"Running a subagent"')).to_be(2)
	expect(app:has('role:button "Ran a subagent Three" >> "Ran a subagent"')).to_be(true)
end)

test("a step is counted once it's done, not while it runs or waits for an answer", function()
	local app = chat("s1")
	app:command("command_waits")
	settle(app)
	expect(app:has('role:button ~"read 1 file"')).to_be(true)
	expect(app:has('role:button ~"ran 1 command"')).to_be(false)
	app:command("command_runs")
	settle(app)
	expect(app:has('role:button ~"Working · read 1 file"')).to_be(true)
	expect(app:has('role:button ~"ran 1 command"')).to_be(false)
	app:command("command_done")
	settle(app)
	expect(app:has('role:button ~"read 1 file · ran 1 command"')).to_be(true)
end)

test("a thought that came first folds as a row once steps follow it", function()
	local app = chat("s1")
	app:command("thought_alone")
	settle(app)
	expect(app:has('role:button "Thinking"')).to_be(true)
	app:command("thought_then_step")
	settle(app)
	expect(app:has('role:button ~"Working"')).to_be(true)
	app:click('role:button "Thought"[1]')
	settle(app)
	expect(app:has('~"Which file holds the route"')).to_be(true)
end)

test("Enter and Esc are named only while the box has the keys", function()
	local app = chat("s1")
	app:command("start_reply")
	app:command("ask_approval")
	past(app)
	app:click(BOX)
	settle(app)
	expect(app:count('role:img "Enter"')).to_be(3)
	app:type(BOX, "x")
	settle(app)
	expect(app:has('role:img "Enter"')).to_be(false)
	app:key("Backspace")
	settle(app)
	app:click("#transcript")
	settle(app)
	expect(app:has('role:img "Enter"')).to_be(false)
	expect(app:has('.ask-card >> role:button "Allow"')).to_be(true)
end)

test("a click on an ask's button lands while the box has the keys: nothing moves under the pointer", function()
	for name, call in { Allow = "approve:s1:r1:once", Deny = "deny:s1:r1" } do
		for _, place in { ".ask-card", "#chat-composer" } do
			local app = chat("s1")
			app:command("ask_approval")
			past(app)
			app:click(BOX)
			settle(app)
			app:click(`{place} >> role:button "{name}"`)
			settle(app)
			expect(`{place} {app:state("calls")}`).to_contain(call)
		end
	end
end)

test("a turn that was stopped goes on with Continue, not with the prompt again", function()
	local app = chat("s1")
	app:command("stopped_reply")
	settle(app)
	expect(app:has('role:toolbar "Message actions" >> role:button "Retry"')).to_be(true)
	app:click('role:button "Continue"')
	settle(app)
	expect(app:state("calls")).to_contain("send:s1:Continue")
end)

for _, by in { "card", "composer" } do
	test(`answering a question with a choice via the {by} leaves the existing draft intact`, function()
		local app = chat("s1")
		app:type(BOX, "My next prompt")
		app:command("ask_question")
		past(app)
		app:click('.ask-card >> role:radio "main"')
		settle(app)
		if by == "card" then
			app:click('.ask-card >> role:button "Submit"')
		else
			app:click(BOX)
			app:key("Enter")
		end
		settle(app)
		expect(app:state("calls")).to_contain("answer:s1:q1:main|")
		expect(app:state("calls")).never.to_contain("main|My next prompt")
		expect(app:text(BOX)).to_be("My next prompt")
		expect(app:error()).to_be(nil)
	end)
end
