-- The Worktrees tab: every checkout of a project, what is in each and what
-- can be done with it. Read when it shows and after an action, by no timer.

local ds = require("@ds")
local Tooltip = require("@ds/tooltip")
local Pane = require("@ds/pane")
local Badge = require("@ds/badge")
local Checkbox = require("@ds/checkbox")
local ListRow = require("@ds/list_row").ListRow
local StatusGlyph = require("@ds/status_glyph")
local MenuAt = require("@ds/menu_at")
local locale = require("@ds/locale")
local SessionRow = require("@ds/session_row")
local sessions = require("@account/sessions")
local look = require("@app/screens/shell/project_look")
local route = require("@app/screens/shell/route")
local data = require("@app/screens/worktrees/data")
local actions = require("@app/screens/worktrees/actions")

local M = {}
type Row = data.Row

local DAY = 86400
-- Days without an open chat before a worktree is said to be unused.
M.UNUSED = 14

local function t(key: string, args: { [string]: any }?): Message
	return ui.t(`worktrees.{key}`, args)
end
local function s(key: string, args: { [string]: any }?): string
	return t(key, args):get()
end

function M.bytes(n: number?): string
	if not n then
		return "–"
	end
	local units, i = { "B", "KB", "MB", "GB", "TB" }, 1
	while n >= 1000 and i < #units do
		n /= 1000
		i += 1
	end
	return if n >= 100 or i == 1 then `{math.floor(n + 0.5)} {units[i]}` else `{string.format("%.1f", n)} {units[i]}`
end

function M.ago(at: number?, now: number): string
	if not at or at <= 0 then
		return "–"
	end
	local past = math.max(0, now - at)
	if past < 60 then
		return s("now")
	elseif past < 3600 then
		return `{math.floor(past / 60)}m`
	elseif past < DAY then
		return `{math.floor(past / 3600)}h`
	end
	return `{math.floor(past / DAY)}d`
end

-- One word for what stands out about a checkout, and its tone.
export type Tag = { key: string, tone: string, n: number? }
function M.tag(row: Row, chats: number, idle: number): Tag?
	if row.missing then
		return { key = "tag_missing", tone = "warning" }
	elseif row.state.phase == "preparing" then
		return { key = "tag_setup", tone = "accent" }
	elseif row.conflicts > 0 then
		return { key = "tag_conflict", tone = "warning", n = row.conflicts }
	elseif row.state.phase == "failed" then
		return { key = "tag_failed", tone = "danger" }
	elseif row.state.phase == "interrupted" then
		return { key = "tag_stopped", tone = "warning" }
	elseif row.error then
		return { key = "tag_unread", tone = "warning" }
	elseif row.main then
		return nil
	elseif row.merged and row.changes == 0 then
		return { key = "tag_merged", tone = "success" }
	elseif chats == 0 and idle >= M.UNUSED * DAY then
		return { key = "tag_unused", tone = "neutral", n = math.floor(idle / DAY) }
	end
	return nil
end
function M.glyph(row: Row): string
	if row.state.phase == "preparing" then
		return "working"
	elseif row.missing or row.conflicts > 0 or row.state.phase == "interrupted" then
		return "waiting"
	elseif row.state.phase == "failed" then
		return "failed"
	end
	return "idle"
end

-- Its branch, and how far that is from the base.
function M.branch_line(row: Row): string
	if row.main or row.missing or row.error or row.branch == "" then
		return row.branch
	end
	local at = s("against", { branch = row.branch, ahead = row.ahead, behind = row.behind, base = row.base })
	return if row.unpushed > 0 then `{at} · {s("not_pushed_yet")}` else at
end

-- What Clean up offers, and which of it is ticked to begin with: only what
-- can go without a loss, being merged or missing already.
function M.spare(row: Row, chats: number): boolean
	return not row.main and row.managed and chats == 0 and row.state.phase ~= "preparing"
end
function M.safe(row: Row): boolean
	return row.missing or (row.error == nil and row.merged and row.changes == 0 and row.conflicts == 0 and row.unpushed == 0)
end

local cleaning = ui.state("worktrees_cleaning", false)
local ticked = ui.state("worktrees_ticked", {} :: { [string]: boolean })
local clean_project = ui.state("worktrees_clean_project", nil :: string?)

local function cell(text: () -> string, w: number, ink: ((() -> string) | string)?): Node
	return ui.text {
		text,
		literal = true,
		w = w,
		shrink = 0,
		align = "end",
		font = "$font.mono",
		text_size = "$font.size.sm",
		color = ink or "$text.tertiary",
	}
