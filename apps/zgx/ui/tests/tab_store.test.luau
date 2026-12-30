local store = require("../screens/panel/tab_store")

local function kinds(s: any): string
	local out = {}
	for _, t in if s then s.tabs else {} do
		table.insert(out, t.kind)
	end
	return table.concat(out, ",")
end

test("a chat with only temporary pages does not evict saved tabs", function()
	local sessions = {}
	for i = 1, store.KEEP do
		sessions[`chat:{i}`] = { tabs = { { id = `tab{i}`, kind = "files" } }, visited = {}, at = i }
	end
	sessions["chat:agent"] = { tabs = { { id = "tab900", kind = "browser", profile = "agent-0-0-1" } }, visited = {}, at = store.KEEP + 1 }
	local saved = store.saved(sessions)
	expect(saved["chat:agent"]).to_be_nil()
	expect(saved["chat:1"]).never.to_be_nil()
end)

test("a chat's tabs are kept without what only this run knows; the launcher and what was never sent aren't", function()
	local saved = store.saved({
		["chat:a"] = {
			tabs = {
				{ id = "tab1", kind = "terminal", terminal = "t1", device = "mac", command = "attach t1", claim = "c" },
				{ id = "tab2", kind = "side_chat", chat = "unsent" },
				{ id = "tab3", kind = "launcher" },
				{ id = "tab4", kind = "files", path = "src/a.ts" },
				{ id = "tab6", kind = "browser", url = "https://example.com", profile = "agent-1-a" },
			},
			active = "tab3",
			visited = { "tab3", "tab4", "tab1" },
			at = 5,
		},
		["chat:b"] = { tabs = { { id = "tab5", kind = "launcher" } }, active = "tab5", visited = {}, at = 6 },
	}, function(tab: any): boolean
		return tab.chat == "unsent"
	end)
	expect(kinds(saved["chat:a"])).to_be("terminal,files")
	expect(saved["chat:a"].active).to_be("tab4")
	expect(saved["chat:a"].tabs[1].terminal).to_be("t1")
	expect(saved["chat:a"].tabs[1].command).to_be_nil()
	expect(saved["chat:b"]).to_be_nil()
end)

test("what was kept comes back: a terminal to be looked for, the next tab's number past them all", function()
	local back, free = store.restored({
		["chat:a"] = {
			tabs = { { id = "tab7", kind = "terminal", terminal = "t1" }, { id = "tab3", kind = "plugin", plugin = "git", plugin_kind = "changes" } },
			active = "tab3",
			visited = { "tab3", "gone" },
		},
	})
	expect(kinds(back["chat:a"])).to_be("terminal,plugin")
	expect(back["chat:a"].tabs[1].restored).to_be(true)
	expect(back["chat:a"].tabs[2].restored).to_be_nil()
	expect(#back["chat:a"].visited).to_be(1)
	expect(free).to_be(8)
end)

test("a broken store gives what is whole and drops the rest", function()
	local back, free = store.restored({
		["chat:a"] = { tabs = { { id = "tab1", kind = "plugin" }, { id = "tab2", kind = "side_chat" }, "x", { kind = "files" } } },
		["chat:b"] = { tabs = { { id = "tab4", kind = "files" }, { id = "tab4", kind = "browser" } }, active = "tab9" },
		["chat:c"] = 3,
	} :: any)
	expect(back["chat:a"]).to_be_nil()
	expect(back["chat:c"]).to_be_nil()
	expect(kinds(back["chat:b"])).to_be("files")
	expect(back["chat:b"].active).to_be("tab4")
	expect(free).to_be(5)
	expect((store.restored(nil))["x"]).to_be_nil()
end)

test("the chats used longest ago go first past what is kept", function()
	local sessions = {}
	for i = 1, store.KEEP + 3 do
		sessions[`chat:{i}`] = { tabs = { { id = `tab{i}`, kind = "files" } }, active = `tab{i}`, visited = {}, at = i }
	end
	local saved = store.saved(sessions)
	expect(saved["chat:3"]).to_be_nil()
	expect(saved["chat:4"]).never.to_be_nil()
end)

test("reopening an action keeps its result in memory only, even before a terminal id arrives", function()
	local tab = { id = "tab1", kind = "terminal", run = { action = "import" }, result = { output = "sensitive", code = 0 } }
	local reopened = store.reopen(tab, "tab2")
	expect(reopened.ended).to_be(true)
	expect(reopened.result.code).to_be(0)
	expect(store.saved({ a = { tabs = { reopened }, visited = {} } }).a).to_be_nil()
	local restarted = store.again(reopened, "tab3")
	expect(restarted.ended).to_be_nil()
	expect(restarted.result).to_be_nil()
	expect(restarted.run.action).to_be("import")
end)

test("an explicit restart opens a new terminal", function()
	local again = store.again({ id = "tab1", kind = "terminal", terminal = "t1", title = "dev", run = { action = "dev" }, command = "attach" }, "tab9")
	expect(again.id).to_be("tab9")
	expect(again.terminal).to_be_nil()
	expect(again.title).to_be("dev")
	expect(again.run.action).to_be("dev")
end)

test("a tab's id is its own in the whole window, one an agent opened before too", function()
	local back, free = store.restored({
		["chat:a"] = { tabs = { { id = "agent1", kind = "browser", url = "https://a.test" }, { id = "tab3", kind = "files" } }, active = "agent1", visited = { "tab3", "agent1" } },
		["chat:b"] = { tabs = { { id = "agent1", kind = "browser", url = "https://b.test" }, { id = "tab3", kind = "files" } }, active = "tab3", visited = {} },
	} :: any)
	local seen = {}
	for _, key in { "chat:a", "chat:b" } do
		for _, t in back[key].tabs do
			expect(seen[t.id]).to_be_nil()
			expect(string.match(t.id, "^tab%d+$")).never.to_be_nil()
			expect((tonumber(string.sub(t.id, 4)) or free) < free).to_be(true)
			seen[t.id] = true
		end
	end
	expect(back["chat:a"].active).to_be(back["chat:a"].tabs[1].id)
	expect(back["chat:a"].visited[2]).to_be(back["chat:a"].tabs[1].id)
	expect(back["chat:b"].active).to_be(back["chat:b"].tabs[2].id)
end)

test("a Files tab keeps the file it shows beside the one it was opened on", function()
	local saved = store.saved({ ["chat:a"] = { tabs = { { id = "tab1", kind = "files", path = "a.md", file = "b.md" } }, active = "tab1", visited = {}, at = 1 } } :: any)
	local tab = (store.restored(saved))["chat:a"].tabs[1]
	expect(tab.path).to_be("a.md")
	expect(tab.file).to_be("b.md")
end)

test("a terminal's history preference is per id and its snapshot stays out of panel_tabs", function()
	local tab = { id = "tab1", kind = "terminal", terminal = "old", history = true, result = { output = "sensitive", cwd = "/private" } }
	local saved = store.saved({ a = { tabs = { tab }, visited = {} } })
	expect(saved.a.tabs[1].history).to_be(true)
	expect(saved.a.tabs[1].result).to_be_nil()
	expect(store.again(tab, "tab2").history).to_be_nil()
	expect(store.reopen(tab, "tab2").history).to_be_nil()
end)
