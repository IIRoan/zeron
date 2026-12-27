--!strict

local Changes = require("./ui/git_changes")
local git = require("./ui/git")
local Badge = require("@ds/badge")
local EmptyState = require("@ds/empty_state")
local Button = require("@ds/button")
local Tooltip = require("@ds/tooltip")
local people = require("@ds/people")
local skeleton = require("@ds/skeleton")
local control = require("@ds/control")

local function when_whole(at: number): string
	local day = (string.gsub(os.date("%d", at) :: string, "^0", ""))
	return `{os.date("%a", at)}, {os.date("%b", at)} {day}, {os.date("%Y %H:%M", at)}`
end

type Ref = { kind: string, name: string }
local function refs_of(raw: { string }?, remotes: { string }?): { Ref }
	local out: { Ref } = {}
	local remote: { [string]: boolean }? = nil
	if remotes then
		remote = {}
		for _, r in remotes do
			(remote :: { [string]: boolean })[r] = true
		end
	end
	local function is_remote(r: string): boolean
		return if remote then remote[r] == true else string.find(r, "/", 1, true) ~= nil
	end
	local locals: { [string]: boolean } = {}
	for _, r in raw or {} do
		local head = string.match(r, "^HEAD %-> (.+)$")
		if head then
			locals[head] = true
		elseif r ~= "HEAD" and not string.match(r, "^tag: ") and not is_remote(r) then
			locals[r] = true
		end
	end
	for _, r in raw or {} do
		local head = string.match(r, "^HEAD %-> (.+)$")
		local tag = string.match(r, "^tag: (.+)$")
		if head then
			table.insert(out, 1, { kind = "head", name = head })
		elseif tag then
			table.insert(out, { kind = "tag", name = tag })
		elseif r == "HEAD" then
			continue
		else
			local remote_of = if is_remote(r) then string.match(r, "^[^/]+/(.+)$") else nil
			if remote_of and locals[remote_of] then
				continue
			end
			table.insert(out, { kind = if is_remote(r) then "remote" else "branch", name = r })
		end
	end
	return out
end

