--!strict

local Changes = require("./ui/git_changes")
local git = require("./ui/git")
local Button = require("@ds/button")
local EmptyState = require("@ds/empty_state")
local progress = require("@ds/progress")
local banner = require("@ds/banner")
local Inline = require("@ds/inline_block")

-- Branch and turn comparisons only. The working tree uses fork_changes.
return function(zeron: any, Repo: any, words: any)
	local function said_notice(p: any, status: any?, retry: (() -> ())?, dismiss: (() -> ())?): Node
		local w = words(p, status)
		return banner.Callout {
			tone = "danger",
			title = w.title,
			body = w.body,
			action = if retry and w.retry then { label = zeron.s("try_again"), on_click = retry } else nil,
			on_dismiss = dismiss,
		}
	end

	return ui.component(function(props: { model: any, wide: boolean }): Node
		local m = props.model
		local wide = props.wide
		local id = m.id
		local filter = ui.state(`git.{id}.filter`, "")
		local open = ui.state(`git.{id}.open`, {} :: { [string]: boolean })
		local folded = ui.state(`git.{id}.folded`, {} :: { [string]: boolean })
		local chosen = ui.state(`git.{id}.comparison_chosen`, "")
		local list_offset = ui.state(`git.{id}.list_scroll`, 0)
		local diff_offset = ui.use_state(0)

		local function status(): any
			return m.status:get()
		end

		local branch_info = ui.use_state(nil :: any)
		ui.effect(function()
			local s = m.status:get()
			local device, cwd = m.where()
			local info = if s
				then {
					session = id,
					device = device,
					cwd = cwd,
					branch = s.branch,
					upstream = s.upstream,
					remote = s.remote,
					remote_url = s.remote_url,
					pushed = s.pushed == true,
					ahead = s.ahead or 0,
					behind = s.behind or 0,
					base = s.base,
					base_ahead = s.base_ahead,
					head = s.oid,
				}
				else nil
			local was = branch_info:peek()
			if ui.json.encode(was) ~= ui.json.encode(info) then
				branch_info:set(info)
			end
		end)

		local function sync_node(): Node
			return ui.row {
			shrink = 0,
			gap = "$space.1",
			items = "center",
			ui.show(function(): boolean
				local s = status()
				return s ~= nil and s.upstream ~= nil and (s.behind or 0) > 0
			end, Button {
				function(): string
					local s = status()
					return zeron.s("pull.button", { n = if s then s.behind or 0 else 0 })
				end,
				id = "git-pull",
				tone = "secondary",
				size = "xs",
				disabled = function(): boolean
					return m.acting:get() ~= nil
				end,
				on_click = function()
					m.act({ kind = "pull" })
				end,
			}),
			ui.show(function(): boolean
				local s = status()
				if not s or not s.branch or not s.oid then
					return false
				end
				return (s.upstream == nil and s.remote ~= nil) or (s.ahead or 0) > 0
			end, Button {
				function(): string
					local s = status()
					if s and s.upstream == nil then
						return zeron.s("push.publish")
					end
					return zeron.s("push.button", { n = if s then s.ahead or 0 else 0 })
				end,
				id = "git-push",
				tone = "secondary",
				size = "xs",
				disabled = function(): boolean
					return m.acting:get() ~= nil
				end,
				on_click = function()
					m.act({ kind = "push" })
				end,
			}),
		}
		end
		local function branch_slot(): Node
			return ui.row {
				class = "git-branch-actions",
				shrink = 0,
				items = "center",
				provide = { git_branch = branch_info },
				zeron.slot("branch", { direction = "row", gap = "$space.1", items = "center" }),
			}
		end

		local state_notice = ui.show(function(): boolean
			local s = status()
			return s ~= nil and (s.state ~= nil or (s.conflicts or 0) > 0)
		end, ui.column { w_full = true, shrink = 0, pb = "$space.3", banner.Callout {
			tone = "warning",
			title = function(): string
				local s = status()
				if not s then
					return ""
				end
				if (s.conflicts or 0) > 0 then
					return zeron.s("conflicts.title", { n = s.conflicts })
				end
				return zeron.s(`state.{s.state or "merge"}`)
			end,
			body = function(): string
				local s = status()
				return if s and (s.conflicts or 0) > 0 then zeron.s("conflicts.body") else zeron.s("state.commit_to_finish")
			end,
		} })
		local act_notice = ui.presence(function(): string
			local a = m.act_problem:get()
			if not a then
				return ""
			end
			return `{a.what}:{a.problem.code or a.problem.reason}:{a.problem.words}`
		end, function(key: string): Node
			if key == "" then
				return ui.div {}
			end
			local a = m.act_problem:peek()
			return ui.column {
				w_full = true,
				shrink = 0,
				pb = "$space.3",
				said_notice(a.problem, m.status:peek(), nil, function()
					m.act_problem:set(nil)
				end),
			}
		end, { w_full = true })

		-- The chat model survives tab closure. Each mounted comparison owns its file lookups.
		local files = ui.computed(function(): { Repo.File }
			local changes = m.changes:get()
			return Repo.to_files(if changes then changes.files else nil)
		end)
		local by_path = ui.computed(function(): { [string]: Repo.File }
			local map: { [string]: Repo.File } = {}
			for _, f in files:get() do
				map[f.path] = f
			end
			return map
		end)

		local function lines_of(f: Repo.File): { any }?
			local d = m.diff_of(f)
			return if d then d.lines else nil
		end
		local function foot_of(f: Repo.File): Node?
			if f.binary then
				return ui.text { zeron.t("diff.binary"), text_size = "$font.size.sm", color = "$text.tertiary" }
			end
			local d = m.diff_of(f)
			if d and d.problem then
				return ui.text { words(d.problem, m.status:peek()).body, text_size = "$font.size.sm", color = "$zeron.tone.danger.ink" }
			end
			if d and d.cut then
				return ui.text { zeron.t("diff.cut"), text_size = "$font.size.sm", color = "$text.tertiary" }
			end
			return ui.row {
				gap = "$space.2",
				items = "center",
				progress.ProgressRing { size = 12, tone = "neutral", label = zeron.s("loading") },
				ui.text { zeron.t("diff.loading"), text_size = "$font.size.sm", color = "$text.tertiary" },
			}
		end
		local function foot_when(f: Repo.File): boolean
			if f.binary then
				return true
			end
			local d = m.diff_of(f)
			return d == nil or d.lines == nil or d.cut == true or d.problem ~= nil
		end

		local composing = ui.use_state(nil :: { path: string, key: string, lines: { git.Line } }?)
		local note = ui.use_state("")
		local function comment_key(path: string, keys: { string }): string
			return ui.json.encode({ p = path, k = keys })
		end
		local marked = ui.computed(function(): { [string]: { [string]: string } }
			local out: { [string]: { [string]: string } } = {}
			for key, at in zeron.composed() do
				local ok, d = pcall(ui.json.decode, key)
				if ok and type(d) == "table" and type(d.p) == "string" and type(d.k) == "table" and (at.session == nil or at.session == id) then
					local by = out[d.p] or {}
					out[d.p] = by
					for _, lk in d.k do
						if at.hovered or by[lk] == nil then
							by[lk] = if at.hovered then "lit" else "on"
						end
					end
				end
			end
			return out
		end)
		local function marks(path: string, lk: string): string?
			local c = composing:get()
			if c and c.path == path then
				for _, l in c.lines do
					if git.line_key(l) == lk then
						return "lit"
					end
				end
			end
			local by = marked:get()[path]
			return if by then by[lk] else nil
		end
		local function on_comment(path: string, key: string, line: git.Line, range: { git.Line }?)
			note:set("")
			composing:set({ path = path, key = key, lines = range or { line } })
		end
		local function cited(path: string, lines: { git.Line }): (string, number, number, string)
			local old = true
			for _, l in lines do
				if l.kind ~= "-" then
					old = false
				end
			end
			local lo, hi = math.huge, -math.huge
			for _, l in lines do
				local n = if old then l.old else l.new
				if n then
					lo, hi = math.min(lo, n), math.max(hi, n)
				end
			end
			local f = by_path:peek()[path]
			local file = if old and f and f.old then f.old else path
			return file, lo, hi, if old then "L" else "R"
		end
		local function send_comment(text: string)
			local c = composing:peek()
			if not c or string.match(text, "%S") == nil then
				return
			end
			local file, lo, hi, side = cited(c.path, c.lines)
			if lo == math.huge then
				return
			end
			local code: { string } = {}
			local keys: { string } = {}
			for _, l in c.lines do
				table.insert(code, `{if l.kind == " " then " " else l.kind}{l.text}`)
				table.insert(keys, git.line_key(l))
			end
			zeron.compose_comment {
				file = file,
				line = lo,
				to = if hi > lo then hi else nil,
				side = side,
				snippet = table.concat(code, "\n"),
				note = text,
				key = comment_key(c.path, keys),
				session = id,
			}
			composing:set(nil)
			note:set("")
		end
		local function after(path: string, key: string): { git.Block }?
			local c = composing:get()
			if not c or c.path ~= path or c.key ~= key then
				return nil
			end
			local file, lo, hi, side = cited(path, c.lines)
			local where = if hi > lo then `{file}:{lo}–{hi}` else `{file}:{lo}`
			return {
				{
					kind = "composer",
					build = function(ctx: git.BlockCtx): Node
						return ui.div {
							class = "git-comment-writer",
							w_full = true,
							Inline.Composer {
								inset = ctx.inset,
								joined = ctx.joined,
								reveal = ctx.reveal,
								location = if side == "L" then zeron.s("comment.where_old", { where = where }) else where,
								value = note,
								placeholder = zeron.s("comment.placeholder"),
								submit = zeron.s("comment.add"),
								on_submit = send_comment,
								on_cancel = function()
									composing:set(nil)
								end,
							},
						}
					end,
				},
			}
		end

		local function panel(narrow: boolean): Node
			return Changes.panel {
				after = after,
				on_comment = on_comment,
				ranges = true,
				marks = marks,
				id = "git-changes-list",
				files = function() return files:get() end,
				filter = filter,
				extra = function(): string
					local c = m.changes:get()
					return if c and c.total then zeron.s("changes.partial", { n = #(c.files or {}), total = c.total }) else ""
				end,
				narrow = narrow,
				columns = if narrow then 1 else 2,
				folded = folded,
				open = open,
				chosen = chosen,
				on_choose = function(f: Changes.File)
					chosen:set(f.path)
					diff_offset:set(0)
				end,
				lines = lines_of,
				foot = foot_of,
				foot_when = foot_when,
				offset = list_offset,
				row_class = "git-file",
			}
		end
		local function diff_card(): Node
			return ui.presence(function(): string
				local c = chosen:get()
				local f = by_path:get()[c]
				return if f then `{c}@{f.rev or ""}` else ""
			end, function(key: string): Node
				local f = by_path:peek()[chosen:peek()]
				if key == "" or not f then
					return EmptyState { icon = "document", title = zeron.s("diff.pick_title"), body = zeron.s("diff.pick_body"), size = "sm", fill = true }
				end
				return git.frame {
					fill = true,
					git.diff_head({ path = f.path, status = f.status, add = f.add, del = f.del }, nil),
					git.rule(),
					Changes.list {
						id = "git-diff",
						files = { f },
						bare = true,
						columns = 2,
						after = after,
						on_comment = on_comment,
						ranges = true,
						marks = marks,
						lines = lines_of,
						foot = foot_of,
						foot_when = foot_when,
						offset = diff_offset,
					},
				}
			end, { w_full = true, h_full = true, enter = { opacity = { 0, 1 }, duration = 100 } })
		end

		local function phase(): string
			if m.changes_problem:get() and not m.changes:get() then
				return "failed"
			end
			local c = m.changes:get()
			if not c then
				return "loading"
			end
			return if #(c.files or {}) == 0 then `empty:{c.scope}` else "list"
		end
		local function empty(scope_now: string): Node
			if scope_now == "branch" then
				return EmptyState {
					icon = "git-branch",
					title = zeron.s("empty.branch_title"),
					body = function(): string
						local c = m.changes:get()
						return zeron.s("empty.branch_body", { base = (c and c.base) or "" })
					end,
					fill = true,
				}
			end
			return EmptyState { icon = "chat-round-line", title = zeron.s("empty.turn_title"), body = zeron.s("empty.turn_body"), fill = true }
		end
		local body = ui.presence(function(): string
			return `{phase()}|{if wide then "wide" else "narrow"}`
		end, function(key: string): Node
			local p = string.match(key, "^([^|]+)") :: string
			if p == "loading" then
				return ui.column {
					w_full = true,
					grow = 1,
					items = "center",
					justify = "center",
					progress.ProgressRing { size = 18, tone = "neutral", label = zeron.s("loading") },
				}
			elseif p == "failed" then
				return said_notice(m.changes_problem:peek(), m.status:peek(), function()
					m.changes_problem:set(nil)
					m.load_changes()
				end)
			elseif string.sub(p, 1, 6) == "empty:" then
				return empty(string.sub(p, 7))
			end
			if not wide then
				return panel(true)
			end
			if chosen:peek() == "" or not by_path:peek()[chosen:peek()] then
				local first = files:peek()[1]
				if first then
					chosen:set(first.path)
				end
			end
			return ui.row {
				w_full = true,
				grow = 1,
				min_h = 0,
				gap = "$space.4",
				items = "stretch",
				ui.column { w = ui.raw(360, "the gallery's file list beside a diff"), shrink = 0, min_h = 0, panel(false) },
				ui.column { grow = 1, min_w = 0, min_h = 0, diff_card() },
			}
		end, { w_full = true, grow = 1, min_h = 0, enter = { opacity = { 0, 1 }, duration = 120 } })

		return ui.column {
			id = "git-changes",
			w_full = true,
			grow = 1,
			min_h = 0,
			gap = 0,
			state_notice,
			act_notice,
			body,
			ui.row { id = "git-dock-foot", w_full = true, shrink = 0, pt = "$space.2", justify = "end", gap = "$space.1", items = "center", branch_slot(), sync_node() },
		}
	end)
end
