local function rect(app: any, target: string): { x: number, y: number, w: number, h: number }
	local x, y, w, h = (app:tree(target):match("[^\n]+") :: string):match(" (%-?[%d%.]+),(%-?[%d%.]+) ([%d%.]+)x([%d%.]+)")
	return { x = tonumber(x) :: number, y = tonumber(y) :: number, w = tonumber(w) :: number, h = tonumber(h) :: number }
end
local function rest(app: any)
	app:wait("#never-shown", { timeout_ms = 500 })
	app:frames(30)
end

test("a message stands over the message box it would cover, and in the corner once that is clear", function()
	local app = mount("toast_clear_fixture.luau")
	app:resize(800, 600)
	app:frames(10)
	app:command("say")
	rest(app)
	local note, box = rect(app, "role:alert"), rect(app, "#box")
	expect(note.y + note.h <= box.y).to_be(true)
	-- A new chat's box, in the middle.
	app:set_state("test_box_top", 200)
	rest(app)
	note = rect(app, "role:alert")
	expect(note.y + note.h).to_be(600 - 16)
	-- The terminal opened under it: a few messages reach the box.
	app:set_state("test_box_top", 400)
	rest(app)
	note, box = rect(app, "role:alert"), rect(app, "#box")
	expect(note.y + note.h <= box.y or note.y >= box.y + box.h).to_be(true)
	-- Another pane's, beside the message.
	app:set_state("test_box_top", 440)
	app:set_state("test_box_left", -300)
	rest(app)
	note = rect(app, "role:alert")
	expect(note.y + note.h).to_be(600 - 16)
	expect(app:error()).to_be_nil()
end)
