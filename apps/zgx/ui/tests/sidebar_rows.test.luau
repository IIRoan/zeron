-- A chat's row in the list: its state leads, words say what waits on you,
-- and under the pointer it offers Archive and its menu.

local ROW = '#shell-sidebar >> role:button "'

local function open(): any
	local app = mount("shell_fixture.luau")
	app:resize(1200, 800)
	app:frames(30)
	return app
end
local function row(app: any, title: string): string
	return app:tree(`{ROW}{title}"`)
end

test("a chat waiting on you says so in its row, an idle one when it last moved", function()
	local app = open()
	expect(row(app, "Ship the release")).to_contain('"Needs you"')
	expect(row(app, "Write the docs")).never.to_contain('"Needs you"')
	expect(app:error()).to_be_nil()
end)

test("a plan to approve and a limit reached say so", function()
	local app = open()
	app:set_state("chat.asks", { b1 = "plan", a2 = "limited" })
	app:frames(20)
	expect(row(app, "Ship the release")).to_contain('"Plan ready"')
	expect(row(app, "Write the docs")).never.to_contain('"Limited"')
	local now = table.clone(app:state("sessions"))
	now.chats = table.clone(now.chats)
	for i, c in now.chats do
		if c.id == "a2" then
			now.chats[i] = table.clone(c)
			now.chats[i].status = "failed"
		end
	end
	app:set_state("sessions", now)
	app:frames(20)
	expect(row(app, "Write the docs")).to_contain('"Limited"')
	expect(app:error()).to_be_nil()
end)

test("under the pointer a row offers Archive and its menu; at work, Archive is off", function()
	local app = open()
	expect(row(app, "Write the docs")).never.to_contain('button "Archive"')
	app:hover(`{ROW}Write the docs"`)
	app:frames(20)
	expect(row(app, "Write the docs")).to_contain('button "Archive"')
	expect(row(app, "Write the docs"):match('button "Archive"[^\n]*')).never.to_contain("disabled")
	app:hover(`{ROW}Fix the build"`)
	app:frames(20)
	expect(row(app, "Fix the build"):match('button "Archive"[^\n]*')).to_contain("disabled")
	expect(row(app, "Write the docs")).never.to_contain('button "Archive"')

	app:hover(`{ROW}Write the docs"`)
	app:frames(20)
	app:click(`{ROW}Write the docs" >> role:button "Session actions"`)
	app:frames(30)
	expect(app:has('role:menuitem "Archive"')).to_be(true)
	expect(app:error()).to_be_nil()
end)

test("pointed at, a working chat's Archive stays and says why it is off", function()
	local app = open()
	app:hover(`{ROW}Fix the build"`)
	app:frames(20)
	app:hover(`{ROW}Fix the build" >> role:button "Archive"`)
	expect(app:wait('"Stop it first: its agent is still working"', { timeout_ms = 2000 })).to_be(true)
	expect(row(app, "Fix the build")).to_contain('button "Archive"')
	expect(app:error()).to_be_nil()
end)

test("a project's head shows its count, and under the pointer a new chat and its menu", function()
	local app = open()
	local head = `{ROW}Atlas"`
	expect(app:tree(head)).to_contain(' text "3"')
	app:hover(head)
	app:frames(20)
	expect(app:tree(head)).to_contain('button "New chat in Atlas"')
	app:click(`{head} >> role:button "Project actions"`)
	app:frames(30)
	expect(app:has("role:menuitem")).to_be(true)
	expect(app:error()).to_be_nil()
end)
