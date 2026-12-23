--!strict
-- Your GitHub sign-in: a token of yours (a classic token with `repo`, or a
-- fine-grained one that can read and write the repositories' pull
-- requests), checked with GitHub as you sign in and kept in this plugin's
-- own store (`zeron.store`, Zeron's data folder) until you sign out. Only
-- api.github.com is sent it (the manifest's `network.hosts`).
--
--   auth.token()            the token, or nil (signed out)
--   auth.who()              in a build: { login, avatar }, or nil
--   auth.sign_in(token, done)  checked, then kept; `done(why?)`
--   auth.sign_out()         forgotten
--   auth.rejected()         GitHub said no to it: kept, but asked again

local Button = require("@ds/button")
local TextField = require("@ds/text_field")
local Text = require("@ds/text")
local git = require("@ds/git")
local Notice = require("./fork_notice")

-- Where a token is made: a classic one, its scopes ticked for pull requests
-- in private repositories and the organizations you're in.
local NEW_TOKEN = "https://github.com/settings/tokens/new?scopes=repo,read:org&description=Zeron%20PR%20Review"

return function(zeron: any)
	local M = {}
	local kept = zeron.store("auth", {} :: any)
	-- GitHub refused the token kept (revoked, expired): sign in again.
	local refused = ui.state("pr-review.auth.refused", false)
	local forget_hooks: { () -> () } = {}

	function M.token(): string?
		local t = (kept:peek() or {}).token
		return if type(t) == "string" and t ~= "" then t else nil
	end

	function M.who(): { login: string, avatar: string? }?
		local now = kept:get() or {}
		if type(now.token) ~= "string" or now.token == "" or refused:get() then
			return nil
		end
		return { login = now.login or "", avatar = now.avatar }
	end

	function M.rejected()
		refused:set(true)
	end

	function M.on_forget(fn: () -> ())
		table.insert(forget_hooks, fn)
	end

	function M.sign_out()
		kept:set({})
		refused:set(false)
		for _, fn in forget_hooks do
			fn()
		end
	end

	function M.sign_in(token: string, done: (why: string?) -> ())
		token = string.gsub(token, "^%s+", "")
		token = string.gsub(token, "%s+$", "")
		if token == "" or string.find(token, "%s") then
			done(zeron.s("auth.not_a_token"))
			return
		end
		ui.fetch("https://api.github.com/user", {
			headers = {
				Authorization = `Bearer {token}`,
				Accept = "application/vnd.github+json",
				["X-GitHub-Api-Version"] = "2022-11-28",
				["User-Agent"] = "Zeron-PR-Review",
			},
		}):after(function(r: any)
			local user = r and r.json
			if r and r.status == 200 and type(user) == "table" and type(user.login) == "string" then
				-- (Another account's answers kept go first.)
				local before = (kept:peek() or {}).login
				if before and before ~= user.login then
					for _, fn in forget_hooks do
						fn()
					end
				end
				kept:set({ token = token, login = user.login, avatar = user.avatar_url, scopes = r.headers and r.headers["x-oauth-scopes"] or nil, at = os.time() })
				refused:set(false)
				done(nil)
			elseif r and r.status == 401 then
				done(zeron.s("auth.bad_token"))
			else
				done(if type(user) == "table" and user.message then tostring(user.message) else zeron.s("gh.no_answer"))
			end
		end, function(err: any)
			done(tostring(if type(err) == "table" and err.message then err.message else err))
		end)
	end

	-- The sign-in card: what it's for, where a token is made, the field.
	M.Card = ui.component(function(_props: {}): Node
		local value = ui.use_state("")
		local busy = ui.use_state(false)
		local failed = ui.use_state(nil :: string?)
		local function go()
			if busy:peek() then
				return
			end
			busy:set(true)
			failed:set(nil)
			M.sign_in(value:peek(), function(why: string?)
				busy:set(false)
				if why then
					failed:set(why)
				else
					value:set("")
				end
			end)
		end
		return ui.column { id = "pr-review-sign-in", w_full = true, max_w = 520, git.frame { padded = true, ui.column {
			w_full = true,
			gap = "$space.4",
			Text { zeron.t("auth.title"), style = "title" },
			ui.text { zeron.t(if refused:peek() then "auth.again" else "auth.body"), wrap = true, color = "$text.secondary", text_size = "$font.size.sm" },
			ui.row {
				gap = "$space.2",
				items = "center",
				Button {
					zeron.t("auth.make_token"),
					tone = "secondary",
					size = "sm",
					on_click = function()
						zeron.open_url(NEW_TOKEN)
					end,
				},
				ui.text { zeron.t("auth.make_token_hint"), wrap = true, grow = 1, min_w = 0, color = "$text.tertiary", text_size = "$font.size.xs" },
			},
			TextField {
				value = value,
				placeholder = "ghp_… or github_pat_…",
				label = zeron.s("auth.token"),
				password = true,
				w_full = true,
				on_commit = function()
					go()
				end,
			},
			ui.row {
				w_full = true,
				justify = "end",
				items = "center",
				gap = "$space.2",
				Notice {
					id = "pr-review-sign-in-problem",
					items = function(): { Notice.Item }
						local why = failed:get()
						return if why
							then { {
								title = zeron.s("auth.failed"),
								body = why,
								dismiss = function()
									failed:set(nil)
								end,
							} }
							else {}
					end,
					eager = true,
				},
				Button {
					function(): string
						return zeron.s(if busy:get() then "auth.checking" else "auth.sign_in")
					end,
					disabled = function(): boolean
						return busy:get() or string.match(value:get(), "%S") == nil
					end,
					on_click = go,
				},
			},
			ui.text { zeron.t("auth.kept"), wrap = true, color = "$text.tertiary", text_size = "$font.size.xs" },
		} } }
	end)

	return M
end
