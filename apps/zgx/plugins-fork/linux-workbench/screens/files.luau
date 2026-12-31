local Prefs=require("./prefs")
-- The session page's files: its folder's tree beside the file open, one band
-- across both (ds.FilesPane, the gallery's Files page), on the session's
-- device. Folders are read as they open, a file as it is picked; typing
-- into the file and ⌘S saves it; what changes on disk shows as it happens
-- (the tree in place, keeping its folds and scroll; the file followed, or,
-- under unsaved edits, a question which to keep).
--
--   Files.Pane { project = route.project, session = route.session }
--
-- Each is a value, a state or a function, followed as it changes: a
-- session { id, device?, cwd? } (or its id), a project { id, device?,
-- path?, name? } (or its id). Without either it reads the shell's route.
-- `radius`: the corner of the card it stands in, so its bars' buttons sit
-- concentric in it.
--
-- Plugins: the pane is `hook:files.pane`, the tree's tools
-- `hook:files.tree.tools`, the file's header actions
-- `hook:files.header.actions`, its notice `hook:files.notice`.
-- Deleting's question is out of their reach.

local ds = require("@ds")
local Tooltip = require("@ds/tooltip")
local control = require("@ds/control")
local token = require("@ds/token")
local Menu = require("@ds/menu")
-- The workbench owns its flat pane; file operations stay in the stock workspace.
local FilesPane = require("./files_pane")
local Workspace = require("@app/screens/files/workspace")
local comments = require("@app/screens/files/comments")
local prefs = require("@app/screens/settings/prefs")
local api = require("@app/screens/files/api")
local paths = require("@app/screens/files/paths")
local Search = require("./files_search")
local Notice = require("../ui/fork_notice")
local fm = require("../ui/fork_motion")

type Workspace = Workspace.Workspace
type View = Workspace.View

local menus: any = nil
do
	local ok, found = pcall(function()
		return (require :: any)("@app/screens/plugins/menus")
	end)
	if ok then
		menus = found
	end
end

export type Props = {
	project: any?,
	session: any?,
	radius: string?,
	view: string?,
	on_open_in_new_tab: ((path: string) -> ())?,
	initial: string?,
	open_elsewhere: ((path: string, at: any?) -> boolean)?,
	on_add_to_chat: ((paths: { string }, root: string?) -> ())?,
	escape_hint: string?,
	[any]: any,
}

local M = {}
local finders: {[string]: any}={}
function M.find(id: string): boolean
    local entry=finders[id];if not entry then return false end
    local doc=entry.doc:peek();if not doc or type(doc.text)~="string" then return false end
    entry.open:set(true);return true
end
-- Project Services checks only the checkout about to be removed. A workspace
-- may be shared by several chats, so take the tab owner from the panel.
local panels = require("@app/screens/panel/state")
local unsaved = ui.shared("files.unsaved_editors", {} :: { any })
local wanted = ui.shared("files.focus_editor", nil :: string?)
ui.effect(function()
	local writes = Workspace.pending_writes:get()
	local editors, linked = {}, {}
	for key, panel in panels.sessions:get() do
		for _, tab in panel.tabs do
			if tab.kind ~= "files" then continue end
			local path, dirty = Workspace.view_file(tab.id)
			if not path then continue end
			local target = Workspace.view_target(tab.id)
			if not target then continue end
			local writing = false
			for id, write in writes do
				if write.tab == tab.id and write.path == path and write.root == target.root and write.device == target.device then
					writing, linked[id] = true, true
				end
			end
			if dirty or writing then
				table.insert(editors, { device = target.device, root = target.root, path = path, saving = writing,
					tab = tab.id, chat = string.match(key, "^chat:(.+)$") })
			end
		end
	end
	for id, write in writes do
		if not linked[id] then
			table.insert(editors, { device = write.device, root = write.root, path = write.path, saving = true })
		end
	end
	unsaved:set(editors)
end)
ui.effect(function()
	local id = wanted:get()
	if not id then return end
	wanted:set(nil)
	for _, editor in unsaved:peek() do
		if editor.tab == id and editor.chat then
			require("@app/screens/shell/route").open_session(editor.chat)
			panels.choose(`chat:{editor.chat}`, id)
			require("@app/screens/shell/view").set_files(true)
			return
		end
	end
end)

local function add_to_chat_fn(): ((paths: { string }, root: string?) -> ())?
	local ok, shared = pcall(function(): any
		return (require :: any)("@app/screens/chat/shared")
	end)
	if ok and shared and type(shared.add_to_chat) == "function" then
		return shared.add_to_chat
	end
	return nil
end
local add_to_chat = add_to_chat_fn()

local LIMIT = 8 * 1024 * 1024

-- Whether the tree shows beside the file: remembered, as the app would.
local tree_shown = Prefs.persist("files_tree", true)

type Where = { key: string, target: api.Target, name: string }

local function where_of(project: any, session: any): Where?
	local target = paths.target_of(project, session)
	if not target then
		return nil
	end
	local pv: any = control.value(project)
	local root = target.root
	local name: string = (if type(pv) == "table" then pv.name :: string? else nil)
		or (if root then string.match(root, "[^/]+$") else nil)
		or ui.t("files.name_fallback"):get()
	local key = `{target.device or "here"}:{root or target.chat or target.space}`
	return { key = key, target = target, name = name }
end

local DeleteQuestion = ui.component(function(props: { w: Workspace }): Node
	local w = props.w
	local asking = ui.use_state(false)
	ui.effect(function()
		asking:set(w.confirm:get() ~= nil)
	end)
	ui.effect(function()
		if not asking:get() and w.confirm:peek() ~= nil then
			w.confirm:set(nil)
		end
	end)
	return ui.div {
		ds.Dialog {
			open = asking,
			title = ui.t("files.delete.title") :: any,
			tone = "danger",
			confirm = {
				label = ui.t("common.delete") :: any,
				on_click = function()
					Workspace.confirm_delete(w)
				end,
			},
			ui.text {
				function(): string
					local paths = w.confirm:get() or {}
					if #paths == 1 then
						return ui.t("files.delete.one", { name = Workspace.base_name(paths[1]) }):get()
					end
					return ui.t("files.delete.many", { n = #paths }):get()
				end,
				literal = true,
				wrap = true,
				text_size = "$font.size.md",
				color = "$text.secondary",
			},
		},
	}
end)

-- What went wrong, in a bar beside the files, never over them (../ui/
-- fork_notice): in the directory's row, or by the file's name while the tree
-- is hidden (`here`).
local function notice(w: Workspace, id: string, align: "start" | "end", here: () -> boolean): Node
	local function dismiss()
		w.problem:set(nil)
	end
	return ui.div { hook = "files.notice", shrink = 0, Notice {
		id = id,
		align = align,
		items = function(): { Notice.Item }
			local p = w.problem:get()
			if not p or not here() then
				return {}
			end
			local args: { [string]: any } = { name = p.name or "" }
			if p.what == "files.workspace.not_revealed" then
				args.platform = ds.Locale.platform()
			end
			return { {
				tone = "warning",
				title = ui.t(p.what, args):get(),
				body = if p.why_key then ui.t(p.why_key):get() else p.why or "",
				action = if p.retry == true
					then {
						label = ui.t("common.try_again") :: any,
						on_click = function()
							local retry = w.retry
							w.problem:set(nil)
							if retry then
								retry()
							end
						end,
					}
					else nil,
				dismiss = dismiss,
			} }
		end,
		-- (Saved by itself as you type: never opened over your typing.)
		eager = function(): boolean
			return not prefs.autosave:get()
		end,
	} }
end

local function folder(w: Workspace, v: View, props: Props, here: () -> Where?): Node
	Search.workspace = w
    local find_open=ui.use_state(false)
    local finder={open=find_open,doc=v.doc};finders[v.id]=finder
    ui.on_cleanup(function() if finders[v.id]==finder then finders[v.id]=nil end end)
	-- A review comment being written in this view: where, and (editing
	-- one staged) which; its words. Kept by the view, across a reload.
	local draft = ui.state(`files_comment:{v.id}`, nil :: { path: string, line: number, editing: string? }?)
	local draft_text = ui.state(`files_comment_text:{v.id}`, "")
	local reveal_line = ui.state(`files_reveal:{v.id}`, nil :: any)
	ui.effect(function()
		local want = Workspace.lines:get()[v.id]
		local d = v.doc:get()
		if want and d and d.path == want.path and d.state == "ready" then
			ui.batch(function()
				Workspace.lines:set_key(v.id, nil)
				reveal_line:set(want.at)
			end)
		end
	end)
	ui.effect(function()
		local now = here()
		if now and now.key == w.key then
			w.target = now.target
		end
	end)
	ui.on_cleanup(Workspace.watch(w))
	ui.after(0, function()
		if not w.listed then
			Workspace.load(w, "")
		end
	end)
	ui.effect(function()
		Workspace.drain(w, api.events:get())
	end)
	ui.effect(function()
		api.git:get()
		Workspace.apply_git(w)
	end)
	if props.initial and v.active:peek() == nil and v.doc:peek() == nil then
		v.active:set(props.initial)
	end
	local d = v.doc:peek()
	local last: string? = if d and w.meta[d.path] then d.path else nil
	ui.effect(function()
		local a = v.active:get()
		if a == last then
			return
		end
		-- (Renamed, it is the same file: it stays here, its edits with it.)
		local moved = a ~= nil and last ~= nil and w.moved[a] == last
		if a and not moved and props.open_elsewhere and props.open_elsewhere(a) then
			v.active:set(last)
			return
		end
		if last and a and not moved and props.on_open_in_new_tab and v.dirty:peek() then
			v.active:set(last)
			props.on_open_in_new_tab(a)
			return
		end
		last = a
		Workspace.open(v, a)
	end)
	-- The file as last committed, for the bars beside changed lines: Source
	-- control reads it (zeron-git/init.luau), asked as the file opens and as
	-- git's word on it changes.
	local heads = ui.shared("files.heads", {} :: { [string]: string })
	local head_wanted = ui.shared("files.head_wanted", nil :: any)
	local function head_key(path: string): string
		return `{w.key}\n{path}`
	end
	local asked = ""
	ui.effect(function()
		local d = v.doc:get()
		if d and d.state == "ready" and d.status == "modified" and w.target.root then
			local meta = w.meta[d.path]
			local now = `{d.path}\n{if meta then meta.hash or "" else ""}`
			if now ~= asked then
				asked = now
				head_wanted:set({ key = head_key(d.path), device = w.target.device, cwd = w.target.root, path = d.path })
			end
		elseif d and d.state == "ready" then
			asked = ""
		end
	end)
	local commands = v.commands
	local function selected(): string
		return if commands.selected then commands.selected() else ""
	end
	Search.selected = selected
	ui.on_cleanup(function()
		if Search.selected == selected then
			Search.selected = nil
		end
	end)
	local query = ui.debounced(w.filter, 160)
	-- (Asked again as the folder changes, or its refresh is pressed: a file
	-- added since is found too.)
	local again = ui.use_state(0)
	local found = ui.resource(function(): any
		local q = query:get()
		again:get()
		local _ = (api.events:get() :: any)[w.key]
		if #q < 2 or string.find(q, "/", 1, true) then
			return nil
		end
		return api.search(w.target, q):await()
	end)
	ui.effect(function()
		local list = found.data:get()
		if list then
			Workspace.place_found(w, list)
		end
	end)

	local radius = props.radius
	local function here(): boolean
		return w.here:get()
	end
	local function session_id(): string?
		return w.target.chat
	end
	local function more_menu(path: string, kind: string): { any }
		local entries = if menus then menus.entries("file", { path = path, kind = kind, session = session_id() }) else {}
		if kind == "folder" then
			entries = table.clone(entries)
			table.insert(entries, {label=ui.t("files.root.find_in_folder"):get(),icon="magnifer",on_select=function() Search.show(path) end})
		end
		return entries
	end
	local function reveal(path: string)
		Workspace.reveal(w, path)
	end
	local function open_external(path: string)
		Workspace.open_external(w, path)
	end
	-- In a panel a file chosen in the tree opens in a tab of its own, or goes to
	-- the tab that has it. The tab with no file of its own is the tree, the whole
	-- of it; a file's tab is the file, the whole of it, its tree hidden until the
	-- toggle asks for it.
	local open_tab = props.on_open_in_new_tab
	local tree_tab = open_tab ~= nil and props.initial == nil
	local shown = if open_tab then ui.state(`files_tree_shown:{v.id}`, tree_tab) else tree_shown
	-- A match of Find in Files opens beside its list, in the tree's tab: it goes
	-- as the tree comes back, unless it has edits not saved.
	if tree_tab then
		ui.effect(function()
			if Search.mode:get() ~= "code" and v.active:peek() and not v.dirty:peek() then
				v.active:set(nil)
			end
		end)
	end
	-- What folder this is, over its files, with what acts on all of them.
	local function refresh()
		Workspace.resync(w)
		again:set(again:peek() + 1)
	end
	local where = w.target.root or w.name
	local root_open = ui.use_state(false)
	local root_menu = ds.IconButton {
		icon = "more-horizontal",
		label = ui.t("files.root.actions"),
		size = "md",
		tone = "quiet",
		tooltip = false,
		lit = root_open,
		on_click = function()
			root_open:toggle()
		end,
	}
	local function choice(icon: any, label: any, run: () -> (), shortcut: string?): Node
		return Menu.Row {
			icon = icon,
			label = label,
			shortcut = shortcut,
			on_click = function()
				root_open:set(false)
				run()
			end,
		}
	end
	local tree_out = ui.use_state(true)
	local function tree_row_shows(): boolean
		return tree_out:get() and Search.mode:get() ~= "code"
	end
	local root_row = ui.row {
		id = "fork-files-directory",
		w_full = true,
		h = "$zeron.size.row",
		shrink = 0,
		pl = "$space.3",
		pr = "$space.1",
		gap = "$space.2",
		items = "center",
		tooltip = Tooltip.of(where),
		ui.div { shrink = 0, color = "$text.tertiary", ds.Icon { name = "folder", size = 16 } },
		ui.text { w.name, literal = true, shrink = 0, text_size = "$font.size.md", weight = "$font.weight.medium", color = "$text.primary" },
		ds.FadeText {
			function(): string
				for _, c in require("@account/sessions").now:get().chats do
					if c.id == w.target.chat then
						return c.branch or ""
					end
				end
				return ""
			end,
			grow = 1,
			min_w = 0,
			font = "$font.mono",
			text_size = "$font.size.sm",
			color = "$text.tertiary",
		},
		notice(w, "files-problem", "start", tree_row_shows),
		ui.menu(Menu.panel {
			open = root_open,
			anchor = root_menu,
			placement = { side = "bottom", align = "end", offset = 4 },
			w = "$zeron.menu.width",
			Menu.Group {
				choice("magnifer", ui.t("files.root.find"), function() Search.show() end, "cmd+shift+f"),
				choice("refresh", ui.t("files.root.refresh"), refresh),
				choice("copy", ui.t("files.root.copy_path"), function() ui.clipboard.write(where) end),
			},
		}),
	}
	local pane = FilesPane {
		id = "files-pane",
		hook = "files.pane",
		shown = shown,
		out = tree_out,
		-- Narrow with a file open, the tree over it: kept by the view, so a
		-- pane made again shows it as it was.
		over = ui.state(`files_tree_over:{v.id}`, false),
		alone = function(): boolean
			return tree_tab and v.active:get() == nil
		end,
		room = w.pane_room,
		head = "line",
		-- (A match of Find in Files opens here, beside the list it's stepped through.)
		open_at = function(path: string, at: any)
			-- Resolve an existing editor before queuing a reveal on this view.
			if path ~= v.active:peek() and props.open_elsewhere and props.open_elsewhere(path, at) then
				return
			end
			if v.dirty:peek() and path ~= v.active:peek() then
				local s: any = control.value(props.session)
				require("@app/screens/panel").open_file(s, path, control.value(props.project), at)
				return
			end
			Workspace.show_line(v.id, path, at)
			v.active:set(path)
		end,
		w_full = true,
		grow = 1,
		min_h = 0,
		rounded = radius,
		theme = if radius then { zeron = { icon_button = { radius = control.nest(radius, 1, 6) } } } else nil,
		tree = {
			model = w.model,
			active = v.active,
			reveal = v.reveal,
			offset = w.offset,
			folds = w.folds,
			filter = w.filter,
			show_ignored = w.all,
			revision = w.revision,
			trash = false,
			on_open = function(path: string): any
				if open_tab and path ~= v.active:peek() then
					open_tab(path)
					return true
				end
				return nil
			end,
			hooks = { tools = "files.tree.tools" },
			top = root_row,
			loading = function(): boolean
				w.revision:get()
				return w.status:get() == "loading" or not w.listed
			end,
			on_expand = function(path: string)
				Workspace.load(w, path)
			end,
			on_rename = function(from: string, to: string): string?
				return Workspace.rename(w, from, to)
			end,
			on_move = function(paths: { string }, into: string): string?
				return Workspace.move(w, paths, into)
			end,
			on_create = function(path: string, dir: boolean): string?
				return Workspace.create(w, path, dir)
			end,
			on_delete = function(paths: { string }, confirmed: boolean): string?
				return Workspace.delete(w, paths, confirmed)
			end,
			on_reveal = reveal,
			openable = here,
			more_menu = more_menu :: any,
			on_open_new = props.on_open_in_new_tab,
			on_add_to_chat = props.on_add_to_chat or add_to_chat,
		},
		viewer = {
			id = "file-viewer",
            find_open=find_open,
			commands = commands,
			notice = notice(w, "file-problem", "end", function(): boolean
				return not tree_row_shows()
			end),
			base_text = function(path: string): string?
				local d = v.doc:get()
				return if d and d.path == path and d.status == "modified" then heads:get()[head_key(path)] else nil
			end,
			-- (What's under it, for plugins: the open file, as a token.)
			provide = {
				file = ui.computed(function(): string?
					local d = v.doc:get()
					return if d then token.file(d.path) else nil
				end),
			},
			doc = v.doc,
			drafts = w.drafts,
			keeps = function(): boolean
				return not v.closed
			end,
			rendered = ui.state(`files_rendered:{v.id}`, true),
			places = w.places,
			root = w.name,
			limit = LIMIT,
			hooks = { actions = "files.header.actions" },
			on_save = function(path: string, text: string)
				Workspace.save(v, path, text)
			end,
			wrap_default = function(): boolean
				return prefs.word_wrap:get()
			end,
			autosave = function(): number?
				return if prefs.autosave:get() then prefs.autosave_delay:get() else nil
			end,
			blocks = function(): { any }
				local d = v.doc:get()
				if not d then
					return {}
				end
				local out: { any } = {}
				local writing = draft:get()
				for _, c in comments.of(w.target.root, d.path) do
					if not (writing and writing.editing == c.id) then
						table.insert(out, { key = c.id, line = c.line, kind = "comment", body = c.body })
					end
				end
				if writing and writing.path == d.path then
					table.insert(out, { key = "draft", line = writing.line, kind = "draft" })
				end
				return out
			end,
			block_view = function(b: any, c: any): Node
				local d = v.doc:peek()
				local path = if d then d.path else ""
				if b.kind == "draft" then
					return ds.InlineComposer {
						inset = c.inset,
						joined = c.joined,
						reveal = c.reveal,
						location = `{path}:{b.line}`,
						value = draft_text,
						placeholder = ui.t("files.comment.placeholder") :: any,
						submit = ui.t("files.comment.submit") :: any,
						hint = ui.t("files.comment.goes_with"),
						on_cancel = function()
							draft:set(nil)
							draft_text:set("")
						end,
						on_submit = function(text: string)
							local body = string.match(text, "^%s*(.-)%s*$") or ""
							local writing = draft:peek()
							if body ~= "" and writing then
								if writing.editing then
									comments.edit(writing.editing, body)
								else
									comments.add({ path = writing.path, line = writing.line, body = body, root = w.target.root })
								end
							end
							draft:set(nil)
							draft_text:set("")
						end,
					}
				end
				return ds.InlineBlock {
					inset = c.inset,
					joined = c.joined,
					ds.CommentCard {
						-- zgx-lint: allow(untracked-get)
						author = { id = "me", name = ui.t("files.comment.you"):get() },
						body = b.body,
						mine = true,
						compact = true,
						badge = ui.text { ui.t("files.comment.line", { n = b.line }), shrink = 1, min_w = 0, truncate = true, text_size = "$font.size.sm", color = "$text.tertiary" },
						on_edit = function()
							draft_text:set(b.body)
							draft:set({ path = path, line = b.line, editing = b.key })
						end,
						on_delete = function()
							comments.remove(b.key)
						end,
					},
				}
			end,
			on_add_block = if comments.available()
				then function(line: number)
					local d = v.doc:peek()
					if d then
						draft_text:set("")
						draft:set({ path = d.path, line = line })
					end
				end
				else nil,
			on_block_moved = function(key: string, line: number)
				local writing = draft:peek()
				if key == "draft" and writing then
					local moved = table.clone(writing)
					moved.line = line
					draft:set(moved)
				else
					comments.move(key, line)
				end
			end,
			picture = function(path: string, src: string): string?
				return Workspace.picture(w, path, src)
			end,
			on_link = function(path: string, target: string)
				local to = Workspace.relative(path, target)
				if not to or to == path then
					return
				end
				local id = w.model.by_path[to]
				if id and w.model.nodes[id].dir then
					v.reveal:set(to)
				else
					v.active:set(to)
				end
			end,
			-- A line asked for, an editor's only once its file is the one
			-- showing: the editor it replaces stays while it fades (`mode =
			-- "wait"`), and took the line itself, the new file opening at its top.
			reveal_for = function(path: string): State<any>
				local reveal = ui.use_state(nil :: any)
				ui.effect(function()
					local at = reveal_line:get()
					local d = v.doc:get()
					if at ~= nil and d and d.path == path then
						ui.batch(function()
							reveal_line:set(nil)
							reveal:set(at)
						end)
					end
				end)
				return reveal
			end,
			escape_hint = props.escape_hint,
			code_size = function(): number?
				local size = (prefs :: any).code_font_size
				return if size then size:get() else nil
			end,
			on_dirty = function(path: string, on: boolean)
				w.dirty[path] = if on then true else nil
				local open = v.doc:peek()
				if open and open.path == path and v.dirty:peek() ~= on then
					v.dirty:set(on)
				end
			end,
			on_crumb = function(dir: string)
				Search.mode:set("files")
				v.reveal:set(if dir == "" then nil else dir)
			end,
			on_retry = function(path: string)
				Workspace.open(v, path)
			end,
			on_discard = function(path: string)
				Workspace.discard(v, path)
			end,
			on_reveal = reveal,
			on_open_default = open_external,
			on_open_editor = open_external,
			openable = here,
			more_menu = more_menu :: any,
		},
	}
	return ui.column {
		w_full = true,
		h_full = true,
		min_h = 0,
		ui.presence(function(): string
			local s = w.status:get()
			return if s == "offline" or s == "failed" then s else "pane"
		end, function(kind: string): Node
			if kind == "pane" then
				return pane
			end
			return ds.EmptyState {
				icon = "folder",
				tone = "danger",
				size = "sm",
				fill = true,
				title = (if kind == "offline" then ui.t("files.unreachable.title") else ui.t("files.unreadable.title")) :: any,
				body = (if kind == "offline"
					then ui.t("files.unreachable.body")
					else ui.t("files.unreadable.body")) :: any,
				action = {
					label = ui.t("common.try_again") :: any,
					on_click = function()
						w.status:set("loading")
						Workspace.load(w, "")
					end,
				},
			}
		end, fm.swap { w_full = true, grow = 1, min_h = 0 }),
		DeleteQuestion { w = w },
	}
end

local Folder = ui.component(function(props: Props): Node
	local project, session = props.project, props.session
	if project == nil and session == nil then
		local route = require("@app/screens/shell/route") :: any
		project, session = route.project, route.session
	end
	local here = ui.computed(function(): Where?
		return where_of(project, session)
	end)
	local function now(): Where?
		return here:get()
	end
	local box: { [any]: any } = {}
	for k, v in props do
		if k ~= "project" and k ~= "session" and k ~= "radius" and k ~= "children" and k ~= "view" and k ~= "on_open_in_new_tab" and k ~= "initial" and k ~= "open_elsewhere" and k ~= "on_add_to_chat" and k ~= "escape_hint" then
			box[k] = v
		end
	end
	if box.w == nil and box.w_full == nil then
		box.w_full = true
	end
	if box.h == nil and box.h_full == nil and box.grow == nil then
		box.h_full = true
	end
	box.min_h = box.min_h or 0
	box[#box + 1] = ui.presence(function(): string
		local w = here:get()
		return if w then w.key else ""
	end, function(key: string): Node
		local w = here:peek()
		if key == "" or not w then
			return ds.EmptyState {
				icon = "folder",
				size = "sm",
				fill = true,
				title = ui.t("files.none.title") :: any,
				body = ui.t("files.none.body") :: any,
			}
		end
		local ws = Workspace.get(w.key, w.target, w.name)
		local v = Workspace.view(ws, props.view or `pane:{w.key}`)
		local ok, built = pcall(folder, ws, v, props, now)
		if ok then
			return built
		end
		print(`zeron-zgx: the files pane didn't build: {built}`)
		return ds.EmptyState {
			icon = "danger-triangle",
			size = "sm",
			fill = true,
			title = ui.t("files.broken.title") :: any,
			body = ui.t("files.broken.body") :: any,
		}
	end, fm.swap { w_full = true, grow = 1, min_h = 0 })
	return ui.column(box)
end)

M.Pane = Folder

M.Tab = Folder

-- (The panel's tab with no path is the tree's: a file saved with it isn't its.)
M.tree_tabs = true
M.tab_file = Workspace.view_file
M.show_in_tab = Workspace.show_in_view
M.show_line = Workspace.show_line

function M.close_tab(id: string)
	Workspace.close(id)
end

return M
