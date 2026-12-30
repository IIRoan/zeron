local function eventually(app: any, ok: () -> boolean, ms: number?): boolean
	local tries = math.ceil((ms or 15000) / 50)
	for _ = 1, tries do
		if ok() then
			return true
		end
		app:wait('"never shown, only waited past"', { timeout_ms = 50 })
	end
	return ok()
end

local function open_panel(): any
	local app = mount("panel_fixture.luau")
	app:resize(900, 640)
	app:frames(10)
	expect(app:error()).to_be_nil()
	expect(app:wait("#panel-empty", { timeout_ms = 15000 })).to_be(true)
	return app
end

local function tab_titles(app: any): string
	if not app:has("#panel-strip") then
		return ""
	end
	local out: { string } = {}
	for name in app:tree("#panel-strip"):gmatch('tab "([^"]+)"') do
		table.insert(out, name)
	end
	return table.concat(out, ",")
end

local function web_calls(app: any): string
	return app:state("test_web_calls") or ""
end

local function open_browser(app: any)
	app:click("#panel-open-browser")
	expect(app:wait('role:combobox "Address"', { timeout_ms = 15000 })).to_be(true)
end

local function go(app: any, text: string)
	app:type('role:combobox "Address"', text)
	app:key("Enter")
	app:frames(5)
end

local function pick(app: any, nonce: number, element: string, marker: number)
	app:set_state("test_web_message", {
		kind = "zeron.annotation",
		nonce = nonce,
		event = "pick",
		pick = {
			url = "https://example.com/",
			title = "Example Domain",
			element = element,
			selector = `#{marker}`,
			path = { "body", "div" },
			role = "button",
			name = "Save",
			text = "Save",
			html = `<{element}>Save</{element}>`,
			rect = { 10, 20, 120, 32 },
			viewport = { 800, 600 },
			styles = { { "display", "flex" } },
			marker = marker,
		},
	})
	app:command("test.web_message")
	app:frames(3)
end

local function ended(app: any, nonce: number, how: string)
	app:set_state("test_web_message", { kind = "zeron.annotation", nonce = nonce, event = "state", state = how })
	app:command("test.web_message")
	app:frames(3)
end

test("the empty page opens a browser tab; an address loads and names the tab; Escape puts the address back", function()
	local app = open_panel()
	open_browser(app)
	expect(tab_titles(app)).to_be("Browser")
	go(app, "example.com")
	expect(web_calls(app)).to_be("load:https://example.com/")
	expect(eventually(app, function(): boolean
		return tab_titles(app) == "Page at example.com"
	end)).to_be(true)
	app:click("#outside")
	go(app, "localhost:3000")
	expect(web_calls(app)).to_be("load:https://example.com/,load:http://localhost:3000/")
	app:click("#outside")
	go(app, "/Users/me/page.html")
	expect(app:has('~"Local files can\'t be opened"')).to_be(true)
	expect(web_calls(app)).to_be("load:https://example.com/,load:http://localhost:3000/")
	app:key("Escape")
	app:frames(2)
	expect(app:has('~"Local files can\'t be opened"')).to_be(false)
end)

test("the address rides with the tab across a reload; a link opened twice is one tab; closing lets the page go", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	app:set_state("test_panel_generation", 2)
	app:frames(10)
	expect(app:wait('role:combobox "Address"', { timeout_ms = 15000 })).to_be(true)
	expect(tab_titles(app)).to_be("Page at example.com")
	expect(web_calls(app)).to_be("load:https://example.com/")
	app:set_state("test_open_url", "https://example.com/")
	app:command("test.open_url")
	app:frames(5)
	expect(tab_titles(app)).to_be("Page at example.com")
	app:set_state("test_open_url", "https://zeron.sh/docs")
	app:command("test.open_url")
	app:frames(5)
	expect(eventually(app, function(): boolean
		return tab_titles(app) == "Page at example.com,Page at zeron.sh"
	end)).to_be(true)
	expect(web_calls(app)).to_be("load:https://example.com/,load:https://zeron.sh/docs")
	app:click('role:tab "Page at zeron.sh"')
	app:frames(2)
	app:key("cmd+w")
	app:frames(5)
	expect(tab_titles(app)).to_be("Page at example.com")
	expect(string.find(web_calls(app), "close:", 1, true) ~= nil).to_be(true)
end)

