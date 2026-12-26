local PAGE = "#settings-page"
local NAV = "#settings-nav"

local function appearance(scheme: string): any
	local app = mount("shell_fixture.luau")
	app:resize(1200, 900)
	app:frames(30)
	app:command(`fixture.{scheme}`)
	app:frames(5)
	app:command("settings_stub.sign_in")
	app:command("shell.settings")
	app:frames(20)
	app:click(`{NAV} >> role:tab "Appearance"`)
	app:frames(30)
	return app
end

local function read(app: any): { [string]: any }
	app:command("settings_stub.read_theme")
	app:frames(2)
	return app:state("settings_stub_window_theme") or {}
end

local function muted(app: any): (string?, string?)
	local t = read(app)
	return t.secondary, t.tertiary
end

-- Every surface is opaque now, so muted text is the theme's own in both.
for _, scheme in { "light", "dark" } do
	test(`{scheme}: muted text and the page keep the theme's own colours, and nothing offers frosted glass`, function()
		local app = appearance(scheme)
		expect(muted(app)).to_be(nil)
		local t = read(app)
		expect(t.page_bg).to_be(nil)
		expect(t.page_edge).to_be(nil)
		expect(app:has(`{PAGE} >> role:switch "Frosted glass"`)).to_be(false)
		expect(app:has(`{PAGE} >> role:switch "Accent color throughout"`)).to_be(true)
	end)
end
