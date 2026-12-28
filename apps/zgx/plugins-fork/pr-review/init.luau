--!strict
-- PR Review: a pull request, draft or not, reviewed full screen or beside
-- the chat you're in, as GitHub's own review reads (the GitHub plugin's
-- viewer, its Code tab GitHub's Files changed: Viewed boxes, every file in
-- one scroll, comments on a range of lines), and the code in it asked
-- about, highlighted or by its lines, of the chat that wrote it.
--
-- GitHub is asked with a token of yours (auth.luau), not gh, so private
-- repositories of any account you sign in with can be reviewed; it's kept
-- until you sign out.
--
--   - Its page in the sidebar: signing in, a pull request by its link, your
--     chats' pull requests, the ones you opened last; one full screen.
--   - A chat's panel home: its branch's pull request, to review beside it
--     or full screen.
--   - A chat's menu: Review pull request, full screen.

local zeron = require("./zeron")("pr-review")
local Auth = require("./auth")(zeron)
local pulls = require("./pulls")(zeron, Auth)
Auth.on_forget(pulls.forget)
local ask = require("./ask")(zeron, pulls)
local Viewer = require("./viewer")(zeron, pulls)
local review = require("./review")(zeron, Auth, pulls, ask, Viewer)
local PanelHome = require("@ds/panel_home")
local Badge = require("@ds/badge")
local IconButton = require("@ds/icon_button").IconButton

zeron.page {
	id = "review",
	title = zeron.t("page.title"),
	icon = "pull-request",
	build = function(_page: any): Node
		return review.Page {}
	end,
}

zeron.tab("pr-review", function(tab: any): Node
	local data = tab.data or {}
	return review.Tab { url = data.url, chat = data.session }
end)

-- A chat's panel home: its branch's pull request, beside the chat or full
-- screen. (Signed out, nothing: the page signs you in.)
local DetailsRow = ui.component(function(props: { session: string, cwd: string?, branch: string?, panel: any }): Node
	local pr = ui.use_state(nil :: any)
	ui.effect(function()
		if Auth.who() then
			review.pr_of_chat(props.cwd, props.branch):after(function(found: any)
				pr:set(found)
			end, function() end)
		end
	end)
	return ui.show(function(): boolean
		return pr:get() ~= nil and Auth.who() ~= nil
	end, ui.column {
		w_full = true,
		pt = "$zeron.list.gap",
		PanelHome.Row {
			id = "pr-review-panel-pr",
			icon = "pull-request",
			label = function(): string
				local now = pr:get()
				return if now then zeron.s("panel.review", { number = now.number }) else ""
			end,
			name = function(): string
				local now = pr:get()
				return if now then zeron.s("panel.review_named", { number = now.number, title = now.title or "" }) else ""
			end,
			on_click = function()
				local now = pr:peek()
				if now and props.panel then
					review.open_tab(props.panel, now, props.session)
				end
			end,
			trail = ui.row {
				shrink = 0,
				gap = "$space.1",
				items = "center",
				ui.presence(function(): string
					local now = pr:get()
					return if now then `{now.state}:{now.isDraft}:{now.number}` else ""
				end, function(): Node
					local now = pr:peek()
					if not now then
						return ui.div {}
					end
					local state = if now.isDraft then "draft" else string.lower(now.state or "open")
					return Badge.PullRequest { state = state :: any, number = now.number, size = "md" }
				end),
				IconButton {
					icon = "expand-arrows",
					label = zeron.s("review.full_screen"),
					size = "sm",
					tone = "quiet",
					on_click = function()
						local now = pr:peek()
						if now then
							review.open(now.url, props.session)
						end
					end,
				},
			},
		},
	})
end)

zeron.place {
	at = "slot:zeron.panel.details",
	after = function(): Node
		local details = zeron.context("panel_details")
		if not details or type(details.session) ~= "string" then
			return ui.div {}
		end
		return DetailsRow { session = details.session, cwd = details.cwd, branch = details.branch, panel = zeron.context("panel") }
	end,
}

-- Source control: under its commit line, the branch's pull request.
zeron.place { at = "slot:zeron-git.branch", after = require("./pr_row")(zeron, Auth, pulls, review) }

-- A chat's menu: its pull request, full screen.
zeron.menu {
	kind = "session",
	id = "review",
	label = zeron.s("menu.review"),
	run = function(s: any)
		local rec = zeron.sessions()[s.id]
		if not Auth.who() then
			zeron.open({ page = "pr-review/review" })
			return
		end
		review.pr_of_chat(rec and rec.cwd, rec and rec.branch):after(function(pr: any)
			if pr then
				review.open(pr.url, s.id)
			else
				zeron.toast(zeron.s("menu.no_pr"))
			end
		end, function(why: any)
			zeron.toast(tostring(why))
		end)
	end,
}
