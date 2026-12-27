--!strict

local IconButton = require("@ds/icon_button").IconButton
local git = require("./ui/git")
local Dropdown = require("@ds/dropdown")
local Dialog = require("@ds/dialog").Dialog
local EmptyState = require("@ds/empty_state")
local progress = require("@ds/progress")
local Branches=require("./branches")
local SyncCounts=require("./sync_counts")
local fm=require("./fork_motion")
local Icon = require("@ds/icon")
local Button = require("@ds/button")
local HoverCard = require("@ds/hover_card")
local locale = require("@ds/locale")
local Menu = require("@ds/menu")
local GroupedMenu = require("./grouped_menu")
local Problems = require("./problems")

local SCOPES = { "working", "branch", "turn" }
local SCOPE_ICON: { [string]: string } = { working = "pen", branch = "git-branch", turn = "chat-round-line" }

local WIDE = 760

return function(zeron: any, Repo: any, words: any)
	local ChangesView = require("./changes")(zeron, Repo, words)
	local ForkChanges = require("./fork_changes")(zeron,Repo)
	local HistoryView, CommitView

	local taken: { [string]: boolean } = {}
	-- The last "Review changes" each chat's tab took, whether or not that tab is still there.
	local answered: { [string]: number } = {}

	-- What Changes is of: the work tree, the branch, the last turn (a chip
	-- of the panel's scale, the composer's footer's).
	-- (`measured`, Linux fork: its laid-out width, its group's minimum.)
	local function scope_chip(m: any, measured: State<number>): Node
		local value = ui.use_state(m.scope:peek() :: string?)
		ui.effect(function()
			local s = m.scope:get()
			if value:peek() ~= s then
				value:set(s)
			end
		end)
		local items: { any } = {}
		for _, s in SCOPES do
			table.insert(items, { value = s, label = zeron.s(`scope.{s}`), icon = SCOPE_ICON[s] })
		end
		local lit = ui.use_state(nil :: string?)
		return ui.row {
			id = "git-scope",
			shrink = 0,
			on_resize = function(size)
				if measured:peek() ~= size.w then
					measured:set(size.w)
				end
			end,
			Dropdown {
				value = value,
				items = items,
				search = false,
				tone = "chip",
				icon = function(): any
					return SCOPE_ICON[m.scope:get()] or "pen"
				end,
				label = zeron.s("scope.label"),
				trail = Icon { name = "alt-arrow-down", size = 12 },
				-- One line a scope; what the lit one is of, under them.
				trailing_item = function(item: any, is_lit: () -> boolean): Node
					ui.effect(function()
						if is_lit() then
							lit:set(item.value)
						end
					end)
					return Menu.check(function(): boolean
						return value:get() == item.value
					end)
				end,
				extra = ui.text {
					function(): string
						return zeron.s(`scope.{lit:get() or m.scope:get()}_about`)
					end,
					px = "$space.2",
					py = "$space.1",
					min_h = 40,
					wrap = true,
					text_size = "$font.size.sm",
					line_height = "$font.line.sm",
					color = "$text.secondary",
				},
				width = 280,
				placement = { side = "bottom", align = "start", offset = 4 },
				on_choose = function(chosen: string)
					m.set_scope(chosen, nil)
				end,
			},
		}
	end

	local function base_chip(m: any, wrapped: State<boolean>): Node
		local value = ui.use_state(nil :: string?)
		ui.effect(function()
			local c = m.changes:get()
			local s = m.status:get()
			local now = m.base:get() or (c and c.base) or (s and s.base)
			if value:peek() ~= now then
				value:set(now)
			end
		end)
		local items = ui.computed(function(): { any }
			local out: { any } = {}
			local list = m.branches:get()
			local current = value:get()
			if not list then
				if current then
					table.insert(out, { value = current, label = current, icon = "git-branch" })
				end
				return out
			end
			for _, b in list do
				if not b.current then
					table.insert(out, { value = b.name, label = b.name, icon = if b.remote then "cloud" else "git-branch" })
				end
			end
			return out
		end)
		return fm.show(function(): boolean
			return m.scope:get() == "branch"
		end, ui.row {
			id = "git-base",
			shrink = 0,
			h = 24,
			pl = function(): any
				if not wrapped:get() then
					return 0
				end
				local tight = (ui.theme.get("zeron.space.tight") :: number?) or 6
				return ui.raw(tight * 2 + 12, "where a chip's words start: its padding, glyph and gap")
			end,
			items = "center",
			gap = "$space.1",
			ui.text {
				zeron.t("scope.against"),
				class = "git-against",
				shrink = 0,
				mb = "$zeron.space.hair",
				text_size = "$font.size.sm",
				color = "$text.secondary",
			},
			Dropdown {
				value = value,
				items = items,
				tone = "chip",
				icon = "git-branch",
				placeholder = zeron.t("scope.base_choose"),
				search = zeron.t("branches.search"),
				label = zeron.s("scope.base_label"),
				width = 280,
				placement = { side = "bottom", align = "start", offset = 4 },
				on_open = function()
					m.load_branches()
				end,
				on_choose = function(chosen: string)
					m.set_scope("branch", chosen)
				end,
			},
		})
	end

	-- (Linux fork) Whose changes these are, by the checkout's name, and the way
	-- to the project's others: the app's Worktrees tab.
	-- (`tight`: the bar short of room, its glyph alone.)
	local function checkout_chip(id: string, panel: any, tight: () -> boolean): Node
		-- (The chat's row can come after the tab, or move to another checkout.)
		return ui.presence(function(): string
			local chat = zeron.context_of("session", id)
			local project = if chat and chat.project then zeron.context_of("project", chat.project) else nil
			if not chat or not chat.cwd or not project or not project.path then
				return ""
			end
			return `{if chat.cwd == project.path then "folder" else "worktree"}:{chat.cwd}`
		end, function(at: string): Node
			local icon, cwd = string.match(at, "^(%a+):(.+)$")
			if not cwd then
				return ui.div {}
			end
			local name = if icon == "folder" then locale.s("ds.where.main") else string.match(cwd, "([^/\\]+)[/\\]*$") or cwd
			return Button {
				id = "git-checkout",
				label = `Checkout {name}`,
				size = "xs",
				tone = "ghost",
				tooltip = HoverCard.Tip {
					px = "$space.2",
					py = "$space.1",
					max_w = 360,
					ui.text { cwd, literal = true, wrap = true, font = "$font.mono", text_size = "$font.size.xs", color = "$text.primary" },
				},
				on_click = function()
					if panel then
						panel.open_tab { kind = "worktrees", title = "Worktrees" }
					end
				end,
				Icon { name = icon :: any, size = 14 },
				ui.show(function(): boolean
					return not tight()
				end, ui.text { name, literal = true, truncate = true, min_w = 0, max_w = 120 }),
			}
		end, { shrink = 0 })
	end

	local problems = Problems(zeron, words)
	return ui.component(function(props: { tab: any, view: string, panel: any? }): Node
		-- Restored tabs should not start a checkout watcher for a disabled view.
		if props.view == "history" and not Repo.HISTORY then
			return EmptyState { icon = "git-commit", title = "History is off", body = "This build leaves Git history out. Close this tab.", size = "sm", fill = true }
		end
		if not CommitView and (props.view == "history" or props.view == "commit") then
			HistoryView, CommitView = require("./history")(zeron, Repo, words)
		end
		local data = props.tab.data or {}
		local here = zeron.context("session")
		local id = data.session or (here and here.id)
		if type(id) ~= "string" or id == "" then
			return EmptyState { icon = "git-branch", title = zeron.s("tab.no_session_title"), body = zeron.s("tab.no_session_body"), fill = true }
		end
		local m = Repo.get(id)
		local shows = ui.use_state(false)
		m.watch(shows)
		local view = props.view
		local asked = `{id}|{data.opened or ""}|{data.scope or ""}`
		if not taken[asked] then
			taken[asked] = true
			if data.scope == "working" or data.scope == "branch" or data.scope == "turn" then
				m.set_scope(data.scope, nil)
			end
		end
		-- "Review changes" on a turn, asked again while this tab is open.
		local source = ui.shared("zeron.source_control", nil :: any)
		local reviewing = false
		ui.effect(function()
			local ask = source:get()
			if view ~= "changes" or type(ask) ~= "table" or ask.chat ~= id or ask.n == answered[id] then
				return
			end
			answered[id] = ask.n
			reviewing = true
			m.set_scope(ask.scope, nil)
		end)
		-- (A turn whose start wasn't seen has nothing to compare with: what
		-- it changed is in the working tree.)
		ui.effect(function()
			local problem, changes = m.changes_problem:get(), m.changes:get()
			if reviewing and m.scope:get() == "turn" and (problem or changes) then
				reviewing = false
				if problem and problem.code == "no_turn" then
					ui.after(0, function()
						m.set_scope("working", nil)
					end)
				end
			end
		end)
		local width = ui.use_state("")
		local scope_wrapped = ui.use_state(false)
		local scope_w = ui.use_state(0)

		-- The bar in a narrow panel: the checkout's name goes, then the sync
		-- button's words. Refresh and ⋯ keep their place at any width.
		local bar = ui.ref()
		local function under(w: number): () -> boolean
			return function(): boolean
				local now = bar.width or 0
				return now > 0 and now < w
			end
		end
		local head = ui.row {
			id = "git-head",
			ref = bar,
			w_full = true,
			min_h = "$zeron.size.bar",
			py = ui.raw(6, "a 36 bar of 24 controls"),
			pr = "$space.1",
			shrink = 0,
			gap = "$space.1",
			items = "start",
			checkout_chip(id, props.panel or zeron.context("panel"), under(520)),
			if view == "changes"
				then ui.row {
					id = "git-scope-group",
					-- (Linux fork) Never narrower than the scope chip, as
					-- measured: its words fade, so its own minimum is its glyph.
					min_w = function(): number
						return scope_w:get()
					end,
					flex_wrap = true,
					gap = "$space.1",
					items = "center",
					on_resize = function(size)
						local now = size.h > 30
						if scope_wrapped:peek() ~= now then
							scope_wrapped:set(now)
						end
					end,
					scope_chip(m, scope_w),
					base_chip(m, scope_wrapped),
				}
				else ui.div {},
			problems(m, view),
			-- (Linux fork) The branch takes only the room left over: a long
			-- name fades instead of pushing the scope and controls.
			ui.row {
				id = "git-branch-room",
				grow = 1,
				basis = 0,
				min_w = function(): number
					return if under(400)() then 0 else 48
				end,
				justify = "end",
				items = "center",
				Branches.Button(m),
			},
			-- At its end, as the browser's page controls are.
			ui.row {
				id = "git-head-controls",
				shrink = 0,
				gap = "$space.1",
				items = "center",
				SyncCounts(m, under(480)),
				IconButton {
					id = "git-refresh",
					icon = "refresh",
					label = "Refresh",
					tone = "quiet",
					disabled = function(): boolean
						return m.workbench.busy:get() or m.acting:get() ~= nil
					end,
					on_click = function()
						m.workbench.refresh_remote()
					end,
				},
				GroupedMenu(m),
			},
		}

		local function phase(): string
			local p = m.problem:get()
			if p and not m.status:get() then
				return `problem:{p.reason}:{p.code or ""}`
			end
			if not m.status:get() or width:get() == "" then
				return "asking"
			end
			return `ready:{view}:{width:get()}:{m.scope:get()}`
		end
		local content = ui.presence(phase, function(key: string): Node
			if key == "asking" then
				return ui.column {
					w_full = true,
					grow = 1,
					items = "center",
					justify = "center",
					gap = "$space.3",
					progress.ProgressRing { size = 20, tone = "neutral", label = zeron.s("loading") },
					ui.text { zeron.t("tab.asking"), text_size = "$font.size.sm", color = "$text.tertiary" },
				}
			end
			local problem = string.match(key, "^problem:")
			if problem then
				local p = m.problem:peek()
				local said = words(p, m.status:peek())
				return EmptyState {
					icon = if p.code == "not_a_repo" or p.code == "no_checkout"
						then "folder"
						elseif p.reason == "offline" or p.reason == "timeout" then "wifi-off"
						else "plug-circle",
					title = said.title,
					body = said.body,
					action = if said.retry
						then {
							label = zeron.s("try_again"),
							on_click = function()
								m.refresh(true)
							end,
						}
						else nil,
					fill = true,
				}
			end
			local which, layout = string.match(key, "^ready:([^:]+):([^:]+)")
			local wide = layout == "wide"
			if which == "history" then
				return HistoryView { model = m, wide = wide, panel = props.panel }
			elseif which == "commit" then
				local c = data.commit
				if type(c) ~= "table" or type(c.sha) ~= "string" then
					return EmptyState { icon = "git-commit", title = zeron.s("history.pick_title"), body = zeron.s("history.pick_body"), size = "sm", fill = true }
				end
				return CommitView { model = m, c = c, wide = wide, panel = props.panel }
			end
			if m.scope:peek()=="working" then return ForkChanges {model=m,wide=wide,panel=props.panel} end
			return ChangesView { model = m, wide = wide }
		end, fm.swap { w_full = true, grow = 1, min_h = 0 })

		return ui.column {
			id = "git-tab",
			Branches.View {model=m},
			Dialog {open=m.workbench.commit_ask,title="Stage all changes and commit?",body="There are no staged changes. This will stage the current working changes in this repository before committing.",confirm={label="Stage all and commit",on_click=m.workbench.confirm_commit}},
			class = "git-tab",
			-- Also keep menus solid when the layout plugin is disabled.
			theme = { ["zeron.menu.tint"] = "alpha({zeron.menu.solid}, 1)", ["zeron.menu.blur"] = 0,
				["menu.bg"] = "{zeron.menu.tint}" },
			w_full = true,
			h_full = true,
			on_visible = function(now: boolean)
				if shows:peek() ~= now then
					shows:set(now)
				end
			end,
			px = "$space.2",
			pt = if view == "commit" then "$space.3" else nil,
			pb = "$space.2",
			gap = "$space.1",
			on_resize = function(size)
				if size.w <= 0 then
					return
				end
				local now = if size.w >= WIDE then "wide" else "narrow"
				if width:peek() ~= now then
					width:set(now)
				end
			end,
			-- (The head once there's a branch to say: until then, nothing
			-- it would say is known.)
			-- (A commit's tab has none: it's the commit's, not the checkout's.)
			fm.show(function(): boolean
				return view ~= "commit" and m.status:get() ~= nil
			end, head),
			content,
		}
	end)
end