end

local function head(key: string, w: number): Node
	return ui.text { t(key), w = w, shrink = 0, align = "end", text_size = "$font.size.sm", color = "$text.tertiary" }
end

local function clean_dialog(): Node
	local function rows(): { Row }
		local list = data.list(clean_project:get())
		local p = data.project(clean_project:get())
		local out = {}
		for _, row in if list then list.rows else {} do
			if p and M.spare(row, #data.chats_in(p.device, row.path)) then
				table.insert(out, row)
			end
		end
		return out
	end
	local function chosen(): (number, number)
		local n, size = 0, 0
		for _, row in rows() do
			if ticked:get()[row.path] then
				n += 1
				-- (A folder that is gone frees nothing, whatever it once held.)
				size += if row.missing then 0 else data.size(row.path) or 0
			end
		end
		return n, size
	end
	return ds.Dialog {
		open = cleaning,
		icon = "worktree",
		title = t("clean_title"),
		confirm = {
			label = function(): string
				return s("clean_do", { n = (chosen()) })
			end,
			disabled = function(): boolean
				return (chosen()) == 0
			end,
			on_click = function()
				local p = data.project(clean_project:peek())
				if not p then
					return
				end
				local left, failed = 0, {}
				for _, row in rows() do
					if ticked:peek()[row.path] then
						left += 1
						local function settled()
							left -= 1
							if left == 0 then
								data.refresh(p.id)
								if #failed > 0 then
									ds.toast.show { title = s("clean_kept", { n = #failed }), body = table.concat(failed, "\n"), tone = "warning", duration = 0 }
								end
							end
						end
						-- Never forced: what changed since it was listed is kept.
						data.call(p.device, "DeleteWorktree", { spaceId = p.id, repoPath = p.path, worktreePath = row.path, force = false, deleteBranch = false }, settled, function(why: string)
							table.insert(failed, `{row.name}: {why}`)
							settled()
						end)
					end
				end
			end,
		},
		ui.text { t("clean_body"), wrap = true, w_full = true, text_size = "$font.size.md", line_height = "$font.line.md", color = "$text.secondary" },
		ui.column {
			w_full = true,
			gap = "$space.2",
			ui.each(ui.computed(rows), function(row: Row): Node
				local safe = row.missing or (row.changes == 0 and row.conflicts == 0 and row.error == nil)
				return ui.row {
					w_full = true,
					min_h = "$zeron.size.row",
					gap = "$space.2",
					items = "center",
					ui.div {
						grow = 1,
						min_w = 0,
						Checkbox {
							value = function(): boolean
								return ticked:get()[row.path] == true
							end,
							disabled = not safe,
							label = row.name,
							description = if row.missing
								then t("clean_missing")
								elseif not safe then t("clean_dirty", { n = row.changes })
								elseif row.merged then t("clean_merged", { base = row.base })
								elseif row.unpushed > 0 then t("clean_unpushed", { n = row.unpushed, branch = row.branch })
								else t("clean_idle"),
							on_change = function(on: boolean)
								ticked:set_key(row.path, on)
							end,
						},
					},
					cell(function(): string
						return if row.missing then "–" else M.bytes(data.size(row.path))
					end, 64),
				}
			end, { key = function(row: Row): string
				return row.path
			end }),
		},
		ui.show(function(): boolean
			local _, size = chosen()
			return size > 0
		end, ui.text {
			function(): string
				local _, size = chosen()
				return s("clean_frees", { size = M.bytes(size) })
			end,
			literal = true,
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		}),
	}
end

local function detail(p: sessions.Project, now: () -> Row): Node
	local function line(key: string, ...: Node?): Node
		return ui.row {
			w_full = true,
			min_h = "$zeron.size.row",
			gap = "$space.2",
			items = "center",
			ui.text { t(key), w = 64, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			...,
		}
	end
	local function quiet(text: () -> string, mono: boolean?): Node
		return ui.text {
			text,
			literal = true,
			grow = 1,
			min_w = 0,
			truncate = true,
			selectable = true,
			font = if mono then "$font.mono" else nil,
			text_size = "$font.size.sm",
			color = "$text.secondary",
		}
	end
	local function chats(): { sessions.Chat }
		return data.chats_in(p.device, now().path)
	end
	local function ready(): boolean
		local row = now()
		return not row.main and not row.missing and row.conflicts == 0 and row.branch ~= ""
	end
	return ui.column {
		class = "worktree-detail",
		w_full = true,
		px = "$space.3",
		py = "$space.2",
		mb = "$space.1",
		rounded = "$radius.md",
		bg = "$surface.sunken",
		line("folder", quiet(function(): string
			return now().path
		end, true), ds.IconButton {
			icon = "copy",
			size = "sm",
			label = t("copy_path"),
			on_click = function()
				ui.clipboard.write(now().path)
				ds.toast.show { title = s("path_copied"), tone = "success" }
			end,
		}),
		line("branch", quiet(function(): string
			local row = now()
			return row.error or M.branch_line(row)
		end)),
		ui.show(function(): boolean
			return #chats() > 0
		end, ui.row {
			w_full = true,
			gap = "$space.2",
			items = "start",
			ui.text { t("chats"), w = 64, h = "$zeron.size.row", pt = ui.raw(9, "on the first chat's line"), shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			ui.column {
				grow = 1,
				min_w = 0,
				ui.each(ui.computed(chats), function(c: sessions.Chat): Node
					return ListRow {
						h = "$zeron.size.row",
						label = c.title,
						on_click = function()
							actions.open_chat(c.id)
						end,
						ui.row {
							w_full = true,
							h_full = true,
							px = "$space.2",
							gap = "$space.2",
							items = "center",
							ui.text { if c.title ~= "" then c.title else s("untitled"), literal = true, grow = 1, min_w = 0, truncate = true, text_size = "$font.size.md", color = "$text.primary" },
							cell(function(): string
								return M.ago(c.updated, os.time())
							end, 32),
						},
					}
				end, { key = function(c: sessions.Chat): string
					return c.id
				end }),
			},
		}),
		ui.show(function(): boolean
			local row = now()
			return not row.main and not row.missing
		end, line("setup", StatusGlyph {
			kind = function(): any
				local phase = now().state.phase
				return if phase == "ready" then "done" elseif phase == "preparing" then "working" elseif phase == "failed" then "failed" elseif phase == "interrupted" then "waiting" else "idle"
			end,
		}, quiet(function(): string
			local state = now().state
			return if state.error then state.error else s(`setup_{state.phase}`, { name = now().name })
		end), ds.Button {
			t("prepare"),
			size = "sm",
			tone = "ghost",
			disabled = function(): boolean
				return now().state.phase == "preparing"
			end,
			on_click = function()
				actions.prepare(p, now().path)
			end,
		})),
		ui.row {
			w_full = true,
			pt = "$space.1",
			gap = "$space.2",
			flex_wrap = true,
			items = "center",
			ui.show(function(): boolean
				return now().missing
			end, function(): Node
				return ui.row {
					gap = "$space.2",
					ds.Button {
						t("recreate"),
						size = "sm",
						tone = "secondary",
						on_click = function()
							actions.restore(p, now().path, now().branch)
						end,
					},
					ds.Button {
						t("forget"),
						size = "sm",
						tone = "ghost",
						on_click = function()
							actions.forget(p, now().path)
						end,
					},
				}
			end, function(): Node
				return ds.Button {
					t("new_chat_here"),
					size = "sm",
					tone = "secondary",
					on_click = function()
						actions.new_chat(p, now().path, now().branch)
					end,
				}
			end),
			ui.show(ready, function(): Node
				return ui.row {
					gap = "$space.2",
					ds.Button {
						function(): string
							return s("merge_into", { base = now().base })
						end,
						size = "sm",
						tone = "ghost",
						on_click = function()
							actions.ask_merge(p, now().path)
						end,
					},
					if p.github
						then ds.Button {
							t("pull_request"),
							size = "sm",
							tone = "ghost",
							on_click = function()
								actions.ask_pull_request(p, now().path)
							end,
						}
						else nil,
				}
			end),
		},
	}
end

local function checkout_row(p: sessions.Project, now: State<Row>, open: State<string>, box: any): Node
	local path = now:peek().path
	local more = ui.ref()
	local function chats(): number
		return #data.chats_in(p.device, path)
	end
	local function row(): Row
		return now:get()
	end
	local function wide(): boolean
		return (box.width or 0) >= 520
	end
	local function name(): string
		return if row().main then ui.t("ds.where.main"):get() else row().name
	end
	local function menu()
		local el = more:peek()
		if el then
			MenuAt.show({ x = (el.x or 0) + (el.width or 0) - 232, y = (el.y or 0) + (el.height or 0) + 2 } :: any, actions.menu(p, path))
		end
	end
	ui.after(0, function()
		if not now:peek().missing then
			data.measure(p, path)
		end
	end)
	-- (Again with each read of the list.)
	ui.effect(function()
		local list = data.list(p.id)
		if list and list.at > 0 and not now:peek().missing then
			ui.after(0, function()
				data.read_services(p, path)
			end)
		end
	end)
	return ui.column {
		class = "worktree",
		w_full = true,
		ListRow {
			h = "$zeron.size.row",
			label = name,
			selected = function(): boolean
				return open:get() == path
			end,
			on_click = function()
				open:set(if open:peek() == path then "" else path)
			end,
			ui.row {
				w_full = true,
				h_full = true,
				pl = "$space.2",
				gap = "$space.2",
				items = "center",
				ui.presence(function(): string
					return if M.glyph(row()) == "idle" then (if row().main then "folder" else "worktree") else M.glyph(row())
				end, function(kind: string): Node
					return if kind == "folder" or kind == "worktree"
						then ui.div { shrink = 0, color = "$text.secondary", ds.Icon { name = kind :: any, size = 16 } }
						else StatusGlyph { kind = kind :: any }
				end),
				ui.text {
					name,
					literal = true,
					shrink = 0,
					max_w = 180,
					truncate = true,
					text_size = "$font.size.md",
					color = function(): string
						return if row().missing then "$text.tertiary" else "$text.primary"
					end,
				},
				ui.text {
					function(): string
						return row().branch
					end,
					literal = true,
					grow = 1,
					min_w = 0,
					truncate = true,
					font = "$font.mono",
					text_size = "$font.size.sm",
					color = "$text.tertiary",
				},
				ui.presence(function(): string
					local tag = M.tag(row(), chats(), os.time() - (data.used(p.device, row()) or os.time()))
					return if tag then `{tag.key}|{tag.tone}|{tag.n or 0}` else ""
				end, function(key: string): Node
					if key == "" then
						return ui.div {}
					end
					local parts = string.split(key, "|")
					return Badge.Badge { t(parts[1], { n = tonumber(parts[3]) }), tone = parts[2] :: any, size = "sm" } :: any
				end, { shrink = 0 }),
				ui.show(wide, cell(function(): string
					local r = row()
					return if r.main or r.missing or r.error then "–" else `{r.behind}↓ {r.ahead}↑`
				end, 56)),
				cell(function(): string
					return if row().missing or row().error then "–" else tostring(row().changes)
				end, 28, function(): string
					return if row().changes > 0 then "$zeron.git.modified" else "$text.disabled"
				end),
				ui.show(wide, cell(function(): string
					local n = chats()
					return if n > 0 then tostring(n) else "–"
				end, 28)),
				-- (Its app services: a dot while they run, a cross once one failed.)
				ui.div { w = 16, shrink = 0, ui.presence(function(): string
					return data.services(path) or ""
				end, function(kind: string): Node
					return if kind == ""
						then ui.div {}
						else ui.div {
							class = "worktree-services",
							role = "img",
							label = s(`services_{kind}_in`, { name = name() }),
							tooltip = Tooltip.of(s(`services_{kind}_in`, { name = name() })),
							StatusGlyph { kind = kind :: any },
						}
				end) },
				ui.show(wide, cell(function(): string
					return M.bytes(if row().missing then nil else data.size(path))
				end, 56)),
				cell(function(): string
					return M.ago(data.used(p.device, row()), os.time())
				end, 32),
				ds.IconButton {
					ref = more,
					icon = "more-horizontal",
					size = "sm",
					label = function(): string
						return s("more_of", { name = name() })
					end,
					on_click = menu,
				},
			},
		},
		ui.show(function(): boolean
			return open:get() == path
		end, function(): Node
			return detail(p, row)
		end),
	}
end

-- Another project, folded: what is in use there and what is most pressing.
-- Opened, its checkouts are read and listed under it.
local function other_project(p: sessions.Project, open: State<string>, box: any): Node
	local shown = ui.use_state(false)
	local function chats(): { sessions.Chat }
		local out = {}
		for _, c in sessions.now:get().chats do
			if c.project == p.id then
				table.insert(out, c)
			end
		end
		return out
	end
	local function pressing(): string
		local list: { any } = {}
		for _, c in chats() do
			table.insert(list, { status = if c.status and SessionRow.URGENCY[c.status] then c.status else nil })
		end
		return SessionRow.pressing(list) or ""
	end
	local function count(): string
		local list = data.list(p.id)
		if list and #list.rows > 0 then
			return s("known", { n = #list.rows })
		end
		local seen, n = {}, 0
		for _, c in chats() do
			if c.cwd and not seen[c.cwd] then
				seen[c.cwd] = true
				n += 1
			end
		end
		return if n > 0 then s("in_use", { n = n }) else ""
	end
	local function device(): string
		for _, d in sessions.devices:get() do
			if d.id == p.device then
				return if d.here then "" else d.name
			end
		end
		return ""
	end
	local art = look.of(p)
	return ui.column {
		class = "worktrees-project",
		w_full = true,
		ListRow {
			h = "$zeron.size.row",
			label = p.name,
			on_click = function()
				shown:toggle()
				if shown:peek() then
					data.refresh(p.id)
				end
			end,
			ui.row {
				w_full = true,
				h_full = true,
				px = "$space.2",
				gap = "$space.2",
				items = "center",
				ui.presence(function(): string
					return if shown:get() then "alt-arrow-down" else "alt-arrow-right"
				end, function(icon: string): Node
					return ui.div { color = "$text.tertiary", ds.Icon { name = icon :: any, size = 12 } }
				end),
				ds.Tile { size = 16, label = p.name, hue = art.hue, src = art.src, emoji = art.emoji, project = p.id },
				ui.text { p.name, literal = true, shrink = 1, min_w = 0, truncate = true, text_size = "$font.size.md", color = "$text.primary" },
				ui.text { device, literal = true, grow = 1, min_w = 0, truncate = true, text_size = "$font.size.sm", color = "$text.tertiary" },
				ui.presence(pressing, function(kind: string): Node
					return if kind == "" then ui.div {} else SessionRow.state(kind :: any)
				end, { shrink = 0 }),
				ui.text { count, literal = true, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			},
		},
		ui.show(shown, function(): Node
			return ui.column {
				w_full = true,
				pl = "$space.4",
				ui.show(function(): boolean
					local list = data.list(p.id)
					return list ~= nil and list.error ~= nil
				end, ui.text { t("unread_list"), px = "$space.2", py = "$space.1", text_size = "$font.size.sm", color = "$text.tertiary" }),
				ui.each(ui.computed(function(): { Row }
					local list = data.list(p.id)
					return if list then list.rows else {}
				end), function(_: Row, _i: number, now: State<Row>): Node
					return checkout_row(p, now, open, box)
				end, { key = function(row: Row): string
					return row.path
				end }),
			}
		end),
	}
end

local View = ui.component(function(props: { project: string }): Node
	local id = props.project
	local box = ui.ref()
	local open = ui.use_state("")
	local function project(): sessions.Project?
		return data.project(id)
	end
	local p = project()
	if not p then
		return Pane { state = { title = t("no_project"), icon = "folder" } }
	end
	-- Read as it comes into view, not while it's hidden.
	local seen = false
	ui.effect(function()
		local shows = (box.width or 0) > 0 and (box.height or 0) > 0
		if not shows then
			seen = false
		elseif not seen then
			-- (Seen once it is read: another size before that starts this over.)
			ui.after(0, function()
				seen = true
				data.refresh(id)
			end)
		end
	end)
	-- (A chat's turn ending may have changed its checkout.)
	local working = ui.computed(function(): number
		local n = 0
		for _, c in sessions.now:get().chats do
			if c.project == id and c.status == "working" then
				n += 1
			end
		end
		return n
	end)
	ui.effect(function()
		working:get()
		if seen then
			ui.after(300, function()
				data.refresh(id)
			end)
		end
	end)
	local list = ui.computed(function(): data.List
		return data.list(id) or { rows = {}, loading = true, at = 0 }
	end)
	local function part(idle: boolean): () -> { Row }
		return function(): { Row }
			local out = {}
			for _, row in list:get().rows do
				if (not row.main and #data.chats_in(p.device, row.path) == 0) == idle then
					table.insert(out, row)
				end
			end
			return out
		end
	end
	local used, idle = part(false), part(true)
	local others = ui.computed(function(): { sessions.Project }
		local out = {}
		for _, other in sessions.projects:get() do
			if other.id ~= id and other.git then
				table.insert(out, other)
			end
		end
		return out
	end)
	local function spare(): number
		local n = 0
		for _, row in list:get().rows do
			n += if M.spare(row, #data.chats_in(p.device, row.path)) then 1 else 0
		end
		return n
	end
	local function rows(of: () -> { Row }): Node
		return ui.each(ui.computed(of), function(_: Row, _i: number, now: State<Row>): Node
			return checkout_row(p, now, open, box)
		end, { key = function(row: Row): string
			return row.path
		end })
	end
	return ui.column {
		ref = box,
		w_full = true,
		h_full = true,
		min_h = 0,
		Pane {
			id = "worktrees",
			label = t("tab"),
			toolbar = {
				Pane.Meta {
					function(): string
						local rows = list:get().rows
						local size, all = 0, #rows > 0
						for _, row in rows do
							local own = data.size(row.path)
							if row.missing then
								continue
							elseif own then
								size += own
							else
								all = false
							end
						end
						local said = s("count", { project = p.name, n = #rows })
						return if all and size > 0 then `{said} · {M.bytes(size)}` else said
					end,
				},
				Pane.Space(),
				ui.show(function(): boolean
					return spare() > 0
				end, ds.Button {
					function(): string
						return s("clean_up", { n = spare() })
					end,
					size = "sm",
					tone = "ghost",
					on_click = function()
						local now = {}
						for _, row in list:peek().rows do
							if M.spare(row, #data.chats_in(p.device, row.path)) and M.safe(row) then
								now[row.path] = true
							end
						end
						ticked:set(now)
						clean_project:set(id)
						cleaning:set(true)
					end,
				}),
				ds.IconButton {
					icon = "refresh",
					size = "sm",
					label = t("refresh"),
					disabled = function(): boolean
						return list:get().loading
					end,
					on_click = function()
						data.refresh(id)
					end,
				},
				ds.Button {
					t("new"),
					size = "sm",
					tone = "secondary",
					on_click = function()
						route.new_chat(id)
					end,
				},
			},
			state = function(): any
				local now = list:get()
				if not p.git then
					return { title = t("no_git"), text = t("no_git_body"), icon = "worktree" }
				elseif #now.rows > 0 then
					return nil
				elseif now.loading then
					return { kind = "loading" }
				elseif now.error then
					local old = now.error == "outdated" or now.error == "refused" or not data.supports(p.device)
					return {
						kind = "error",
						title = t("unread_list"),
						text = if old then t("outdated") else now.error,
						actions = {
							{ label = ui.t("common.try_again"), on_click = function()
								data.refresh(id)
							end },
						},
					}
				end
				return { kind = "loading" }
			end,
			body = function(): Node
				return Pane.List {
					id = "worktrees-list",
					-- (What the columns are, over them.)
					ui.show(function(): boolean
						return (box.width or 0) >= 520
					end, ui.row {
						h = "$zeron.size.row",
						pl = "$space.2",
						pr = ui.raw(32, "the rows' own ⋯ and its gap"),
						gap = "$space.2",
						items = "center",
						ui.text { t("head_checkout"), grow = 1, text_size = "$font.size.sm", color = "$text.tertiary" },
						head("head_sync", 56),
						head("head_changes", 28),
						head("chats", 36),
						ui.div { w = 16, shrink = 0 },
						head("head_size", 48),
						head("head_used", 32),
					}),
					rows(used),
					ui.show(function(): boolean
						return #idle() > 0
					end, ui.row {
						h = "$zeron.size.row",
						px = "$space.2",
						gap = "$space.2",
						items = "center",
						ui.text { t("no_open_chats"), text_size = "$font.size.sm", color = "$text.tertiary" },
					}),
					rows(idle),
					ui.show(function(): boolean
						return #others:get() > 0
					end, ui.row {
						h = "$zeron.size.row",
						px = "$space.2",
						items = "center",
						ui.text { t("other_projects"), text_size = "$font.size.sm", color = "$text.tertiary" },
					}),
					ui.each(others, function(other: sessions.Project): Node
						return other_project(other, open, box)
					end, { key = function(other: sessions.Project): string
						return other.id
					end }),
				}
			end,
		},
		clean_dialog(),
	}
end)

M.View = View

-- The tab: the project it was opened for, or the open chat's.
function M.Tab(tab: any): Node
	return ui.presence(function(): string
		local of = tab.data and tab.data.project
		if data.project(of) then
			return of
		end
		local c = route.session:get()
		return if c then c.project or "" else ""
	end, function(id: string): Node
		return View { project = id }
	end, { w_full = true, grow = 1, min_h = 0 })
end

return M
