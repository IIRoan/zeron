local function open(tab: any): any
	local app = mount("terminal_reconnect_fixture.luau")
	app:resize(900, 640)
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	app:set_state("panel_next_id", 2)
	app:set_state("panel_sessions", {
		["chat:chat-1"] = { tabs = { tab }, active = "tab1", visited = { "tab1" } },
	})
	expect(app:wait("#panel-terminal-tab1", { timeout_ms = 15000 })).to_be(true)
	app:frames(5)
	return app
end

test("a reconnecting Windows terminal keeps its name and bridge", function()
	local app = open({ id = "tab1", kind = "terminal", terminal = "kept", command = "bridge kept", title = "Server" })
	expect(app:wait("#stub-terminal", { timeout_ms = 15000 })).to_be(true)
	app:set_state("platform", "windows")
	app:command("test.read_title")
	expect(app:state("test_terminal_title")).to_be("Server")
	app:set_state("test_console_title", "Reconnecting...")
	app:command("test.read_title")
	expect(app:state("test_terminal_title")).to_be("Reconnecting…")
	app:frames(6)
	expect(app:has('role:tab "Reconnecting…"')).to_be(true)
	app:set_state("test_console_title", "")
	app:command("test.read_title")
	expect(app:state("test_terminal_title")).to_be("Server")
	expect(app:state("test_term_calls")).to_be("start:tab1:bridge kept")
end)
