-- The one pane chrome: every tool in the panel and the dock, the app's and a
-- plugin's (`require("@ds/pane")`). Header 36 (tabs), toolbar 36, a strip for
-- what needs saying, then a body of 28 rows, or one state in its place:
-- empty, loading, failed, waiting for you.
--
--   zeron.tab("services", Pane.tab {
--       toolbar = function(tab) return { Pane.Meta { "3 services" }, Pane.Space(), Button { "Start all", size = "sm" } } end,
--       state = function(tab) return if none() then { title = "Run your project here", icon = "widget", actions = { … } } else nil end,
--       body = function(tab) return Pane.List { … } end,
--   })
--
-- A plugin's own function still works as it did: it draws the whole tab. In
-- it, or in a screen, `Pane { toolbar = …, state = …, body = … }` is the same
-- frame. `state` may be a function: it is asked again as what it reads
-- changes, and the body is built only while there is no state.
local EmptyState = require("@self/empty_state")
local Skeleton = require("@self/skeleton")
local StatusGlyph = require("@self/status_glyph")
local control = require("@self/control")

export type StateKind = "empty" | "loading" | "error" | "waiting"
export type State = {
	kind: StateKind?,
	title: (string | Message)?,
	text: (string | Message)?,
	detail: string?,
	icon: string?,
	actions: { EmptyState.Action }?,
	rows: number?,
}
type Content = Node | { Child }
export type Props = {
	toolbar: (Content | () -> Content?)?,
	notice: Node?,
	state: (State | () -> State?)?,
	body: (Node | () -> Node)?,
	label: Label?,
	id: string?,
	[number]: Child,
}
export type Slots = {
	toolbar: ((tab: any) -> Content?)?,
	notice: ((tab: any) -> Node?)?,
	state: ((tab: any) -> State?)?,
	body: (tab: any) -> Node,
}

local M = {}

local function bar(content: Content, props: { [string]: any }): Node
	local row: { [any]: any } = {
		w_full = true,
		h = "$zeron.size.bar",
		shrink = 0,
		items = "center",
		gap = "$space.2",
		border_sides = { 0, 0, 1, 0 },
		border_color = "$border",
	}
	for k, v in props do
		row[k] = v
	end
	if type(content) == "table" then
		for _, child in ipairs(content :: any) do
			table.insert(row, child)
		end
	else
		row[1] = content
	end
	return ui.row(row)
end

-- The top band: the pane's tabs and what acts on the pane.
function M.Header(content: Content): Node
	return bar(content, { px = "$space.1", gap = "$zeron.space.hair" })
end

-- The band under it: a status, a line of meta, buttons at 24.
function M.Toolbar(content: Content): Node
	return bar(content, { role = "toolbar", pl = "$space.4", pr = "$space.2" })
end

function M.Space(): Node
	return ui.div { grow = 1 }
end

function M.Meta(props: { [any]: any }): Node
	local p = table.clone(props)
	p.literal = true
	p.tabular = true
	p.truncate = true
	p.min_w = 0
	p.text_size = "$font.size.sm"
	p.line_height = "$font.line.sm"
	p.color = p.color or "$text.tertiary"
	return ui.text(p :: any)
end

-- A scrolled list of rows, 4 in from the pane's edges.
function M.List(props: { [any]: any }): Node
	local list: { [any]: any } = { w_full = true, p = "$space.1", gap = 0 }
	local scroll: { [any]: any } = { w_full = true, grow = 1, min_h = 0 }
	for k, v in props do
		if type(k) == "number" then
			list[k] = v
		else
			scroll[k] = v
		end
	end
	scroll[1] = ui.column(list)
	return ui.scroll(scroll :: any)
end

local BARS = { 200, 160, 230, 180, 120, 210, 150, 190 }

function M.State(state: State): Node
	local kind = state.kind or "empty"
	if kind == "loading" then
		local rows: { [any]: any } = { w_full = true, p = "$space.1", label = state.title or state.text, role = "status" }
		if state.title then
			table.insert(rows, ui.row {
				h = "$zeron.size.row",
				px = "$space.2",
				gap = "$space.2",
				items = "center",
				StatusGlyph { kind = "working" },
				M.Meta { state.title },
			})
		end
		for i = 1, state.rows or 6 do
			table.insert(rows, Skeleton.Row { title = BARS[(i - 1) % #BARS + 1] })
		end
		return ui.column(rows)
	end
	local actions = state.actions or {}
	return ui.scroll {
		w_full = true,
		grow = 1,
		min_h = 0,
		EmptyState {
			icon = (state.icon or (if kind == "error" then "danger-triangle" else "info-circle")) :: any,
			tone = if kind == "error" then "danger" elseif kind == "waiting" then "warning" else "neutral",
			title = state.title or "",
			body = state.text,
			detail = state.detail,
			action = actions[1],
			secondary = actions[2],
		},
	}
end

local function draw(props: Props): Node
	local frame: { [any]: any } = {
		id = props.id,
		role = if props.label then "region" else nil,
		label = props.label,
		w_full = true,
		h_full = true,
		min_h = 0,
	}
	local toolbar = props.toolbar
	if type(toolbar) == "function" then
		local made = toolbar()
		if made then
			table.insert(frame, M.Toolbar(made))
		end
	elseif toolbar then
		table.insert(frame, M.Toolbar(toolbar :: Content))
	end
	if props.notice then
		table.insert(frame, props.notice)
	end
	local function body(): Node
		local made: any = props.body
		if type(made) == "function" then
			made = made()
		end
		local room: { [any]: any } = { w_full = true, grow = 1, min_h = 0, made }
		for _, child in ipairs(props :: any) do
			table.insert(room, child)
		end
		return ui.column(room)
	end
	local state: any = props.state
	if state == nil then
		table.insert(frame, body())
	elseif type(state) == "function" or control.is_readable(state) then
		-- Keyed by its words, so what it is about can change without a rebuild;
		-- a press asks for the action as it is then.
		local now: State? = nil
		table.insert(frame, ui.presence(function(): string
			now = control.value(state) :: State?
			local s = now
			if not s then
				return ""
			end
			local key = { s.kind or "empty", control.text(s.title) or "", control.text(s.text) or "", s.detail or "", s.icon or "" }
			for _, a in s.actions or {} do
				table.insert(key, control.text(a.label) or "")
			end
			return table.concat(key, "\n")
		end, function(key: string): Node
			local s = now
			if key == "" or not s then
				return body()
			end
			local shown = table.clone(s)
			shown.actions = {}
			for i, a in s.actions or {} do
				local own = table.clone(a)
				own.on_click = function()
					local live = now and now.actions and now.actions[i]
					if live and live.on_click then
						live.on_click()
					end
				end
				shown.actions[i] = own
			end
			return M.State(shown)
		end))
	else
		table.insert(frame, M.State(state))
	end
	return ui.column(frame)
end

-- What `zeron.tab(kind, …)` takes, from slots.
function M.tab(slots: Slots): (tab: any) -> Node
	return function(tab: any): Node
		return draw {
			toolbar = if slots.toolbar then slots.toolbar(tab) else nil,
			notice = if slots.notice then slots.notice(tab) else nil,
			state = if slots.state
				then function(): State?
					return (slots.state :: (any) -> State?)(tab)
				end
				else nil,
			body = function(): Node
				return slots.body(tab)
			end,
		}
	end
end

type Pane = typeof(M) & ((props: Props) -> Node)
local Pane: Pane = setmetatable(M, {
	__call = function(_, props: Props): Node
		return draw(props)
	end,
}) :: any

return Pane
