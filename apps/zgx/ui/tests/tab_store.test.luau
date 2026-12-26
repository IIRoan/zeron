local store = require("../screens/panel/tab_store")

local function kinds(s: any): string
	local out = {}
	for _, t in if s then s.tabs else {} do
		table.insert(out, t.kind)
	end
	return table.concat(out, ",")
end

test("a chat's tabs are kept without what only this run knows; the launcher and what was never sent aren't", function()
	local saved = store.saved({
		["chat:a"] = {
			tabs = {
				{ id = "tab1", kind = "terminal", terminal = "t1", device = "mac", command = "attach t1", claim = "c" },
				{ id = "tab2", kind = "side_chat", chat = "unsent" },
				{ id = "tab3", kind = "launcher" },
				{ id = "tab4", kind = "files", path = "src/a.ts" },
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

test("a closed terminal's tab opens again with a new one", function()
	local again = store.again({ id = "tab1", kind = "terminal", terminal = "t1", title = "dev", run = { action = "dev" }, command = "attach" }, "tab9")
	expect(again.id).to_be("tab9")
	expect(again.terminal).to_be_nil()
	expect(again.title).to_be("dev")
	expect(again.run.action).to_be("dev")
end)