return function(zeron: any, Repo: any, words: any)
	local function chip(r: Ref, max_w: number?): Node
		if r.kind == "head" then
			return Badge.Badge { r.name, icon = "git-branch", tone = "accent", max_w = max_w, tooltip = zeron.s("history.ref_head", { name = r.name }), tooltip_delay = 350 }
		elseif r.kind == "tag" then
			return Badge.Badge { r.name, icon = "tag", tone = "warning", max_w = max_w, tooltip = zeron.s("history.ref_tag", { name = r.name }), tooltip_delay = 350 }
		elseif r.kind == "remote" then
			return Badge.Badge { r.name, icon = "cloud", tone = "info", max_w = max_w, tooltip = zeron.s("history.ref_remote", { name = r.name }), tooltip_delay = 350 }
		end
		return Badge.Badge { r.name, icon = "git-branch", max_w = max_w, tooltip = zeron.s("history.ref_branch", { name = r.name }), tooltip_delay = 350 }
	end
	local function more_badge(refs: { Ref }, hidden: number): Node
		local lines: { string } = {}
		for i = #refs - hidden + 1, #refs do
			local r = refs[i]
			local kind = if r.kind == "tag" then "tag" elseif r.kind == "remote" then "remote" else "branch"
			table.insert(lines, zeron.s(`history.ref_line.{kind}`, { name = r.name }))
		end
		return Badge.Badge {
			`+{hidden}`,
			class = "git-ref-more",
			tooltip = table.concat(lines, "\n"),
			tooltip_delay = 350,
			label = zeron.s("history.ref_more", { n = hidden }),
		}
	end

	local function chips(raw: { string }?, most: number?, remotes: { string }?): { Node }
		local refs = refs_of(raw, remotes)
		local keep = most or 2
		local out: { Node } = {}
		for i, r in refs do
			if i > keep then
				table.insert(out, more_badge(refs, #refs - keep))
				break
			end
			table.insert(out, chip(r))
		end
		return out
	end

	local function given(c: any, model: any): any
		local s = model.status:peek()
		return {
			sha = c.sha,
			subject = c.subject,
			author = c.author,
			email = c.email,
			at = c.at,
			parents = c.parents,
			refs = c.refs,
			remote_url = s and s.remote_url,
			session = model.id,
		}
	end

	local function face(c: any, size: number): Node
		-- (A commit known by its id alone, a parent opened by its id, has
		-- no author: its id stands in for the face's seed.)
		local who, email = c.author or "", c.email or ""
		return ui.div {
			class = "git-commit-face",
			provide = { git_face = size },
			relative = true,
			shrink = 0,
			w = size,
			h = size,
			tooltip = Tooltip { if email ~= "" then `{who} <{email}>` else who },
			people.face({ id = if email ~= "" then email elseif who ~= "" then who else c.sha, name = who }, size),
			ui.div { absolute = true, left = 0, top = 0, w = size, h = size, zeron.slot("commit.face", { w = size, h = size }) },
		}
	end

	local function sha_chip(sha: string): Node
		local copied = ui.use_state(false)
		return ui.row {
			id = "git-commit-sha",
			role = "button",
			label = zeron.s("history.copy_sha"),
			tooltip = Tooltip { zeron.t("history.copy_sha") },
			focusable = true,
			cursor = "pointer",
			shrink = 0,
			h = 20,
			px = "$space.1",
			gap = "$space.1",
			items = "center",
			rounded = "$radius.md",
			bg = "$zeron.secondary.bg",
			hover = { bg = "$hover" },
			focus = control.ring,
			on_click = function()
				ui.clipboard.write(sha)
				copied:set(true)
				ui.after(1200, function()
					copied:set(false)
				end)
			end,
			ui.text {
				function(): string
					return if copied:get() then zeron.s("history.copied") else string.sub(sha, 1, 7)
				end,
				font = "$font.mono",
				text_size = "$font.size.xs",
				color = function(): string
					return if copied:get() then "$accent" else "$text.secondary"
				end,
			},
		}
	end

	local CommitDetail = ui.component(function(props: { model: any, c: any, narrow: boolean, open_sha: (sha: string) -> () }): Node
		local model, c = props.model, props.c
		model.commit_info(c.sha)
		local answer = ui.state(`git.commit.{c.sha}`, nil :: any)
		local failed = ui.state(`git.commit.{c.sha}.failed`, nil :: any)
		if not answer:peek() then
			model.commit_changes(c.sha, function(a: any)
				answer:set(a)
			end, function(p: any)
				failed:set(p)
			end)
		end
		local filter = ui.state(`git.commit.{c.sha}.filter`, "")
		local open = ui.state(`git.commit.{c.sha}.open`, {} :: { [string]: boolean })
		local folded = ui.state(`git.commit.{c.sha}.folded`, {} :: { [string]: boolean })
		local whole = ui.state(`git.commit.{c.sha}.whole`, false)
		local function info(): any
			local i = model.infos:get()[c.sha]
			return if type(i) == "table" then i else nil
		end
		local function lines_of(f: Changes.File): { any }?
			local d = model.diff_of(f, answer:get())
			return if d then d.lines else nil
		end
		local parents: { Node } = {}
		for _, p in c.parents or {} do
			table.insert(parents, ui.row {
				role = "link",
				label = zeron.s("history.open_parent", { sha = string.sub(p, 1, 7) }),
				cursor = "pointer",
				focusable = true,
				shrink = 0,
				h = 20,
				px = "$space.1",
				items = "center",
				rounded = "$radius.md",
				hover = { bg = "$hover" },
				focus = control.ring,
				on_click = function()
					props.open_sha(p)
				end,
				ui.text { string.sub(p, 1, 7), font = "$font.mono", text_size = "$font.size.xs", color = "$text.secondary" },
			})
		end
		local refs_clip, refs_room = ui.ref(), ui.ref()
		local head = ui.column {
			id = "git-commit-head",
			w_full = true,
			shrink = 0,
			px = ui.raw(git.text_inset(), "the card's text inset: its edge and padding"),
			gap = "$space.2",
			provide = { git_commit = given(c, model) },
			ui.row {
				w_full = true,
				gap = "$space.2",
				items = "start",
				ui.text {
					if c.subject ~= "" then c.subject else zeron.s("history.no_subject"),
					grow = 1,
					min_w = 0,
					wrap = true,
					selectable = true,
					text_size = "$font.size.lg",
					weight = "$font.weight.medium",
					color = "$text.primary",
				},
			},
			ui.show(function(): boolean
				local i = info()
				return i ~= nil and i.body ~= ""
			end, ui.column {
				w_full = true,
				gap = "$space.1",
				ui.presence(function(): string
					return if whole:get() then "whole" else "cut"
				end, function(key: string): Node
					return ui.text {
						function(): string
							local i = info()
							return if i then i.body else ""
						end,
						w_full = true,
						wrap = true,
						lines = if key == "whole" then nil else 8,
						selectable = true,
						text_size = "$font.size.md",
						line_height = "$font.line.md",
						color = "$text.secondary",
					}
				end, { w_full = true }),
				ui.show(function(): boolean
					local i = info()
					local _, n = string.gsub(if i then i.body else "", "\n", "")
					return n >= 8
				end, Button {
					function(): string
						return zeron.s(if whole:get() then "history.body_less" else "history.body_more")
					end,
					tone = "ghost",
					size = "xs",
					on_click = function()
						whole:set(not whole:peek())
					end,
				}),
			}),
			ui.row {
				w_full = true,
				gap = "$space.2",
				items = "center",
				flex_wrap = true,
				face(c, 20),
				-- (Opened by its id alone, who and when are its info's, as it comes.)
				ui.text { function(): string
					local i = info()
					return c.author or (i and i.author) or ""
				end, shrink = 0, text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.primary" },
				ui.text { function(): string
					local i = info()
					local at = c.at or (i and i.at)
					return if at then when_whole(at) else ""
				end, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
				ui.show(function(): boolean
					local i = info()
					return i ~= nil and i.committer ~= "" and i.committer ~= (c.author or i.author)
				end, ui.text {
					function(): string
						local i = info()
						return if i then zeron.s("history.committed_by", { name = i.committer }) else ""
					end,
					shrink = 0,
					text_size = "$font.size.sm",
					color = "$text.tertiary",
				}),
			},
			ui.row {
				id = "git-commit-facts",
				w_full = true,
				ml = ui.raw(-((ui.theme.get("space.1") :: number?) or 4), "the id chip's own padding"),
				gap = "$space.2",
				items = "center",
				sha_chip(c.sha),
				if #parents > 0
					then ui.row {
						shrink = 0,
						gap = "$space.1",
						items = "center",
						ui.text {
							if props.narrow then zeron.t("history.parents_n", { n = #parents }) else zeron.t("history.parents", { n = #parents }),
							text_size = "$font.size.xs",
							color = "$text.tertiary",
						},
						if props.narrow then nil else ui.row { gap = "$space.1", items = "center", table.unpack(parents) },
					}
					else nil,
				ui.row {
					ref = refs_clip,
					shrink = 1,
					min_w = 0,
					overflow = "hidden",
					fade_x = function(): { number }
						return { 0, if (refs_room.width or 0) > (refs_clip.width or 0) + 0.5 then 16 else 0 }
					end,
					items = "center",
					ui.row { ref = refs_room, shrink = 0, gap = "$space.1", items = "center", table.unpack(chips(c.refs, if props.narrow then 1 else 2, c.remotes)) },
				},
				ui.div { grow = 1 },
				ui.show(function(): boolean
					return info() ~= nil
				end, ui.row {
					shrink = 0,
					gap = "$space.2",
					items = "center",
					ui.text {
						function(): string
							local i = info()
							return if i then zeron.s("history.files", { n = i.files }) else ""
						end,
						text_size = "$font.size.xs",
						color = "$text.tertiary",
					},
					ui.presence(function(): string
						local i = info()
						return if i then `{i.adds}/{i.dels}` else ""
					end, function(): Node
						local i = info()
						return Badge.DiffStat { added = if i then i.adds else 0, removed = if i then i.dels else 0 }
					end),
				}),
				ui.row { class = "git-commit-head-end", shrink = 0, items = "center", zeron.slot("commit.head", { direction = "row", gap = "$space.1", items = "center" }) },
			},
		}
		return ui.column {
			id = "git-commit",
			w_full = true,
			grow = 1,
			min_h = 0,
			gap = "$space.3",
			head,
			ui.presence(function(): string
				return if failed:get() then "failed" elseif answer:get() then "files" else "loading"
			end, function(key: string): Node
				if key == "failed" then
					local said = words(failed:peek(), model.status:peek())
					return EmptyState { icon = "git-commit", title = said.title, body = said.body, size = "sm", fill = true }
				elseif key == "loading" then
					return ui.column { w_full = true, gap = "$space.2", p = "$space.2", skeleton.Bar { w_full = true, h = 14 }, skeleton.Bar { w = 220, h = 14 }, skeleton.Bar { w = 260, h = 14 } }
				end
				local files = Repo.to_files(answer:peek().files)
				if #files == 0 then
					return EmptyState { icon = "git-commit", title = zeron.s("history.no_files_title"), body = zeron.s("history.no_files_body"), size = "sm", fill = true }
				end
				return Changes.panel {
					id = "git-commit-files",
					files = files,
					filter = filter,
					narrow = true,
					columns = if props.narrow then 1 else 2,
					folded = folded,
					open = open,
					lines = lines_of,
				}
			end, { w_full = true, grow = 1, min_h = 0, enter = { opacity = { 0, 1 }, duration = 120 } }),
		}
	end)

	local CommitView = ui.component(function(props: { model: any, c: any, wide: boolean, panel: any? }): Node
		local model = props.model
		local panel = props.panel
		return CommitDetail {
			model = model,
			c = props.c,
			narrow = not props.wide,
			open_sha = function(p: string)
				if not panel then
					return
				end
				Repo.open_commit(panel, model.id, { sha = p, subject = "", parents = {}, refs = {} })
			end,
		}
	end)

	return CommitView
end