test("annotation mode: the picker runs, a pick is a chip and a mark, the end hands the composer the keyboard, a chip gone unmarks", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	app:click('role:checkbox "Annotate"')
	app:frames(3)
	expect(string.find(web_calls(app), "run:start", 1, true) ~= nil).to_be(true)
	local nonce = app:state("test_web_nonce")
	expect(nonce).to_be_truthy()
	pick(app, nonce, "button#save", 7)
	expect(string.find(web_calls(app), "run:label(7, 1)", 1, true) ~= nil).to_be(true)
	local cargo = app:state("chat.composer.cargo") or {}
	expect(#cargo).to_be(1)
	expect(cargo[1].kind).to_be("annotation")
	expect(cargo[1].element).to_be("button#save")
	expect(cargo[1].index).to_be(1)
	pick(app, nonce, "a.more", 8)
	expect(string.find(web_calls(app), "run:label(8, 2)", 1, true) ~= nil).to_be(true)
	local focus_before = app:state("chat_focus") or 0
	ended(app, nonce, "done")
	app:frames(5)
	expect(app:has('role:textbox "Note"')).to_be(false)
	expect((app:state("chat_focus") or 0) > focus_before).to_be(true)
	expect(app:tree('role:checkbox "Annotate"')).to_contain("unchecked")
	cargo = app:state("chat.composer.cargo") or {}
	app:set_state("chat.composer.cargo", { cargo[2] })
	app:frames(3)
	expect(string.find(web_calls(app), "run:sync[[2,2]]", 1, true) ~= nil).to_be(true)
end)

test("the keys: ⌘T opens a browser tab beside, Open Location takes the address, ⌘⇧R reloads; a page's popup is a tab of its own", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	app:command("panel.new_browser_tab")
	app:frames(5)
	expect(tab_titles(app)).to_be("Page at example.com,Browser")
	expect(app:has("#panel-empty")).to_be(false)
	app:click("#outside")
	app:command("panel.focus_address")
	app:frames(3)
	expect(string.find(app:tree("role:combobox \"Address\""), "focused", 1, true) ~= nil).to_be(true)
	app:command("panel.reload_page")
	expect(string.find(web_calls(app), "reload", 1, true)).to_be_nil()
	app:click('role:tab "Page at example.com"')
	app:frames(3)
	app:command("panel.reload_page")
	expect(string.find(web_calls(app), "reload", 1, true) ~= nil).to_be(true)
	app:set_state("test_web_window", "https://zeron.sh/docs")
	app:command("test.web_new_window")
	app:frames(5)
	expect(eventually(app, function(): boolean
		return tab_titles(app) == "Page at example.com,Browser,Page at zeron.sh"
	end)).to_be(true)
	app:set_state("test_web_window", "javascript:alert(1)")
	app:command("test.web_new_window")
	app:frames(3)
	expect(tab_titles(app)).to_be("Page at example.com,Browser,Page at zeron.sh")
end)

test("⌘F falls through while the panel holds its closing browser tab", function()
	local app = open_panel()
	app:set_state("settings_close_panel_with_last_tab", true)
	app:set_state("shell_panel_open", { home = true })
	open_browser(app)
	go(app, "example.com")
	app:command("test.close_active_tab")
	expect(app:state("test_panel_closed")).to_be(1)
	app:key("cmd+f")
	expect(app:state("test_find_in_browser")).to_be("false")
	expect(app:has('role:textbox "Find in page"')).to_be(false)
	expect(#app:state("panel_sessions")["chat:chat-1"].tabs).to_be(1)
end)

test("find in page: ⌘F with the tab's keyboard opens the bar, the words light the page and step, Escape closes it", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	app:command("test.find")
	expect(app:state("test_find_in_browser")).to_be("true")
	expect(app:wait('role:textbox "Find in page"', { timeout_ms = 5000 })).to_be(true)
	app:type('role:textbox "Find in page"', "domain")
	expect(eventually(app, function(): boolean
		return string.find(web_calls(app), "find:domain", 1, true) ~= nil
	end, 3000)).to_be(true)
	expect(eventually(app, function(): boolean
		return app:has('"1 of 3"')
	end, 3000)).to_be(true)
	app:key("Enter")
	expect(eventually(app, function(): boolean
		return app:has('"2 of 3"')
	end, 3000)).to_be(true)
	app:key("shift+Enter")
	expect(eventually(app, function(): boolean
		return app:has('"1 of 3"')
	end, 3000)).to_be(true)
	app:key("Escape")
	expect(eventually(app, function(): boolean
		return not app:has('role:textbox "Find in page"')
	end, 3000)).to_be(true)
	expect(string.find(web_calls(app), "find:clear", 1, true) ~= nil).to_be(true)
	app:click("#outside")
	app:frames(2)
	app:command("test.find")
	expect(app:state("test_find_in_browser")).to_be("false")
end)

test("the start page lists no dev servers and says no engine trouble: the panel's home has the session's ports", function()
	local app = open_panel()
	open_browser(app)
	expect(app:has('~"Browse beside the chat"')).to_be(true)
	app:set_state("previews", {
		chat = "chat-1",
		ready = true,
		error = "Local previews could not start: Address already in use (os error 48)",
		services = {
			{ id = "svc-web", name = "web", port = 3000, url = "http://web.proj.localhost:27800", project = "proj", device = "mac", cwd = "/proj" },
			{ id = "svc-api", name = "api", port = 8080, url = "http://api.proj.localhost:27800", project = "proj", device = "mac", cwd = "/proj" },
		},
	})
	app:frames(10)
	expect(app:has('~"Browse beside the chat"')).to_be(true)
	expect(app:has('role:button "Open web preview"')).to_be(false)
	expect(app:has('~"Preview your work"')).to_be(false)
	expect(app:has('~"os error"')).to_be(false)
	expect(app:has('~"Address already in use"')).to_be(false)
end)

test("browser: a tab says while an agent acts on it, and Take over turns that off for the tab alone", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	app:set_state("browser_agents_enabled", { tab1 = true })
	app:set_state("browser_agents_driving", { tab1 = { action = "click", at = 0, x = 40, y = 30 } })
	app:frames(20)
	expect(app:error()).to_be_nil()
	expect(app:has('role:status >> ~"is using this page"')).to_be(true)
	expect(app:has('role:status >> ~"Clicked"')).to_be(true)
	app:click('role:button "Take over"')
	app:frames(20)
	expect(app:has('role:button "Take over"')).to_be(false)
	expect((app:state("browser_agents_enabled") or {}).tab1).to_be_nil()
	expect(app:state("browser_agents_driving").tab1).to_be_nil()
end)

local function agent_asks(app: any, command: any, tab: string?)
	app:set_state("test_agent_request", { id = "r1", chat = "chat-1", tab = tab, command = command })
	app:command("test.agent_request")
	app:frames(10)
	expect(app:error()).to_be_nil()
end

local function strip(app: any): any
	return app:state("panel_sessions")["chat:chat-1"]
end

test("browser: the stock shell keeps a stage for background pages", function()
	local app = mount("shell_fixture.luau")
	app:resize(1200, 900)
	app:frames(30)
	expect(app:has("#browser-agents-stage")).to_be(true)
end)

test("browser: only confirmed chat deletion closes its background pages", function()
	local app = open_panel()
	agent_asks(app, { action = "new_tab", url = "https://a.test/" })
	local first = strip(app).active
	agent_asks(app, { action = "new_tab", url = "https://b.test/" })
	local second = strip(app).tabs[2].id
	app:set_state("test_panel_session", { id = "chat-2", cwd = "/proj" })
	app:frames(8)
	open_browser(app)
	app:set_state("test_delete_refused", true)
	app:command("test.delete_chat")
	expect(eventually(app, function(): boolean
		return app:state("test_delete_result") == "refused"
	end)).to_be(true)
	expect(#strip(app).tabs).to_be(2)
	app:set_state("test_delete_refused", false)
	app:command("test.delete_chat")
	expect(eventually(app, function(): boolean
		return app:state("test_delete_result") == "deleted" and #strip(app).tabs == 0
	end)).to_be(true)
	for _, id in { first, second } do
		expect(web_calls(app)).to_contain(`close:panel-browser-{id}`)
		expect(app:state("browser_agents_enabled")[id]).to_be_nil()
	end
	expect(#app:state("panel_sessions")["chat:chat-2"].tabs).to_be(1)
end)

test("browser: overlapping host inventories dispatch each request once", function()
	local app = open_panel()
	local a = { id = "a", chat = "chat-1", command = { action = "new_tab", url = "https://a.test/" } }
	local b = { id = "b", chat = "chat-1", command = { action = "new_tab", url = "https://b.test/" } }
	app:set_state("browser_agents.requests", { a })
	app:set_state("browser_agents.requests", { a, b })
	app:frames(12)
	expect(#strip(app).tabs).to_be(2)
	expect(strip(app).tabs[1].url).to_be(a.command.url)
	expect(strip(app).tabs[2].url).to_be(b.command.url)
	local withdrawn = { id = "c", chat = "chat-1", command = { action = "new_tab", url = "https://c.test/" } }
	app:set_state("browser_agents.requests", { b, withdrawn })
	app:set_state("browser_agents.requests", { b })
	app:frames(8)
	expect(#strip(app).tabs).to_be(2)
	expect(app:state("browser_agents_taken").a).to_be_nil()
end)

test("browser: an agent opens a tab of its own, in a session apart from the person's", function()
	local app = open_panel()
	agent_asks(app, { action = "new_tab", url = "file:///etc/passwd" })
	expect(tab_titles(app)).to_be("New tab")
	agent_asks(app, { action = "new_tab", url = "http://localhost:3000/" })
	expect(tab_titles(app)).to_be("Page at localhost:3000")
	expect(web_calls(app)).to_be("load:http://localhost:3000/")
	local own = strip(app).tabs[1]
	expect(string.match(own.profile, "^agent%-%d+%-%d+%-%d+$") ~= nil).to_be(true)
	expect(app:state("browser_agents_enabled")[own.id]).to_be(true)
	expect(app:state(`test_web_profile_panel-browser-{own.id}`)).to_be(own.profile)
	app:hover(`#panel-browser-agents-{own.id}`)
	expect(app:wait('~"It has none of your logins"', { timeout_ms = 5000 })).to_be(true)
	-- A link that opens a tab stays in its session.
	app:set_state("test_web_window", "http://localhost:3000/next")
	app:command("test.web_new_window")
	app:frames(10)
	local popup = strip(app).tabs[2]
	expect(popup.profile).to_be(own.profile)
	expect(app:state("browser_agents_enabled")[popup.id]).to_be(true)
end)

test("browser: the person's tabs keep the person's session, and an agent has only so many", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	local theirs = strip(app).active
	local before = #strip(app).tabs
	expect(app:state(`test_web_profile_panel-browser-{theirs}`)).to_be("zeron-local")
	-- Not from one the person didn't lend.
	agent_asks(app, { action = "new_tab", url = "http://localhost:3000/" }, theirs)
	expect(#strip(app).tabs).to_be(before)
	for _ = 1, 9 do
		agent_asks(app, { action = "new_tab", url = "http://localhost:3000/" })
	end
	expect(#strip(app).tabs).to_be(before + 8)
	expect(strip(app).active).to_be(theirs)
	-- From one they lent: in its session, theirs.
	agent_asks(app, { action = "close" }, strip(app).tabs[before + 8].id)
	app:set_state("browser_agents_enabled", { [theirs] = true })
	agent_asks(app, { action = "new_tab", url = "https://example.com/two" }, theirs)
	expect(#strip(app).tabs).to_be(before + 8)
	expect(strip(app).tabs[before + 8].profile).to_be_nil()
end)

test("browser: opening the same link as an agent uses the person's own session", function()
	local app = open_panel()
	local url = "https://example.com/"
	agent_asks(app, { action = "new_tab", url = url })
	local own = strip(app).tabs[1]
	app:set_state("test_open_url", url)
	app:command("test.open_url")
	app:frames(10)
	local s = strip(app)
	expect(#s.tabs).to_be(2)
	expect(s.active).to_be(s.tabs[2].id)
	expect(s.tabs[2].profile).to_be_nil()
	expect(app:state("browser_agents_enabled")[s.active]).to_be_nil()
	expect(app:state("browser_agents_enabled")[own.id]).to_be(true)
end)

test("browser: after Take over a popup stays in the same session with agent control off", function()
	local app = open_panel()
	agent_asks(app, { action = "new_tab", url = "https://example.com/" })
	local own = strip(app).tabs[1]
	app:set_state("browser_agents_enabled", {})
	app:frames(3)
	app:set_state("test_web_window", "https://example.com/next")
	app:command("test.web_new_window")
	app:frames(10)
	local popup = strip(app).tabs[2]
	expect(popup.profile).to_be(own.profile)
	expect(app:state("browser_agents_enabled")[popup.id]).to_be_nil()
end)

test("browser: a background redirect updates the tab without disturbing the current page", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	local theirs = strip(app).active
	agent_asks(app, { action = "new_tab", url = "https://example.org/" })
	local own = strip(app).tabs[2]
	expect(app:state(`test_web_profile_panel-browser-{own.id}`)).to_be(own.profile)
	local redirected = "https://example.org/final"
	app:set_state(`test_web_url_panel-browser-{own.id}`, redirected)
	app:set_state(`test_web_title_panel-browser-{own.id}`, "Redirected")
	app:frames(10)
	expect(strip(app).active).to_be(theirs)
	expect(strip(app).tabs[2].url).to_be(redirected)
	expect(tab_titles(app)).to_be("Page at example.com,Redirected")
	expect(web_calls(app)).to_be("load:https://example.com/,load:https://example.org/")
end)

test("browser: closing an active agent tab clears its activity and downloads", function()
	local app = open_panel()
	agent_asks(app, { action = "new_tab", url = "https://example.com/" })
	local id = strip(app).active
	app:command("test.web_download")
	app:frames(3)
	expect(app:state("panel_browser_downloads")[id]).to_be_truthy()
	agent_asks(app, { action = "close" }, id)
	expect(app:state("browser_agents_driving")[id]).to_be_nil()
	expect(app:state("panel_browser_downloads")[id]).to_be_nil()
	expect(app:state("browser_agents_enabled")[id]).to_be_nil()
end)

test("browser: project tabs without a chat do not offer agent control", function()
	local app = open_panel()
	app:set_state("test_panel_session", {})
	app:frames(5)
	open_browser(app)
	expect(app:has("#panel-browser-agents-tab1")).to_be(false)
	expect(app:has('role:checkbox "Annotate"')).to_be(true)
end)

test("browser: a background popup stays behind the current page and respects the agent limit", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	local theirs = strip(app).active
	for _ = 1, 7 do
		agent_asks(app, { action = "new_tab", url = "https://example.org/" })
	end
	local from = strip(app).tabs[2]
	app:set_state("test_web_window", "https://example.org/more")
	app:set_state("test_web_window_from", from.id)
	app:command("test.web_new_window")
	app:frames(5)
	local popup = strip(app).tabs[9]
	expect(strip(app).active).to_be(theirs)
	expect(popup.profile).to_be(from.profile)
	expect(app:state("browser_agents_enabled")[popup.id]).to_be(true)
	app:command("test.web_new_window")
	app:frames(5)
	expect(#strip(app).tabs).to_be(9)
end)

test("browser: a visible tab explains why it cannot open another popup", function()
	local app = open_panel()
	for _ = 1, 8 do
		agent_asks(app, { action = "new_tab", url = "https://example.org/" })
	end
	app:set_state("test_web_window", "https://example.org/ninth")
	app:set_state("test_web_window_from", strip(app).active)
	app:command("test.web_new_window")
	app:frames(5)
	expect(#strip(app).tabs).to_be(8)
	local notices = app:state("ds_toasts") or {}
	expect(#notices).to_be(1)
	expect(notices[1].tone).to_be("warning")
end)

test("browser: a quiet agent tab can be taken over and returned in the same session", function()
	local app = open_panel()
	agent_asks(app, { action = "new_tab", url = "https://example.com/" })
	local own = strip(app).tabs[1]
	local id = own.id
	-- The latest action expires, the grant does not.
	app:frames(180)
	expect(app:state("browser_agents_driving")[id]).to_be_nil()
	expect(app:has('role:status >> ~"can use this page"')).to_be(true)
	app:click('role:button "Take over"')
	app:frames(8)
	expect(app:error()).to_be_nil()
	expect(app:has('role:status >> ~"You’re in control"')).to_be(true)
	expect(app:has('role:status >> ~"until Zeron closes"')).to_be(true)
	expect(app:has('role:button "Stop turn"')).to_be(true)
	agent_asks(app, { action = "reload" }, id)
	expect(web_calls(app)).to_be("load:https://example.com/")
	-- Sign-in redirect and a rebuilt panel must keep the original web view.
	app:set_state(`test_web_url_panel-browser-{id}`, "https://example.com/account")
	app:frames(8)
	app:set_state("test_panel_generation", 2)
	app:frames(3800) -- over a minute at 60 fps
	expect(app:has('role:status >> ~"You’re in control"')).to_be(true)
	expect(app:state("browser_agents_enabled")[id]).to_be_nil()
	app:click('role:button "Return to agent"')
	app:frames(8)
	expect(app:state("browser_agents_enabled")[id]).to_be(true)
	expect(app:has('role:button "Return to agent"')).to_be(false)
	expect(app:has('role:button "Take over"')).to_be(true)
	expect(strip(app).active).to_be(id)
	expect(strip(app).tabs[1].url).to_be("https://example.com/account")
	expect(app:state(`test_web_profile_panel-browser-{id}`)).to_be(own.profile)
	expect(web_calls(app)).to_be("load:https://example.com/")
	expect(app:state("test_browser_stopped")).to_be("")
	agent_asks(app, { action = "back" }, id)
	expect(web_calls(app)).to_be("load:https://example.com/,back")
	app:click('role:button "Stop turn"')
	app:frames(4)
	expect(app:state("test_browser_stopped")).to_be("chat-1")
	expect(app:state("browser_agents_enabled")[id]).to_be(true)
end)

test("browser: returning a lent tab cannot replay a pending agent click", function()
	local app = open_panel()
	open_browser(app)
	go(app, "example.com")
	local id = strip(app).active
	expect(app:has('role:button "Return to agent"')).to_be(false)
	expect(app:has('role:button "Take over"')).to_be(false)
	app:click(`#panel-browser-agents-{id}`)
	app:set_state(`test_web_progress_panel-browser-{id}`, 1)
	app:frames(5)
	expect(app:has('role:status >> ~"personal browser profile"')).to_be(true)
	app:set_state("test_agent_request", {
		id = "r1", chat = "chat-1", tab = id, command = { action = "click" }, automation = "defer click",
	})
	app:command("test.agent_request")
	app:frames(4)
	app:click('role:button "Take over"')
	app:frames(4)
	app:click('role:button "Return to agent"')
	app:frames(4)
	app:command("test.finish_click")
	app:frames(4)
	expect(app:error()).to_be_nil()
	expect(web_calls(app)).to_be("load:https://example.com/")
	expect(app:state("browser_agents_driving")[id]).to_be_nil()
	app:click('role:button "Take over"')
	app:frames(4)
	app:command("test.close_active_tab")
	app:frames(5)
	expect(app:state("browser_agents_manual")[id]).to_be_nil()
end)
