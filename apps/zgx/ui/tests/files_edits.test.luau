-- Unsaved edits: they are the file's words, whatever shows them, and nothing but letting them go loses them.
local DOT = '#panel-strip >> role:img "Unsaved changes"'
local ASKED = '"It has unsaved changes. Closing the tab lets them go."'

local function eventually(app: any, ok: () -> boolean): boolean
	for _ = 1, 200 do
		if ok() then
			return true
		end
		app:wait('"never shown, only waited past"', { timeout_ms = 50 })
	end
	return ok()
end
local function pause(app: any, ms: number)
	app:wait('"never shown, only waited past"', { timeout_ms = ms })
end
local function shows(app: any, target: string): boolean
	return app:wait(target, { timeout_ms = 15000 })
end

-- (Under the pointer a tab shows its × there.)
local function dotted(app: any): boolean
	app:hover("#outside")
	app:frames(5)
	return app:has(DOT)
end

-- The panel, docs/guide.md in its Files tab, on its preview.
local function open_guide(): any
	local app = mount("panel_fixture.luau")
	app:resize(900, 640)
	app:frames(10)
	expect(shows(app, "#panel-empty")).to_be(true)
	app:click("#panel-open-files")
	expect(shows(app, 'role:treeitem "long.txt"')).to_be(true)
	app:command("disk_md_links")
	expect(shows(app, 'role:treeitem "docs"')).to_be(true)
	app:click('role:treeitem "docs"')
	expect(shows(app, 'role:treeitem "guide.md"')).to_be(true)
	app:frames(30)
	app:click('role:treeitem "guide.md"')
	expect(shows(app, 'role:checkbox "Done"')).to_be(true)
	pause(app, 400)
	return app
end
local SOURCE = 'role:textbox "guide.md"'
local function type_source(app: any, text: string)
	app:click('role:radio "Source"')
	expect(shows(app, SOURCE)).to_be(true)
	pause(app, 300)
	app:type(SOURCE, text)
	app:frames(5)
end

test("edits typed in Source outlive the preview, another tab and another chat, and closing asks", function()
	local app = open_guide()
	type_source(app, "Mine ")
	expect(dotted(app)).to_be(true)
	app:click('role:radio "Preview"')
	expect(shows(app, 'role:checkbox "Done"')).to_be(true)
	app:frames(30)
	expect(dotted(app)).to_be(true)

	app:click('role:button "New tab"')
	expect(shows(app, "#panel-empty")).to_be(true)
	pause(app, 500)
	expect(dotted(app)).to_be(true)
	app:click('#panel-strip >> role:tab "guide.md"')
	expect(shows(app, 'role:button "Save"')).to_be(true)
	pause(app, 500)
	expect(dotted(app)).to_be(true)

	app:set_state("test_panel_session", { id = "chat-2", cwd = "/proj" })
	pause(app, 500)
	app:set_state("test_panel_session", { id = "chat-1", cwd = "/proj" })
	expect(shows(app, '#panel-strip >> role:tab "guide.md"')).to_be(true)
	pause(app, 500)
	expect(dotted(app)).to_be(true)
	app:click('role:radio "Source"')
	expect(shows(app, SOURCE)).to_be(true)
	expect(app:text(SOURCE)).to_contain("Mine ")

	app:click('role:radio "Preview"')
	expect(shows(app, 'role:checkbox "Done"')).to_be(true)
	app:command("test.close_active_tab")
	expect(shows(app, ASKED)).to_be(true)
end)

test("a task ticked in the preview is an edit: it has its dot, and ⌘S writes it from there", function()
	local app = open_guide()
	expect(dotted(app)).to_be(false)
	app:click('role:checkbox "Done"[1]')
	app:frames(20)
	expect(dotted(app)).to_be(true)
	expect(app:has('role:button "Save"')).to_be(true)
	app:key("cmd+s")
	expect(eventually(app, function(): boolean
		return string.find(app:state("test_files_calls"), "write:docs/guide.md", 1, true) ~= nil and not dotted(app)
	end)).to_be(true)
	expect(app:state("test_files_written")).to_contain("- [x] Write it")
	pause(app, 500)
	expect(dotted(app)).to_be(false)
	-- Another, after Source was looked at: its own words, not the closed editor's.
	app:click('role:radio "Source"')
	expect(shows(app, SOURCE)).to_be(true)
	app:click('role:radio "Preview"')
	expect(shows(app, 'role:checkbox "Done"')).to_be(true)
	pause(app, 300)
	app:click('role:checkbox "Done"[2]')
	app:frames(20)
	app:key("cmd+s")
	expect(eventually(app, function(): boolean
		return string.find(app:state("test_files_written"), "- [ ] Plan it", 1, true) ~= nil
	end)).to_be(true)
	expect(app:state("test_files_written")).to_contain("- [x] Write it")
end)

