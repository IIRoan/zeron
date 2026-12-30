local store = require("../screens/panel/tab_store")

local function action(): any
	return { id = "tab1", kind = "terminal", run = { space = "p1", chat = "chat-1", action = "dev" } }
end

test("terminal lifecycle keeps attached actions and plain shells without replaying unfinished launches", function()
	local running = action()
	running.id, running.terminal = "tab2", "action-shell"
	local sessions = {
		["chat:chat-1"] = {
			tabs = { action(), running, { id = "tab3", kind = "terminal" } },
			active = "tab1", visited = { "tab1", "tab2" },
		},
	}
	-- Both old records and newly saved sessions.
	for _, saved in { sessions, store.saved(sessions) } do
		local kept = (store.restored(saved))["chat:chat-1"]
		expect(#kept.tabs).to_be(2)
		expect(kept.active).to_be("tab2")
		expect(kept.tabs[1].terminal).to_be("action-shell")
		expect(kept.tabs[1].run.action).to_be("dev")
		expect(kept.tabs[2].id).to_be("tab3")
	end
	expect(#store.saved(sessions)["chat:chat-1"].tabs).to_be(2)
end)

local function open(tab: any, delayed: boolean?): any
	local app = mount("terminal_fixture.luau")
	app:resize(900, 640)
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	app:set_state("test_terminal_delayed", delayed == true)
	app:set_state("panel_next_id", 2)
	app:set_state("panel_sessions", {
		["chat:chat-1"] = { tabs = { tab }, active = "tab1", visited = { "tab1" } },
	})
	expect(app:wait("#panel-terminal-tab1", { timeout_ms = 15000 })).to_be(true)
	app:frames(5)
	return app
end

test("terminal lifecycle reattaches to the saved device while the chat has no device", function()
	local app = open({ id = "tab1", kind = "terminal", device = "remote", terminal = "remote-kept", restored = true })
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	expect(app:state("panel_sessions")["chat:chat-1"].tabs[1].device).to_be("remote")
	expect(app:state("test_term_calls")).to_be("start:tab1:bridge remote-kept")
end)

local function switch_away(app: any)
	app:set_state("test_panel_session", { id = "chat-2", cwd = "/proj" })
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
end

local function switch_back(app: any)
	switch_away(app)
	app:set_state("test_panel_session", { id = "chat-1", cwd = "/proj" })
	expect(app:wait("#panel-terminal-tab1", { timeout_ms = 15000 })).to_be(true)
	app:frames(5)
end

test("terminal lifecycle returns to a pending action without running it twice", function()
	local app = open(action())
	expect(app:state("test_terminal_runs")).to_be(1)
	switch_back(app)
	app:command("test.finish_run")
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	expect(app:state("test_terminal_runs")).to_be(1)
	expect(app:state("test_term_calls")).to_be("start:tab1:bridge action-shell")
end)

test("terminal lifecycle closes an action that arrives after its tab closes", function()
	local app = open(action())
	app:command("test.close_active_tab")
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	app:command("test.finish_run")
	expect(app:state("test_term_calls")).to_be("close:action-shell")
	expect(#app:state("panel_sessions")["chat:chat-1"].tabs).to_be(0)
end)

test("terminal lifecycle offers retry if an action fails after switching back", function()
	local app = open(action())
	switch_back(app)
	app:command("test.reject_run")
	switch_back(app)
	expect(app:wait('role:button "Try again"', { timeout_ms = 15000 })).to_be(true)
	expect(app:state("test_terminal_runs")).to_be(1)
	app:click('role:button "Try again"')
	app:command("test.finish_run")
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	expect(app:state("test_terminal_runs")).to_be(2)
end)

test("terminal lifecycle keeps a background command failure through an earlier busy reply", function()
	local app = open({ id = "tab1", kind = "terminal", terminal = "kept", command = "bridge kept" })
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	switch_away(app)
	app:set_state("test_term_busy", true)
	app:set_state("test_defer_term_status", true)
	app:command("test.finish_command")
	expect(app:state("terminal_tab_status").tab1.ended).to_be("failed")
	app:command("test.reply_term_status")
	expect(app:state("terminal_tab_status").tab1.ended).to_be("failed")
end)

test("terminal lifecycle starts the claim timeout only once the bridge runs", function()
	local app = open({ id = "tab1", kind = "terminal" }, true)
	switch_away(app)
	app:command("test.finish_start")
	expect(app:state("test_terminal_claims")).to_be(0)
	app:set_state("test_panel_session", { id = "chat-1", cwd = "/proj" })
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	switch_back(app)
	expect(app:state("test_terminal_claims")).to_be(1)
end)

test("terminal lifecycle lets a failed shell claim retry with a new bridge", function()
	local app = open({ id = "tab1", kind = "terminal" }, true)
	app:command("test.finish_start")
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	app:command("test.fail_claim")
	expect(app:wait('role:button "Try again"', { timeout_ms = 15000 })).to_be(true)
	app:click('role:button "Try again"')
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	expect(app:state("test_term_calls")).to_be("start:tab1:bridge late,end:tab1,open:term-1,start:tab1:bridge term-1")
end)

test("reopening a finished action shows its output and exit code until Run again", function()
	local app = open(action())
	app:command("test.finish_run")
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	app:command("test.finish_command")
	app:command("test.close_active_tab")
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	app:command("test.reopen_action")
	expect(app:wait('role:button "Run again"', { timeout_ms = 15000 })).to_be(true)
	expect(app:has('"previous action output"')).to_be(true)
	expect(app:has('"Exited with code 1"')).to_be(true)
	expect(app:state("test_terminal_runs")).to_be(1)
	expect(app:state("test_term_calls")).to_be("start:tab1:bridge action-shell,end:tab1,close:action-shell")
	app:click('role:button "Run again"')
	app:frames(5)
	expect(app:state("test_terminal_runs")).to_be(2)
	app:command("test.finish_run")
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
end)

test("reopening an action closed before its launch reply never starts it again", function()
	local app = open(action())
	app:command("test.close_active_tab")
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	app:command("test.reopen_action")
	app:command("test.finish_run")
	expect(app:wait('role:button "Run again"', { timeout_ms = 15000 })).to_be(true)
	expect(app:state("test_terminal_runs")).to_be(1)
	expect(app:state("test_term_calls")).to_be("close:action-shell")
end)
