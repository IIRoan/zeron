-- Settings' pages: General, Appearance, Notifications and Profile (yours, your account included); Providers (this Mac's agents), Devices and Projects (the folders

local settings = require("@app/screens/shell/settings")
local route = require("@app/screens/shell/route")
local auth = require("@account/auth")
local search = require("@app/screens/settings/search")
local store = require("@app/screens/settings/store")
require("@app/screens/settings/chimes")

local general = require("@app/screens/settings/general")
local appearance = require("@app/screens/settings/appearance")
local activity_page = require("@app/screens/settings/activity")
local notifications = require("@app/screens/settings/notifications")
local profile = require("@app/screens/settings/profile")
local providers = require("@app/screens/settings/providers")
local mcp_page = require("@app/screens/settings/mcp")
local devices = require("@app/screens/settings/devices")
local projects_page = require("@app/screens/settings/projects")
local files = require("@app/screens/settings/files")
local browser = require("@app/screens/settings/browser")
local browser_history = require("@app/screens/settings/browser_history")
local shortcuts = require("@app/screens/settings/shortcuts")
local voice = require("@app/screens/settings/voice")
local appshots = require("@app/screens/settings/appshots")
local locale = require("@ds/locale")
local members = require("@app/screens/settings/members")
local about = require("@app/screens/settings/about")
local cloud_page = require("@app/screens/settings/cloud")
local billing_page = require("@app/screens/settings/billing")
local cloud = require("@account/cloud")

type Module = { ID: string, TITLE: string, view: () -> Node }

local function ahead(): string
	for _, id in settings.pages:peek() do
		if id == "plugins" or id == "archived" then
			return id
		end
	end
	return "archived"
end

local function add(m: Module, icon: string, group: string)
	settings.add {
		id = m.ID,
		title = m.TITLE,
		icon = icon,
		group = group,
		view = m.view,
		before = ahead(),
	}
end

add(general, "settings-minimalistic", "Personal")
add(appearance, "tuning", "Personal")
add(activity_page, "inbox", "Personal")
add(notifications, "bell", "Personal")
add(shortcuts, "keyboard", "Personal")
add(files, "folder", "Personal")
add(voice, "microphone", "Personal")
add(profile, "user-rounded", "Personal")
add(providers, "widget", "Devices")
add(mcp_page, "remote-server", "Devices")
add(devices, "laptop", "Devices")
add(projects_page, "folder-with-files", "Devices")
add(browser, "global", "Browser")
add(browser_history, "clock-circle", "Browser")
settings.add {
	id = about.ID,
	title = about.TITLE,
	icon = "info-square",
	group = "Zeron",
	view = about.view,
}

-- Shown only where they apply: Appshots are macOS's, an organization's members need an account.
local function own(id: string, module: Module, icon: string, group: string, applies: () -> boolean, terms: { any })
	settings.extra(id, function(): { any }
		return if applies() then { { id = module.ID, title = module.TITLE, icon = icon, group = group, view = module.view } } else {}
	end)
	ui.effect(function()
		if applies() then
			search.index(table.unpack(terms))
		else
			search.unindex(module.ID)
		end
	end)
end
own("appshots", appshots, "gallery", "Personal", function(): boolean
	local at = locale.platform()
	return at ~= "linux" and at ~= "windows"
end, appshots.INDEX)
own("members", members, "users-group-rounded", "Organization", function(): boolean
	return auth.state:get() == "signed_in"
end, members.INDEX)

settings.extra("cloud", function(): { any }
	if not cloud.offered() then
		return {}
	end
	return {
		{ id = cloud_page.ID, title = cloud_page.TITLE, icon = "cloud", group = "Cloud", view = cloud_page.view },
		{ id = billing_page.ID, title = billing_page.TITLE, icon = "wallet", group = "Cloud", view = billing_page.view },
	}
end)
ui.effect(function()
	if cloud.offered() then
		search.index(cloud_page.ID, ui.t("settings.cloud.title"), cloud_page.TERMS, cloud_page.ROWS)
		search.index(billing_page.ID, ui.t("settings.billing.title"), billing_page.TERMS, billing_page.ROWS)
	else
		search.unindex(cloud_page.ID)
		search.unindex(billing_page.ID)
	end
end)
local cloud_for = ui.state("settings_cloud_for", "")
ui.effect(function()
	local u = auth.user:get()
	if auth.state:get() == "signed_in" and u then
		if cloud_for:peek() ~= u.id or cloud.now:peek().phase == "unknown" then
			cloud_for:set(u.id)
			cloud.load()
		end
	elseif cloud_for:peek() ~= "" then
		cloud_for:set("")
		cloud.forget()
	end
end)

settings.head(search.Field, {
	replaces = function(): boolean
		return search.query:get() ~= ""
	end,
})

ui.effect(function()
	local r = route.current:get()
	if r.name == "settings" and r.page == "account" then
		search.open({ page = "profile", key = "email", title = "", where = "", score = 0 })
	end
end)

local asked_me = ui.state("settings_me_asked_for", "")
ui.effect(function()
	local u = auth.user:get()
	if u and asked_me:peek() ~= u.id then
		asked_me:set(u.id)
		store.load_me()
	end
end)

ui.effect(function()
	if auth.state:get() == "signed_out" then
		store.forget()
	end
end)

return {}
