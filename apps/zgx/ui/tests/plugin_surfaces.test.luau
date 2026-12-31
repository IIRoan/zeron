local function open(): any
	local app = mount("plugin_surfaces_fixture.luau")
	app:resize(1200, 800)
	app:frames(30)
	return app
end

test("a plugin's page is a row in the sidebar that opens it over the chats", function()
	local app = open()
	expect(app:has(".plugin-page-row")).to_be(false)
	app:command("page")
	app:frames(20)
	expect(app:has('.plugin-page-row >> "Pull requests"')).to_be(true)
	app:click(".plugin-page-row")
	app:frames(30)
	expect(app:has(".plugin-page.plugin-prs")).to_be(true)
	expect(app:tree()).to_contain("Its plugin isn't on right now.")
	app:click('#shell-sidebar >> role:button "Fix the build"')
	app:frames(30)
	expect(app:has(".plugin-page.plugin-prs")).to_be(false)
end)

test("a plugin's tab opens in the session's panel, once", function()
	local app = open()
	app:click('#shell-sidebar >> role:button "Fix the build"')
	app:frames(20)
	app:command("tab")
	app:frames(40)
	expect(app:wait('#panel-strip >> role:tab "PR 12"', { timeout_ms = 15000 })).to_be(true)
	expect(app:has(".plugin-tab.plugin-prs")).to_be(true)
	app:command("tab")
	app:frames(20)
	local n = 0
	for _ in app:tree("#panel-strip"):gmatch('"PR 12"') do
		n += 1
	end
	expect(n).to_be(1)
end)

local function tabs(app: any): string
	local out = {}
	for title in app:tree("#session-tabs"):gmatch('tab "([^"]*)"') do
		table.insert(out, title)
	end
	return table.concat(out, ", ")
end

test("a plugin's page opened is a tab after the chats, there until it's closed", function()
	local app = open()
	app:click('#shell-sidebar >> role:button "Fix the build"')
	app:frames(20)
	expect(tabs(app)).to_contain("Fix the build")
	expect(tabs(app)).never.to_contain("Pull requests")
	app:command("page")
	app:command("show_page")
	app:frames(30)
	expect(app:has(".plugin-page.plugin-prs")).to_be(true)
	expect(tabs(app)).to_be("Fix the build, Pull requests")

	-- Something open in it: its tab says so, its row in the list the page's name.
	app:command("retitle")
	app:frames(20)
	expect(tabs(app)).to_be("Fix the build, #142 Rate limit uploads")
	expect(app:has('.plugin-page-row >> "Pull requests"')).to_be(true)

	-- A chat's tab and back: it stays, once, and the chat's is as it was.
	app:command("shell.session_1")
	app:frames(30)
	expect(app:state("shell_route_path")).to_be("/session/a1")
	app:command("shell.session_2")
	app:frames(30)
	expect(app:state("shell_route_path")).to_be("/plugin/prs/open")
	expect(#app:state("shell_page_tabs")).to_be(1)
	expect(#app:state("inset_split_trees")).to_be(1)

	-- Closed, it goes back to the chat used last; no chat's tab went.
	app:command("shell.close")
	app:frames(30)
	expect(app:state("shell_route_path")).to_be("/session/a1")
	expect(tabs(app)).never.to_contain("#142")
	expect(tabs(app)).to_contain("Fix the build")
	expect(#app:state("split.closed")).to_be(0)
	expect(app:error()).to_be_nil()
end)

test("a page's tab goes with its plugin, and comes back with it", function()
	local app = open()
	app:click('#shell-sidebar >> role:button "Fix the build"')
	app:command("page")
	app:command("show_page")
	app:frames(30)
	expect(tabs(app)).to_contain("Pull requests")
	app:command("no_page")
	app:frames(30)
	expect(tabs(app)).never.to_contain("Pull requests")
	app:command("page")
	app:frames(30)
	expect(tabs(app)).to_contain("Pull requests")
	expect(app:error()).to_be_nil()
end)