test("a save that doesn't land leaves the edits unsaved, their tab showing or not", function()
	local app = open_guide()
	app:click('role:checkbox "Done"[1]')
	app:frames(20)
	app:set_state("test_files_refuse", true)
	app:click('role:button "Save"')
	expect(eventually(app, function(): boolean
		return string.find(app:state("test_files_calls"), "write:docs/guide.md", 1, true) ~= nil and dotted(app)
	end)).to_be(true)
	app:click('role:button "Save"')
	app:click('role:button "New tab"')
	pause(app, 600)
	expect(dotted(app)).to_be(true)
	app:click('#panel-strip >> role:tab "guide.md"')
	expect(shows(app, 'role:button "Save"')).to_be(true)
	app:set_state("test_files_refuse", false)
	app:click('role:button "Save"')
	expect(eventually(app, function(): boolean
		return not dotted(app)
	end)).to_be(true)
	expect(app:state("test_files_written")).to_contain("- [x] Write it")
end)

test("changed on disk under edits made in the preview: it asks, and keeps them", function()
	local app = open_guide()
	app:click('role:checkbox "Done"[1]')
	app:frames(20)
	app:command("disk_md_edit")
	expect(shows(app, '"Changed on disk"')).to_be(true)
	expect(dotted(app)).to_be(true)
	expect(app:has('"Guide"')).to_be(true)
	app:click('role:button "New tab"')
	pause(app, 500)
	app:command("test.close_active_tab")
	pause(app, 300)
	app:click('#panel-strip >> role:tab "guide.md"')
	expect(shows(app, '"Changed on disk"')).to_be(true)
	app:click('role:button "Reload"')
	expect(shows(app, '"Elsewhere"')).to_be(true)
	expect(eventually(app, function(): boolean
		return not dotted(app)
	end)).to_be(true)
end)

test("a file renamed under edits takes them along", function()
	local app = open_guide()
	app:click('role:checkbox "Done"[1]')
	app:frames(20)
	app:command("disk_md_rename")
	expect(shows(app, '#panel-strip >> role:tab "manual.md"')).to_be(true)
	pause(app, 500)
	expect(dotted(app)).to_be(true)
	app:click('role:button "Save"')
	expect(eventually(app, function(): boolean
		return string.find(app:state("test_files_calls"), "write:docs/manual.md", 1, true) ~= nil and not dotted(app)
	end)).to_be(true)
	expect(app:state("test_files_written")).to_contain("- [x] Write it")
end)

test("edits are written down as they are made, for the next launch; let go, they are forgotten", function()
	local app = open_guide()
	type_source(app, "Mine ")
	expect(eventually(app, function(): boolean
		local kept = app:state("files_drafts")["here:/proj"]
		return kept ~= nil and kept["docs/guide.md"] ~= nil and string.find(kept["docs/guide.md"].text, "Mine ", 1, true) ~= nil
	end)).to_be(true)
	app:command("test.close_active_tab")
	expect(shows(app, ASKED)).to_be(true)
	pause(app, 400)
	app:click('role:button "Close tab"')
	pause(app, 800)
	expect(app:state("files_drafts")["here:/proj"]).to_be_nil()
	app:click("#panel-open-files")
	expect(shows(app, 'role:treeitem "guide.md"')).to_be(true)
	app:click('role:treeitem "guide.md"')
	expect(shows(app, 'role:checkbox "Done"')).to_be(true)
	expect(dotted(app)).to_be(false)
end)

test("the next launch opens a file with the edits it had, and says when the disk has moved on", function()
	local app = mount("files_fixture.luau")
	app:resize(900, 600)
	app:frames(30)
	expect(shows(app, 'role:treeitem "src"')).to_be(true)
	app:set_state("files_drafts", { ["here:/other"] = { ["readme.txt"] = { text = "mine\n", base = "as it was\n" } } })
	app:set_state("test_files_session", { id = "chat-3", cwd = "/other" })
	expect(shows(app, 'role:treeitem "readme.txt"')).to_be(true)
	app:frames(30)
	app:click('role:treeitem "readme.txt"')
	expect(shows(app, '"Changed on disk"')).to_be(true)
	expect(shows(app, 'role:textbox "readme.txt"')).to_be(true)
	expect(app:text('role:textbox "readme.txt"')).to_contain("mine")
end)
