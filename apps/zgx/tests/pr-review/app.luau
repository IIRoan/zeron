-- PR Review as it ships, over the plugin SDK, with this computer and GitHub
-- answered by `world`. `ui.state("fixture.view")`: "page" (Home, or the pull
-- request opened), or "tab" (beside a chat).
require("@ds").setup()
ui.shared("plugin.pr-review.locales", { en = require("./catalog") })
local world = require("./world")
local zeron = require("./zeron")("pr-review")

local rows: { [string]: any } = {}
local function done(value: any): any
	return { after = function(self: any, ok: any) ok(value); return self end }
end
zeron.store = function(key: string, default: any): any
	return ui.state(`fixture.store.{key}`, if world.stored and world.stored[key] ~= nil then world.stored[key] else default)
end
zeron.db = {
	exec = function(sql: string, params: any?): any
		if string.find(sql, "INSERT", 1, true) then rows[(params :: any)[1]] = { value = (params :: any)[2], at = (params :: any)[3] } end
		return done(true)
	end,
	query = function(_sql: string, params: any): any
		return done(if rows[params[1]] then { rows[params[1]] } else {})
	end,
}
local sessions, projects = ui.state("fixture.sessions", world.sessions), ui.state("fixture.projects", world.projects)
zeron.sessions = function(): any return sessions:get() end
zeron.projects = function(): any return projects:get() end
zeron.window = function(): any return { shown = true, active = true } end
zeron.on = function(): any return function() end end
zeron.every = function(_s: number, run: () -> ()): any world.watch = run; return function() end end
zeron.toast = function(text: string) table.insert(world.toasts, text) end
zeron.notify = function(n: any): any table.insert(world.toasts, n.title); return done(true) end
zeron.open = function(to: any) world.opened = to end
zeron.run = function(_program: string, args: { string }, opts: any): any
	local out = ""
	if args[1] == "remote" and world.remotes[opts.cwd] then
		out = `origin\thttps://github.com/{world.remotes[opts.cwd]}.git (fetch)\n`
	elseif args[1] == "rev-parse" then
		out = world.heads[opts.cwd] or "main"
	elseif args[1] == "worktree" then
		out = `worktree {opts.cwd}\0branch refs/heads/fix/sync\0\0`
	end
	return done({ status = 0, stdout = out, stderr = "" })
end

local auth: any = {
	token = function(): string? return "fixture" end,
	who = function(): any return { login = "ada" } end,
	rejected = function() end, sign_out = function() end,
	Card = function(): Node return ui.div {} end,
}
local pulls = require("./pulls")(zeron, auth)
local ask = require("./ask")(zeron, pulls)
local review = require("./review")(zeron, auth, pulls, ask, require("./viewer")(zeron, pulls))
world.review, world.pulls = review, pulls

local view = ui.state("fixture.view", world.view or "page")
local theme = ui.state("fixture.theme", "zeron-dark")
return ui.column {
	id = "root", w_full = true, h_full = true, bg = "$zeron.window",
	theme = function(): string return theme:get() end,
	ui.presence(function(): string return view:get() end, function(which: string): Node
		return if which == "tab" then review.Tab { url = world.pr.url } else review.Page {}
	end, { w_full = true, h_full = true }),
}
