local function chat(id: string, status: string?, turn: string?, fresh: boolean?): any
	return {
		id = id,
		title = id,
		device = "here",
		status = status,
		updated = 0,
		created = 0,
		turn = turn,
		turn_fresh = if fresh == nil then true else fresh,
	}
end

local function publish(app: any, chats: { any })
	app:set_state("sessions", {
		state = "ready",
		devices = {},
		projects = {},
		chats = chats,
		archived = {},
		places = { pinned = {}, sections = {} },
		places_ready = true,
	})
	app:frames(2)
end

local function played(app: any): { string }
	local out = {}
	for _, c in (app:state("settings_stub_calls") :: any) or {} do
		local sound = string.match(c, "^sound%.play:(.+)$")
		if sound then
			table.insert(out, sound)
		end
	end
	return out
end

local function settle(app: any)
	app:wait("#never-shown", { timeout_ms = 2400 })
	app:frames(3)
end

local function open(chats: { any }): any
	local app = mount("chimes_fixture.luau")
	publish(app, chats)
	return app
end

test("chimes: your own send never rings done", function()
	local app = open({ chat("a", nil, "t1") })
	publish(app, { chat("a", "done", "t1") })
	publish(app, { chat("a", "working", "t1") })
	publish(app, { chat("a", "working", "t2") })
	publish(app, { chat("a", "done", "t3") })
	publish(app, { chat("a", "working", "t3") })
	settle(app)
	expect(#played(app)).to_be(0)

	publish(app, { chat("a", "done", "t4") })
	expect(#played(app)).to_be(0)
	settle(app)
	expect(table.concat(played(app), ",")).to_be("done")
	settle(app)
	expect(#played(app)).to_be(1)
end)

test("chimes: a chat's first turn finishing rings done", function()
	local app = open({ chat("new", "working", nil) })
	publish(app, { chat("new", "done", "t1") })
	settle(app)
	expect(table.concat(played(app), ",")).to_be("done")
end)

test("chimes: an old row coming back, or a session row returning, never rings", function()
	local app = open({ chat("a", nil, "t1") })
	publish(app, { chat("a", "done", "t2", false) })
	publish(app, { chat("a", nil, nil) })
	publish(app, { chat("a", nil, "t2") })
	settle(app)
	expect(#played(app)).to_be(0)
end)

test("chimes: questions and failures ring at once", function()
	local app = open({ chat("q", "working", "t1"), chat("f", "working", "t1") })
	publish(app, { chat("q", "input", "t1"), chat("f", "working", "t1") })
	expect(table.concat(played(app), ",")).to_be("request")
	publish(app, { chat("q", "input", "t1"), chat("f", "failed", "t1") })
	expect(table.concat(played(app), ",")).to_be("request,attention")
end)

test("chimes: Task completed off keeps done quiet, the rest still ring", function()
	local app = open({ chat("a", "working", "t1") })
	app:set_state("settings_sound_done", false)
	publish(app, { chat("a", "done", "t2") })
	settle(app)
	expect(#played(app)).to_be(0)
	publish(app, { chat("a", "input", "t2") })
	expect(table.concat(played(app), ",")).to_be("request")
end)

test("chat notices: one toast a chat you aren't looking at, replaced as it changes, gone as it goes on", function()
	local app = open({ chat("open", nil, "t1"), chat("Fix the tide table", "working", "t1") })
	publish(app, { chat("open", nil, "t1"), chat("Fix the tide table", "input", "t1") })
	app:frames(30)
	expect(app:has('role:status >> "Fix the tide table needs you"')).to_be(true)
	publish(app, { chat("open", nil, "t1"), chat("Fix the tide table", "failed", "t1") })
	app:frames(30)
	expect(app:has('role:status >> "Fix the tide table needs you"')).to_be(false)
	expect(app:has('role:alert >> "Fix the tide table failed"')).to_be(true)
	expect(app:count('role:button "Open"')).to_be(1)
	publish(app, { chat("open", nil, "t1"), chat("Fix the tide table", "working", "t2") })
	app:frames(30)
	expect(app:has('role:button "Open"')).to_be(false)
	publish(app, { chat("open", nil, "t1"), chat("Fix the tide table", "done", "t3") })
	app:wait('role:status >> "Fix the tide table finished"', { timeout_ms = 4000 })
	expect(app:has('role:status >> "Fix the tide table finished"')).to_be(true)
	expect(app:error()).to_be_nil()

	-- The chat on screen (the first, as the app opens) says nothing more.
	publish(app, { chat("open", "input", "t1"), chat("Fix the tide table", nil, "t3") })
	app:frames(30)
	expect(app:has('role:status >> "open needs you"')).to_be(false)
end)

test("a chat asked to keep to itself neither rings nor toasts about that, and does about the rest", function()
	local app = open({ chat("open", nil, "t1"), chat("a", "working", "t1"), chat("b", "working", "t1") })
	app:set_state("settings_quiet_chats", { a = { "needs" } })
	publish(app, { chat("open", nil, "t1"), chat("a", "input", "t1"), chat("b", "working", "t1") })
	app:frames(30)
	expect(#played(app)).to_be(0)
	expect(app:has('role:button "Open"')).to_be(false)
	publish(app, { chat("open", nil, "t1"), chat("a", "input", "t1"), chat("b", "input", "t1") })
	app:frames(30)
	expect(table.concat(played(app), ",")).to_be("request")
	expect(app:has('role:status >> "b needs you"')).to_be(true)
	expect(app:count('role:button "Open"')).to_be(1)
end)

test("a chat that needs you keeps its toast as others come after it", function()
	local function all(status: string): { any }
		local chats = { chat("open", nil, "t1"), chat("a", "input", "t1") }
		for _, id in { "b", "c", "d", "e" } do
			table.insert(chats, chat(id, status, "t1"))
		end
		return chats
	end
	local app = open({ chat("open", nil, "t1"), chat("a", "working", "t1") })
	publish(app, { chat("open", nil, "t1"), chat("a", "input", "t1") })
	app:frames(30)
	publish(app, all("working"))
	publish(app, all("failed"))
	app:frames(30)
	expect(app:count('role:button "Open"')).to_be(3)
	expect(app:has('role:status >> "a needs you"')).to_be(true)
	expect(app:has('role:alert >> "b failed"')).to_be(false)
end)
