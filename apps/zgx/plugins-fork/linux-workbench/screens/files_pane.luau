-- A project's files and the one they show, as one pane: Zeron's files
-- panel beside its editor (crates/ui/src/shell/files_panel.rs), here one
-- surface. The tree at the left, the file beside it, and one band across
-- the top of both: the tree's filter and tools in its first part, the
-- file's name and actions in the rest, one hairline under the whole of it,
-- the tree's divider starting under that; so the pane reads as one thing,
-- not two glued together.
--
-- The tree hides and shows: a toggle at the band's start (the sidebar's
-- glyph, its panel narrowing as the tree goes), ⇧⌘E while the pane has
-- focus (an app binds it everywhere with `ui.command` and `commands.toggle`),
-- or `shown` set from outside. The toggle never moves: it stands at the
-- pane's edge, over the tree's head while the tree shows and over the
-- file's while it doesn't, and the file's name slides to meet it. Hiding
-- slides the tree away whole under the pane's edge, its ink going first,
-- the file taking the room as it goes (the sidebar's motion); showing is
-- the same back. `shown` is the caller's, so it can be remembered.
--
-- Narrow (too little room for a file beside the tree: under the tree's
-- width and a file's least, 288 + 240), the two never share the row. With
-- no file open the tree takes the whole pane, until a file is chosen. With
-- one open the file has the whole pane: opening a file closes the tree, the
-- toggle brings the tree over the whole pane, and a file chosen there goes
-- back to the file. Whether the tree stands beside the file (`shown`) is
-- left as it was, so widening brings it back if it was out. With no file
-- at all, the tree shows whatever `shown` says: never an empty file.
-- (The Linux fork's copy of ds/files_pane: its own file viewer, which
-- adds workspace search, ../ui/file_viewer.)
--
-- `FilesPane { shown = state, tree = { FileTree's props }, viewer = { FileViewer's props }, head = "line" }`.

local FileTree = require("@ds/file_tree")
local FileViewer = require("../ui/file_viewer")
local SidebarIcon = require("@ds/sidebar_icon")
local IconButton = require("@ds/icon_button").IconButton
local motion = require("@ds/motion")
local locale = require("@ds/locale")
local Search = require("./files_search")

export type Props = {
	shown: State<boolean>,
	tree: FileTree.Props,
	viewer: FileViewer.Props,
	head: FileViewer.Head?,
	width: number?,
	room: State<number>?,
	commands: { [string]: () -> () }?,
	over: State<boolean>?,
	-- Told whether the tree shows.
	out: State<boolean>?,
	-- (Whether the tree has the pane to itself: no file's side, no toggle.)
	alone: (() -> boolean)?,
	-- Opens a search's match beside it.
	open_at: ((path: string, at: any) -> ())?,
	[any]: any,
}

local OWN = { shown = true, tree = true, viewer = true, head = true, width = true, commands = true, room = true, over = true, out = true, alone = true, open_at = true, children = true }

local SLIDE = { duration = 260, ease = "out(3)" }
local INK = { duration = 160 }
local KEYS = "cmd+shift+e"
local FILE_LEAST = 240

local function num(token: string, fallback: number): number
	return (ui.theme.get(token) :: number?) or fallback
end

local M = {}
M.keys = KEYS

local made = ui.component(function(props: Props): Node
	local shown = props.shown
	-- Its files, or its search in their place (./files_search), each at the
	-- width it was dragged to.
	local function tree_w(): number
		local search = Search.mode:get() == "code"
		local kept = (if search then Search.search_w else Search.tree_w):get()
		return if kept > 0 then kept else (props.width or num(if search then "zeron.files.search" else "zeron.files.tree", 248))
	end
	-- (The Linux fork's: no band at all (`head = "none"`), its toggle the
	-- caller's to place, by `commands.toggle`.)
	local bare = props.head == "none"
	local head_h = if bare then 0 else num(if props.head == "stack" then "zeron.files.stack" else "zeron.files.head", 36)
	local square = num("zeron.icon_button.md", 24)
	local pad = num("space.2", 8)
	local lead_w = pad + square

	local room = props.room or ui.use_state(0)
	local settled = false
	local drag: { x: number, w: number }? = nil
	local doc = props.viewer.doc :: any
	local function open_doc(): any
		return if type(doc) == "function" then doc() else doc:get()
	end
	local function alone(): boolean
		return props.alone ~= nil and props.alone()
	end
	local function narrow(): boolean
		if alone() then
			return true
		end
		local w = room:get()
		return w > 0 and w < tree_w() + FILE_LEAST
	end
	local over = props.over or ui.use_state(false)
	local function overlaying(): boolean
		return narrow() and open_doc() ~= nil
	end
	local function out(): boolean
		if open_doc() == nil then
			return true
		end
		return if overlaying() then over:get() else shown:get()
	end
	local function whole(): boolean
		return out() and narrow()
	end
	local was_open: string? = nil
	do
		local d = open_doc()
		was_open = if type(d) == "table" then d.path else nil
	end
	ui.effect(function()
		local d = open_doc()
		local path = if type(d) == "table" then d.path else nil
		if path ~= was_open then
			was_open = path
			if over:peek() then
				over:set(false)
			end
		end
	end)
	ui.effect(function()
		if not narrow() and over:peek() then
			over:set(false)
		end
	end)
	local function dock_target(): number
		return if whole() then room:get() elseif out() then tree_w() else 0
	end
	local dock_w = ui.use_state(dock_target())
	local dock_easing: any = nil
	local was_whole = whole()
	local was_narrow = narrow()
	ui.effect(function()
		local to = dock_target()
		local now_whole = whole()
		local follows = now_whole and was_whole
		was_whole = now_whole
		local now_narrow = narrow()
		if now_narrow ~= was_narrow then
			follows = true
		end
		was_narrow = now_narrow
		if dock_easing then
			dock_easing:cancel()
			dock_easing = nil
		end
		if not settled or follows or drag then
			dock_w:set(to)
		else
			dock_easing = anime.animate(dock_w, motion.params({ value = to, duration = SLIDE.duration, ease = SLIDE.ease }))
		end
	end)
	local lit = props.out or ui.use_state(out())
	local ink = ui.use_state(if out() then 1 else 0)
	local fading: any = nil
	ui.effect(function()
		local on = out()
		lit:set(on)
		if fading then
			fading:cancel()
			fading = nil
		end
		local to = if on then 1 else 0
		if settled then
			fading = anime.animate(ink, motion.params({ value = to, duration = INK.duration }))
		else
			ink:set(to)
		end
	end)
	local function toggle()
		if alone() then
			return
		elseif overlaying() then
			over:set(not over:peek())
		else
			shown:set(not shown:peek())
		end
	end
	if props.commands then
		props.commands.toggle = toggle
	end

	local function tree_now(): number
		return math.max(tree_w(), dock_w:get())
	end
	-- The toggle's room, at the band's start.
	local function toggle_w(): number
		return if alone() then 0 else lead_w
	end
	local function tree_props(): FileTree.Props
		local tp: FileTree.Props = table.clone(props.tree)
		local opened = props.tree.on_open
		tp.on_open = function(path: string): any
			if over:peek() then
				over:set(false)
			end
			return opened and opened(path)
		end
		tp.head = if bare then nil else head_h
		if bare then
			tp.search = false
		end
		tp.lead = toggle_w
		tp.head_cut = function(): number
			return toggle_w() - (dock_w:get() - tree_now())
		end
		tp.w = tree_now :: any
		tp.h_full = true
		return tp
	end
	local function beside(): Node
		return ui.column {
			id = "files-tree-beside",
			absolute = true,
			left = 0,
			top = 0,
			bottom = 0,
			w = tree_now,
			x = function(): number
				return dock_w:get() - tree_now()
			end,
			opacity = function(): number
				return ink:get()
			end,
			pointer_events = function(): PointerEvents
				return if dock_w:get() > 0.5 then "auto" else "none"
			end,
			-- (The Linux fork's Explorer: its files, or its Code search in
			-- their place, as the desktop app's (./files_search).)
			ui.presence(function(): string
				return Search.mode:get()
			end, function(mode: string): Node
				-- (Files and Code take each other's place with a fade.)
				return if mode == "code" then require("./code_search")({ head = if bare then nil else head_h, lead = if bare then nil else toggle_w, open = props.open_at }) else FileTree(tree_props())
			end, require("../ui/fork_motion").swap { w_full = true, h_full = true }),
			-- Its edge, from under the band (the band's hairline runs across
			-- both heads).
			-- (None with no file's side to part it from.)
			ui.div {
				absolute = true,
				right = 0,
				top = head_h,
				bottom = 0,
				w = 1,
				bg = "$border",
				opacity = function(): number
					return if dock_w:get() >= room:get() - 0.5 then 0 else 1
				end,
			},
			-- Dragged, it is that wide from then on; a double click puts it back.
			ui.show(function(): boolean
				return dock_w:get() < room:get() - 0.5
			end, ui.div {
				absolute = true,
				right = 0,
				top = head_h,
				bottom = 0,
				w = 6,
				cursor = "col_resize",
				label = "Resize the file list",
				on_press = function(e: any)
					local kept = if Search.mode:peek() == "code" then Search.search_w else Search.tree_w
					if e.clicks == 2 then
						kept:set(0)
						return
					end
					drag = { x = e.x, w = tree_w() }
				end,
				on_pointer_move = function(e: any)
					if drag then
						local kept = if Search.mode:peek() == "code" then Search.search_w else Search.tree_w
						kept:set(math.clamp(drag.w + e.x - drag.x, 200, math.max(200, math.min(560, room:peek() - FILE_LEAST))))
					end
				end,
				on_release = function()
					drag = nil
				end,
			}),
		}
	end
	local tree = ui.div { absolute = true, left = 0, top = 0, right = 0, bottom = 0, pointer_events = "none", beside() }

	local viewer_props: FileViewer.Props = table.clone(props.viewer)
	viewer_props.head = props.head
	-- (A crumb's folder is shown in the tree: brought out for it.)
	viewer_props.on_crumb = function(folder: string)
		if props.viewer.on_crumb then
			props.viewer.on_crumb(folder)
		end
		local state = if overlaying() then over else shown
		state:set(true)
	end
	viewer_props.lead = function(): number
		return math.max(0, lead_w - dock_w:get())
	end
	viewer_props.grow = 1
	viewer_props.min_w = 0
	viewer_props.h_full = true
	viewer_props.opacity = function(): number
		local open = if type(doc) == "function" then doc() else doc:get()
		return if open then 1 else math.clamp((room:get() - dock_w:get() - 100) / 100, 0, 1)
	end

	local toggle_button = ui.div {
		absolute = true,
		z = 3,
		left = pad,
		top = (head_h - square) / 2,
		IconButton {
			label = locale.t("ds.files_pane.toggle_tree"),
			tooltip = locale.s("ds.files_pane.toggle_tree_tip", { keys = ui.shortcut_text(KEYS) }),
			tooltip_side = "bottom",
			size = "md",
			tone = "quiet",
			on_click = toggle,
			SidebarIcon { open = lit, size = 16 },
		},
	}

	local box: { [any]: any } = {}
	for k, v in props :: any do
		if not OWN[k] then
			box[k] = v
		end
	end
	box.relative = true
	box.overflow = "hidden"
	box.on_resize = function(size: { w: number, h: number })
		if math.abs(room:peek() - size.w) >= 0.5 then
			room:set(size.w)
		end
		if not settled then
			ui.after(0, function()
				settled = true
			end)
		end
	end
	box.on_key = function(e): boolean?
		if e.cmd and e.shift and not e.alt and not e.ctrl and string.lower(e.key) == "e" then
			toggle()
			return true
		end
		return nil
	end
	box[#box + 1] = ui.div {
		shrink = 0,
		h_full = true,
		w = dock_w,
	}
	-- (The tree first, as it stands left of the file: Tab reaches it before.)
	box[#box + 1] = tree
	box[#box + 1] = FileViewer(viewer_props)
	-- (Last: before the file, its `z` drew it over the file's head, but the
	-- head took its clicks, and the tree couldn't be brought back.)
	if not bare then
		box[#box + 1] = ui.show(function(): boolean
			return not alone()
		end, toggle_button)
	end
	return ui.row(box)
end)

type FilesPane = typeof(M) & ((props: Props) -> Node)
local FilesPane: FilesPane = setmetatable(M, {
	__call = function(_, props: Props): Node
		return made(props)
	end,
}) :: any
return FilesPane
