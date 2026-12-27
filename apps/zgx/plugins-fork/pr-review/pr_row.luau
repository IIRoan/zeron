--!strict
-- Source control's line for the branch's pull request, in the slot under its
-- commit line: open one, or review the one there is. Signed out it says
-- nothing: whether the branch has one isn't known.

local Button = require("@ds/button")
local Icon = require("@ds/icon")
local FadeText = require("@ds/fade_text")

local function repository(url: any): string?
	if type(url) ~= "string" then
		return nil
	end
	local owner, name = string.match(url, "github[%w%-]*%.com[:/]([^/]+)/([^/]+)$")
	return if owner and name then `{owner}/{(string.gsub(name, "%.git$", ""))}` else nil
end

local function encoded(s: string): string
	return (string.gsub(s, "[^%w%-%._~/]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end))
end

local M = {}

-- GitHub's page that opens a pull request for a branch pushed ahead of its base.
function M.compare_url(b: any): string?
	local repo = repository(b.remote_url)
	if not repo or not b.branch or not b.upstream or (b.base_ahead or 0) <= 0 then
		return nil
	end
	local base = if b.base then string.match(b.base, "^[^/]+/(.+)$") or b.base else "main"
	if base == b.branch then
		return nil
	end
	return `https://github.com/{repo}/compare/{encoded(base)}...{encoded(b.branch)}?expand=1`
end

function M.new(zeron: any, Auth: any, review: any): () -> Node
	return function(): Node
		local branch = zeron.live("git_branch")
		local pr = ui.use_state(nil :: any)
		-- (`known`: the branch whose answer `pr` is; until then neither shows.)
		local known = ui.use_state("")
		local function key(): string
			local b = branch()
			return if type(b) == "table" and b.cwd and b.branch then `{b.cwd}|{b.branch}|{b.pushed == true}` else ""
		end
		ui.effect(function()
			local asked = key()
			local b = branch()
			if asked == "" or not Auth.who() or (b.device and b.device ~= "" and b.remote_url == nil) then
				return
			end
			review.pr_of_chat(b.cwd, b.branch):after(function(found: any)
				if key() == asked then
					ui.batch(function()
						pr:set(found)
						known:set(asked)
					end)
				end
			end, function() end)
		end)
		local function which(): string?
			if not Auth.who() or known:get() == "" or known:get() ~= key() then
				return nil
			end
			if pr:get() then
				return "pr"
			end
			return if M.compare_url(branch()) then "create" else nil
		end
		return ui.presence(which, function(kind: string): Node
			local function row(icon: string, ink: string, words: () -> string, note: () -> string, action: Node): Node
				return ui.row {
					id = "pr-review-branch",
					w_full = true,
					h = "$zeron.size.row",
					pl = "$space.2",
					pr = ui.raw(2, "a 24 button in a 28 row"),
					gap = "$space.2",
					items = "center",
					rounded = "$radius.md",
					bg = "$hover",
					ui.div { shrink = 0, color = ink, Icon { name = icon :: any, size = 16 } },
					FadeText { words, literal = true, shrink = 1, text_size = "$font.size.sm", color = "$text.primary" },
					ui.text { note, literal = true, grow = 1, min_w = 0, truncate = true, text_size = "$font.size.sm", color = "$text.tertiary" },
					action,
				}
			end
			if kind == "pr" then
				local now = pr:peek()
				local state = if now.isDraft then "draft" else string.lower(now.state or "open")
				return row("pull-request", `$zeron.pr.{state}`, function(): string
					return `#{now.number} {now.title or ""}`
				end, function(): string
					return ""
				end, Button {
					zeron.t("branch.review"),
					id = "pr-review-branch-review",
					size = "sm",
					tone = "ghost",
					on_click = function()
						review.open(now.url, (branch() or {}).session)
					end,
				})
			end
			return row("pull-request", "$text.tertiary", function(): string
				return zeron.s("branch.none")
			end, function(): string
				local b = branch() or {}
				return zeron.s("branch.ahead", { n = b.base_ahead or 0, base = b.base or "" })
			end, Button {
				zeron.t("branch.create"),
				id = "pr-review-branch-create",
				size = "sm",
				tone = "secondary",
				on_click = function()
					local url = M.compare_url(branch())
					if url then
						zeron.open_url(url)
					end
				end,
			})
		end, { w_full = true })
	end
end

return M
