local tree_line = require("@self/tree_line")
local control = require("@self/control")
local Icon = require("@self/icon")
local FadeText = require("@self/fade_text")
local status = require("@self/status")
local ToolDetail = require("@self/tool_detail")
local Markdown = require("@self/markdown")
local locale = require("@self/locale")
local ReplyPicture = require("@self/reply_picture")
local FoldButton = require("@self/fold_button")
local Tooltip = require("@self/tooltip")
local motion = require("@self/motion")
local WorkflowRun = require("@self/workflow_run")
local StatusGlyph = require("@self/status_glyph")
local Ask = require("@self/composer_ask")

export type Kind = "exec" | "read" | "edit" | "write" | "search" | "glob" | "web" | "todo" | "agent" | "workflow" | "thought" | "cloud" | "git"
export type Tool = {
	id: string,
	kind: Kind,
	verb: string,
	subagent: { ref: string, title: string?, status: string? }?,
	workflow: WorkflowRun.Run?,
	target: string?,
	call: string?,
	call_raw: string?,
	copy_command: string?,
	prose: boolean?,
	live: boolean?,
	added: number?,
	removed: number?,
	failed: boolean?,
	review: { status: string, risk: string?, reason: string? }?,
	output: string?,
	exit_code: number?,
	output_ref: string?,
	output_bytes: number?,
	diff_ref: string?,
	stats: { ToolDetail.Stat }?,
	diff: ToolDetail.Diff?,
	pictures: { { path: string, name: string? } }?,
	-- How an ask about it was answered, and the words of the answer.
	-- Still under way; nil from a host that doesn't say.
	open: boolean?,
	asked: ("allowed" | "denied" | "approved" | "answered" | "skipped")?,
	said: string?,
	-- Reads in a row, shown as one.
	merged: { Tool }?,
}

export type Writing = { words: (id: string) -> string?, seeded: () -> boolean }

export type Props = {
	tools: () -> { Tool },
	live: (() -> boolean)?,
	worked: (() -> number?)?,
	summary: (() -> string?)?,
	key: string?,
	body: (() -> Node)?,
	open_subagent: ((sub: any) -> ())?,
	pictures: ReplyPicture.Pictures?,
	-- The turn still goes: a step that says it is `open` is one of those under way.
	going: (() -> boolean)?,
	thought: Writing?,
	window: Window?,
	-- What the agent asks, if one of these steps is what it asks about.
	ask: Ask.View?,
}

export type Window = { key: string, view: Ref, offset: State<number>, at_end: State<boolean>?, row: Ref? }

local GLYPH: { [Kind]: Icon.Name } = {
	exec = "terminal",
	read = "document",
	edit = "pen",
	write = "document-add",
	search = "search",
	glob = "folder-with-files",
	web = "global",
	todo = "checklist",
	agent = "side-chat",
	workflow = "users-group-rounded",
	thought = "chat-round-line",
	cloud = "cloud",
	git = "git-branch",
}

local TREE = tree_line.TREE
local LOADER = TREE.loader
local TIP = TREE.tip
local GLYPH_SIZE = TREE.glyph
local GUTTER = TREE.gutter
local ROW, HEADER = TREE.row, TREE.header
local FOLD = 200
local ENTER: any = { opacity = { 0, 1 }, y = { -6, 0 }, duration = 360, ease = "outExpo" }

local KEPT_MOST = 8192
local MEASURED: { [string]: number } = {}
local kept_count: { [any]: number } = {}
local function kept_set(t: { [string]: any }, k: string, value: any)
	if t[k] == nil then
		local n = (kept_count[t] or 0) + 1
		if n > KEPT_MOST then
			table.clear(t)
			n = 1
		end
		kept_count[t] = n
	end
	t[k] = value
end

local PHRASES: { { kind: string, key: string } } = {
	{ kind = "read", key = "ds.activity.phrase.read" },
	{ kind = "search", key = "ds.activity.phrase.search" },
	{ kind = "glob", key = "ds.activity.phrase.glob" },
	{ kind = "web", key = "ds.activity.phrase.web" },
	{ kind = "exec", key = "ds.activity.phrase.exec" },
	{ kind = "edit", key = "ds.activity.phrase.edit" },
	{ kind = "write", key = "ds.activity.phrase.write" },
	{ kind = "used", key = "ds.activity.phrase.used" },
	{ kind = "todo", key = "ds.activity.phrase.todo" },
	{ kind = "agent", key = "ds.activity.phrase.agent" },
	{ kind = "workflow", key = "ds.activity.phrase.workflow" },
}
-- Counted by the file, not the call.
local BY_FILE: { [string]: boolean } = { read = true, edit = true, write = true }

type Phrase = { kind: string, text: string }

local function phrase_kind(t: Tool): string
	return if t.kind == "exec" and t.verb == "Used" then "used" else t.kind
end

-- (`pending`: whether a step still runs or waits for an answer: it's no work done yet.)
local function summary(tools: { Tool }, pending: (Tool) -> boolean): ({ Phrase }, number)
	local counts: { [string]: number } = {}
	local seen: { [string]: boolean } = {}
	local failed = 0
	for _, t in tools do
		-- (Turned down, it did nothing: neither work done nor work that failed.)
		if t.asked == "denied" or pending(t) then
			continue
		end
		local kind = phrase_kind(t)
		local file = if BY_FILE[kind] and t.target then `{kind}\0{t.call or (t.stats and t.stats[1] and t.stats[1].path) or t.target}` else nil
		if not file or not seen[file] then
			counts[kind] = (counts[kind] or 0) + 1
			if file then
				seen[file] = true
			end
		end
		if t.failed then
			failed += 1
		end
	end
	local parts: { Phrase } = {}
	for _, p in PHRASES do
		local n = counts[p.kind]
		if n then
			table.insert(parts, { kind = p.kind, text = locale.s(p.key, { n = n }) })
		end
	end
	return parts, failed
end

local function line_of(t: Tool): string
	return (string.gsub(t.target or "", "%s+", " "))
end

-- The folder a file is in, its last two steps: enough to tell two apart.
local function folder_of(path: string?): string?
	if type(path) ~= "string" then
		return nil
	end
	local dir = string.match(path, "^(.*)[/\\][^/\\]+$")
	if not dir or dir == "" then
		return nil
	end
	return string.match(dir, "([^/\\]+[/\\][^/\\]+)$") or string.match(dir, "([^/\\]+)$")
end

-- The last thing a command said, from the end of its output only.
local TAIL_BYTES = 400
local function last_line(output: string?): string?
	if type(output) ~= "string" or output == "" then
		return nil
	end
	local lines = ToolDetail.clean(string.sub(output, -TAIL_BYTES)).lines
	local line = lines[#lines]
	return if line and line ~= "" then (string.gsub(line, "^%s+", "")) else nil
end

-- What stands after a step's target, quiet.
local function detail_of(t: Tool): string
	if t.merged then
		local names: { string } = {}
		for i, m in t.merged do
			if i > 6 then
				table.insert(names, "…")
				break
			end
			table.insert(names, m.target or "")
		end
		return table.concat(names, " · ")
	elseif t.asked == "denied" or (t.review and t.review.status == "denied") then
		return if t.review and t.review.reason then t.review.reason else locale.s("ds.activity.not_run")
	elseif t.said and t.said ~= "" then
		return t.said
	elseif t.kind == "read" then
		return folder_of(t.call) or ""
	elseif t.kind == "edit" or t.kind == "write" then
		local at = if t.stats and t.stats[1] then t.stats[1].path else (if t.diff then (t.diff :: any).path else nil)
		return folder_of(at) or ""
	elseif t.kind == "search" and t.call and t.target then
		local place = string.match(t.call, " in ([^\n]+)$")
		return if place then locale.s("ds.activity.in_place", { place = folder_of(place .. "/x") or place }) else ""
	elseif t.kind == "exec" then
		return last_line(t.output) or ""
	end
	return ""
end

-- A step still going, in the present.
local GOING: { [string]: string } = {
	Ran = "ds.activity.going.exec",
	Used = "ds.activity.going.used",
	Read = "ds.activity.going.read",
	Edited = "ds.activity.going.edit",
	Wrote = "ds.activity.going.write",
	Searched = "ds.activity.going.search",
	Listed = "ds.activity.going.glob",
	Fetched = "ds.activity.going.web",
	["Searched the web"] = "ds.activity.going.web_search",
	["Updated the plan"] = "ds.activity.going.todo",
	["Ran a subagent"] = "ds.activity.going.agent",
}

local TAGS: { [string]: { key: string, tone: string } } = {
	allowed = { key = "ds.activity.asked.allowed", tone = "neutral" },
	approved = { key = "ds.activity.asked.approved", tone = "success" },
	denied = { key = "ds.activity.asked.denied", tone = "danger" },
	answered = { key = "ds.activity.asked.answered", tone = "neutral" },
	skipped = { key = "ds.activity.asked.skipped", tone = "neutral" },
}
local REVIEW_TAGS: { [string]: string } = { approved = "success", denied = "danger", ["timed-out"] = "warning", reviewing = "neutral" }
local function tag_of(t: Tool): (string?, string?)
	if t.review and REVIEW_TAGS[t.review.status] then
		return locale.s(`ds.activity.review.{t.review.status}`), REVIEW_TAGS[t.review.status]
	end
	local tag = if t.asked then TAGS[t.asked] else nil
	if tag then
		return locale.s(tag.key), tag.tone
	end
	if t.kind == "exec" and t.verb == "Used" and t.target then
		local server = string.match(t.target, "^([^%.]+)%.")
		if server then
			return `MCP · {server}`, "neutral"
		end
	end
	return nil, nil
end

local function tag(now: () -> Tool): Node
	return ui.presence(function(): string?
		local words, tone = tag_of(now())
		return if words then `{tone}\0{words}` else nil
	end, function(key: string): Node
		local tone, words = string.match(key, "^(%w+)%z(.*)$")
		return ui.row {
			h = 18,
			px = "$zeron.space.tight",
			shrink = 0,
			items = "center",
			rounded = "$radius.sm",
			border = 1,
			border_color = `$zeron.tone.{tone}.edge`,
			ui.text {
				words or "",
				literal = true,
				text_size = "$font.size.sm",
				color = if tone == "neutral" then "$text.tertiary" else `$zeron.tone.{tone}.ink`,
			},
		}
	end)
end

local function tool_pictures(now: () -> Tool, shown: ReplyPicture.Pictures): Node
	local function entries(): { ReplyPicture.Entry }
		local out = {}
		for _, it in now().pictures or {} do
			table.insert(out, { src = it.path, alt = it.name or "" })
		end
		return out
	end
	local t = now()
	local group_id = (t :: any)._list_key or t.id or ""
	return ReplyPicture.Thumbs { pictures = shown, items = entries, group = `tool:{group_id}`, set = entries }
end

local Opened = ui.component(function(props: { now: () -> Tool, pictures: ReplyPicture.Pictures?, open_subagent: ((sub: any) -> ())? }): Node
	local now = props.now
	if now().workflow then
		local last: WorkflowRun.Run = now().workflow :: any
		return WorkflowRun.View {
			run = function(): WorkflowRun.Run
				last = now().workflow or last
				return last
			end,
			open_subagent = props.open_subagent,
		}
	end
	local pictures = props.pictures
	return ui.column {
		w_full = true,
		min_w = 0,
		if pictures
			then ui.show(
				function(): boolean
					local list = now().pictures
					return list ~= nil and #list > 0
				end,
				function(): Node
					return ui.div {
						px = "$space.3",
						py = "$space.2",
						tool_pictures(now, pictures),
					}
				end
			)
			else nil,
		ui.show(
			function(): boolean
				return ToolDetail.has(now() :: any)
			end,
			function(): Node
				return ToolDetail.ToolDetail { tool = now :: any, embedded = true }
			end
		),
	}
end)

local function single_line_command(t: Tool): string
	local raw = if type(t.call_raw) == "string" and t.call_raw ~= ""
		then t.call_raw
		elseif type(t.call) == "string" and t.call ~= "" then t.call
		else (t.target or "")
	local nl = string.find(raw, "\n", 1, true)
	local first = if nl then string.sub(raw, 1, nl - 1) else raw
	return (string.gsub(first, "%s+$", ""))
end

local function copy_command_text(t: Tool): string
	if type(t.copy_command) == "string" and t.copy_command ~= "" then
		return t.copy_command
	end
	return ""
end

local function target_line(now: () -> Tool): Node
	return ui.row {
		shrink = 1,
		min_w = 0,
		overflow = "hidden",
		items = "center",
		fade_x = { 0, 24 },
		fade_overflow = true,
		ui.text {
			function(): string
				return line_of(now())
			end,
			shrink = 0,
			literal = true,
			font = "$font.mono",
			text_size = "$font.size.sm",
			color = "$text.primary",
		},
	}
end

local CALLS_OPEN = ui.state("activity_calls_open", {} :: { [string]: boolean })
-- A thought's words, shown or not; without a choice, while it is written.
local THOUGHTS_SHOWN = ui.state("activity_thoughts_shown", {} :: { [string]: boolean })
-- How long one took, known only for those seen from their start.
local THOUGHT_SECS = ui.state("activity_thought_secs", {} :: { [string]: number })
local JUST_BEGUN = 160
local GROUPS_CHOSEN = ui.state("activity_groups_chosen", {} :: { [string]: boolean })
local anon_gen = 0

-- A workflow is open until it is closed: its agents are what there is to see.
local function call_open(open: { [string]: boolean }, id: string, t: Tool): boolean
	local chosen = open[id]
	return if chosen == nil then t.workflow ~= nil else chosen
end

local THOUGHT_LINES = 4
local THOUGHT_FADE = 1.5
local THOUGHT_BUTTON = FoldButton.HEIGHT
local THOUGHT_ROOM = THOUGHT_BUTTON + 6
local THOUGHT_GAP = 12

local GAP = "\n%s*\n"
local EDGE = 64
local function chevron(open: () -> boolean): Node
	return ui.div {
		w = GLYPH_SIZE,
		h = GLYPH_SIZE,
		shrink = 0,
		items = "center",
		justify = "center",
		color = "$text.tertiary",
		Icon {
			name = function(): Icon.Name
				return if open() then "alt-arrow-down" else "alt-arrow-right"
			end,
			size = 14,
		},
	}
end

local function gap_counter(): (text: string) -> number
	local seen, seen_len = "", 0
	local settled, from = 0, 1
	local head, tail = "", ""
	local counted = 0
	return function(text: string): number
		if text == seen then
			return counted
		end
		if not (seen_len > 0
			and #text > seen_len
			and string.sub(text, 1, #head) == head
			and string.sub(text, seen_len - #tail + 1, seen_len) == tail)
		then
			settled, from = 0, 1
		end
		local n = settled
		local at = from
		while true do
			local s, e = string.find(text, GAP, at)
			if not s or not e then
				break
			end
			n += 1
			if e < #text then
				settled, from = n, e + 1
			end
			at = e + 1
		end
		local q = #text
		while q >= from do
			local b = string.byte(text, q)
			if b ~= 32 and b ~= 9 and b ~= 10 and b ~= 13 and b ~= 11 and b ~= 12 then
				break
			end
			q -= 1
		end
		from = math.max(from, q + 1)
		seen, seen_len, counted = text, #text, n
		head = string.sub(text, 1, EDGE)
		tail = string.sub(text, math.max(1, #text - EDGE + 1))
		return n
	end
end

local function fallback_identity(t: any): string?
	if type(t.execution_key) == "string" and t.execution_key ~= "" then
		return `exec:{#t.execution_key}:{t.execution_key}`
	end
	if type(t.output_ref) == "string" and t.output_ref ~= "" then
		return `out:{#t.output_ref}:{t.output_ref}`
	end
	if type(t.diff_ref) == "string" and t.diff_ref ~= "" then
		return `diff:{#t.diff_ref}:{t.diff_ref}`
	end
	if type(t.subagent) == "table" and type(t.subagent.ref) == "string" and t.subagent.ref ~= "" then
		return `sub:{#t.subagent.ref}:{t.subagent.ref}`
	end
	return nil
end

type DirtyEntry = {
	ref: any,
	id: any,
	kind: any,
	verb: any,
	target: any,
	call: any,
	out: any,
	diff: any,
	stats: any,
	pictures: any,
	key: string,
}

local function same_row_snapshot(e: DirtyEntry, t: any): boolean
	return e.id == t.id
		and e.kind == t.kind
		and e.verb == t.verb
		and e.target == t.target
		and e.call == t.call
		and e.out == t.output
		and e.diff == t.diff
		and e.stats == t.stats
		and e.pictures == t.pictures
end

local function key_of(t: any): string
	if type(t) ~= "table" then
		return ""
	end
	return (t._list_key or t.id or "") :: string
end

local function thought_row(
	now: () -> Tool,
	below: () -> boolean,
	writing: Writing?,
	group: string?,
	resized: ((size: { w: number, h: number }) -> ())?,
	alone: boolean?
): Node
	local id = key_of(now())
	local line = ui.theme.get("zeron.prose.small.line") :: number
	local folded_h = THOUGHT_LINES * line
	local body = ui.ref()
	local function is_open(): boolean
		return CALLS_OPEN:get()[id] == true
	end
	local function set_open(on: boolean)
		CALLS_OPEN:set_key(id, if on then true else nil)
	end
	local function live(): boolean
		return now().live == true
	end
	local function words(): string
		local arriving = if writing then writing.words(id) else nil
		return arriving or now().call or now().verb
	end
	if live() and THOUGHT_SECS:peek()[id] == nil and #words() < JUST_BEGUN then
		local began = ui.now()
		ui.effect(function()
			if not live() and THOUGHT_SECS:peek()[id] == nil then
				THOUGHT_SECS:set_key(id, math.max(1, math.floor((ui.now() - began) / 1000 + 0.5)))
			end
		end)
	end
	local function said(): string
		if live() then
			return locale.s("ds.activity.thinking")
		end
		local secs = THOUGHT_SECS:get()[id]
		return if secs then locale.s("ds.activity.thought_for", { time = status.elapsed(secs) }) else locale.s("ds.activity.thought")
	end
	local function shown(): boolean
		if alone then
			return true
		end
		local chosen = THOUGHTS_SHOWN:get()[id]
		return if chosen == nil then live() else chosen
	end
	local long = ui.computed(function(): boolean
		return (body.height or 0) > folded_h + 0.5
	end)
	local function folded(): boolean
		return long:get() and not is_open()
	end
	local gaps = gap_counter()
	local function lines(): number
		return math.max(1, math.floor(((body.height or 0) - gaps(words()) * THOUGHT_GAP) / line + 0.5))
	end
	local function window(): number
		if (body.height or 0) <= 0 and not is_open() then
			return folded_h
		end
		return if folded() then folded_h else 1e6
	end
	local function rise(): number
		return 0
	end
	local function fade(): { number }
		if not folded() then
			return { 0, 0 }
		end
		local px = line * THOUGHT_FADE
		return { 0, px }
	end
	local function label(): string
		return if is_open() then locale.s("ds.activity.show_fewer_lines") else locale.s("ds.activity.show_all_lines", { n = tostring(lines()) })
	end
	return ui.column {
		w_full = true,
		relative = true,
		class = "thought",
		on_resize = resized,
		tree_line.line(below),
		if alone
			then nil
			else ui.div {
				w_full = true,
				pl = ui.raw(TIP, "past the trunk"),
				ui.button {
					w_full = true,
					h = ROW,
					px = "$space.2",
					gap = "$space.2",
					items = "center",
					rounded = "$radius.md",
					bg = "#00000000",
					hover = { bg = "$hover" },
					active = { bg = "$pressed" },
					focus = control.ring,
					cursor = "pointer",
					selectable = false,
					label = said,
					expanded = shown,
					on_click = function()
						THOUGHTS_SHOWN:set_key(id, not shown())
					end,
					ui.show(live, function(): Node
						return status.StatusIcon { kind = "working", size = GLYPH_SIZE }
					end, function(): Node
						return ui.div { color = "$text.tertiary", Icon { name = GLYPH.thought, size = GLYPH_SIZE } }
					end),
					ui.text {
						said,
						grow = 1,
						text_size = "$font.size.md",
						color = function(): string
							return if live() then "$text.secondary" else "$text.primary"
						end,
					},
					chevron(shown),
				},
			},
		ui.show(shown, function(): Node
			return 		ui.div {
			w_full = true,
			min_w = 0,
			pl = ui.raw(GUTTER, "where a tool's words start, past the tree's gutter"),
			pb = ui.raw((ROW - line) / 2, "a row's own air under it"),
			pt = if alone then ui.raw((ROW - line) / 2, "a row's own air over it") else 0,
			ui.column {
				relative = true,
				w_full = true,
				min_w = 0,
				ui.column {
					class = "thought-words",
					w_full = true,
					min_w = 0,
					overflow = "hidden",
					max_h = window,
					layout = "height",
					layout_clip = true,
					layout_duration = 260,
					layout_ease = "outQuart",
					fade = fade,
					ui.column {
						ref = body,
						class = "thought-body",
						w_full = true,
						min_w = 0,
						shrink = 0,
						y = rise,
						Markdown {
							text = words,
							key = if now().live then `thought:{group or ""}:{id}` else nil,
							veil = now().live == true,
							veil_seed = if writing then writing.seeded() else nil,
							small = true,
							ink = "$text.secondary",
						},
					},
				},
				ui.div {
					w_full = true,
					shrink = 0,
					h = function(): number
						return if long:get() then THOUGHT_ROOM else 0
					end,
				},
				ui.show(
					long,
					FoldButton.FoldButton {
						label = label,
						open = is_open,
						on_click = function()
							set_open(not is_open())
						end,
						place = { absolute = true, left = 0, bottom = 0 },
					}
				),
			},
		}
		end),
	}
end

local OPENS: { [string]: boolean } = { exec = true, read = true, edit = true, write = true, search = true, glob = true, web = true }
local COUNTS: { [string]: boolean } = { edit = true, write = true }

local REVIEW_TONE: { [string]: string } = {
	reviewing = "$text.tertiary",
	approved = "$text.secondary",
	denied = "$danger",
	["timed-out"] = "$warning",
}
local function reviewed(now: () -> Tool): () -> boolean
	return function(): boolean
		return now().review ~= nil
	end
end
local function review_glyph(now: () -> Tool, size: number): Node
	local function review(): any
		return now().review
	end
	return ui.div {
		color = function(): string
			local r = review()
			return if r then REVIEW_TONE[r.status] or "$text.secondary" else "$text.secondary"
		end,
		tooltip = Tooltip {
			function(): string
				local r = review()
				if not r then
					return ""
				end
				local lines = { locale.s(`ds.activity.review.{r.status}`), locale.s(`ds.activity.review.{r.status}_hint`) }
				if r.risk then
					table.insert(lines, locale.s("ds.activity.review.risk", { risk = r.risk }))
				end
				if r.reason then
					table.insert(lines, r.reason)
				end
				return table.concat(lines, "\n")
			end,
		},
		Icon { name = "shield-check", size = size },
	}
end

-- An agent's own tools that are a word to the person, not work.
local NAMED: { [string]: string } = {
	ExitPlanMode = "ds.activity.proposed_plan",
	AskUserQuestion = "ds.activity.asked_you",
}

-- Whether a step, or one of the reads folded into it, is the one asked about. By its own id: the
-- host's lists name their rows otherwise.
local function asks_about(t: Tool, tool: string): boolean
	if t.id == tool then
		return true
	end
	for _, m in t.merged or {} do
		if m.id == tool then
			return true
		end
	end
	return false
end

local row: any
row = function(
	now: () -> Tool,
	below: () -> boolean,
	running: () -> boolean,
	open_subagent: ((sub: any) -> ())?,
	writing: Writing?,
	group: string?,
	resized: ((size: { w: number, h: number }) -> ())?,
	settled: boolean?,
	pictures: ReplyPicture.Pictures?,
	alone: boolean?,
	ask: Ask.View?,
	nested: boolean?
): Node
	local t = now()
	if t.kind == "thought" then
		return thought_row(now, below, writing, group, resized, alone)
	end
	local named = if t.verb == "Used" and t.target then NAMED[t.target] else nil
	if named then
		local given = now
		now = function(): Tool
			local n = table.clone(given())
			n.verb, n.target = locale.s(named), nil
			return n
		end
		t = now()
	end
	local function failed(): boolean
		return now().failed == true and now().asked ~= "denied"
	end
	local function tint(): string
		return if failed() then "$danger" else "$text.tertiary"
	end
	local id = key_of(t)
	local function has_call(): boolean
		return now().call ~= nil
	end
	local function has_detail(): boolean
		return ToolDetail.has(now() :: any)
	end
	local function has_pictures(): boolean
		local list = now().pictures
		return pictures ~= nil and list ~= nil and #list > 0
	end
	local function has_expandable(): boolean
		return now().workflow ~= nil or now().merged ~= nil or has_call() or has_detail() or has_pictures()
	end
	local function showing(): boolean
		if not has_expandable() then
			return false
		end
		return call_open(CALLS_OPEN:get(), id, now())
	end
	local function lane(): any
		return if open_subagent then (now() :: any).subagent else nil
	end
	local opens = t.kind == "workflow" or t.merged ~= nil or t.call ~= nil or lane() ~= nil or OPENS[t.kind] == true or has_pictures()
	local verb_text = t.verb or ""
	local label: string | () -> string = if t.target then `{verb_text} {line_of(t)}` else verb_text
	local verb: string | () -> string = verb_text
	if t.merged then
		verb = function(): string
			return locale.s("ds.activity.read_files", { n = #(now().merged or {}) })
		end
		label = verb
	end
	if t.kind == "cloud" or t.kind == "git" then
		verb = function(): string
			return now().verb or ""
		end
		label = verb
	end
	if t.kind == "workflow" then
		verb = function(): string
			return now().verb or ""
		end
		label = function(): string
			return `{now().verb or ""} {line_of(now())}`
		end
	end
	if open_subagent and t.kind == "agent" then
		label = function(): string
			local sub = lane()
			if sub then
				return locale.s("ds.activity.open_subagent", { title = sub.title or locale.s("ds.activity.subagent") })
			end
			local n = now()
			local v = n.verb or ""
			return if n.target then `{v} {line_of(n)}` else v
		end
	end
	local function toggle()
		local sub = lane()
		if sub and open_subagent then
			open_subagent(sub)
			return
		end
		if has_expandable() then
			CALLS_OPEN:set_key(id, not showing())
		end
	end
	local function working(): boolean
		local run = now().workflow
		if run then
			return run.state == "running"
		end
		return not settled and running()
	end
	local function said(): string
		local going = if working() then GOING[now().verb] else nil
		if going then
			return locale.s(going)
		end
		return if type(verb) == "function" then verb() else verb
	end
	local function glyph_node(): Node
		return ui.div {
			w = GLYPH_SIZE,
			h = GLYPH_SIZE,
			shrink = 0,
			items = "center",
			justify = "center",
			ui.show(
				reviewed(now),
				function(): Node
					return review_glyph(now, GLYPH_SIZE)
				end,
				function(): Node
					return ui.div {
						color = tint,
						if settled and t.kind ~= "workflow"
							then Icon { name = if failed() then "close" else GLYPH[t.kind], size = GLYPH_SIZE }
							else ui.show(
								working,
								function(): Node
									return status.StatusIcon { kind = "working", size = GLYPH_SIZE }
								end,
								function(): Node
									return Icon {
										name = function(): Icon.Name
											return if failed() then "close" else GLYPH[t.kind]
										end,
										size = GLYPH_SIZE,
									}
								end
							),
					}
				end
			),
		}
	end
	local function standard_header(): Node
		return ui.button {
			w_full = true,
			min_w = 0,
			h = ROW,
			px = "$space.2",
			gap = "$space.2",
			items = "center",
			overflow = "hidden",
			rounded = "$radius.md",
			bg = "#00000000",
			hover = if opens then { bg = "$hover" } else { bg = "#00000000" },
			active = if opens then { bg = "$pressed" } else { bg = "#00000000" },
			focusable = opens,
			focus = if opens then control.ring else { border = 0 },
			selectable = false,
			label = label,
			expanded = if opens then showing else nil,
			cursor = if opens then "pointer" else nil,
			on_click = toggle,
			glyph_node(),
			ui.row {
				grow = 1,
				min_w = 0,
				gap = "$space.2",
				items = "center",
				overflow = "hidden",
				fade_x = { 0, 24 },
				fade_overflow = true,
				ui.text {
					said,
					literal = true,
					shrink = 0,
					text_size = "$font.size.md",
					color = function(): string
						return if failed() then "$danger" elseif working() then "$text.secondary" else "$text.primary"
					end,
				},
				ui.show(
					function(): boolean
						return now().target ~= nil and now().merged == nil
					end,
					function(): Node
						return ui.text {
							function(): string
								return line_of(now())
							end,
							literal = true,
							shrink = 0,
							font = "$font.mono",
							text_size = "$font.size.sm",
							color = "$text.primary",
						}
					end
				),
				ui.show(function(): boolean
					local code = now().exit_code
					return failed() and code ~= nil and code ~= 0
				end, function(): Node
					return ui.text {
						function(): string
							return locale.s("ds.activity.exit", { code = now().exit_code or 0 })
						end,
						shrink = 0,
						font = "$font.mono",
						text_size = "$font.size.sm",
						color = "$danger",
					}
				end),
				ui.text {
					function(): string
						local t = now()
						return if showing() and (t.kind == "exec" or t.merged) then "" else detail_of(t)
					end,
					literal = true,
					shrink = 0,
					font = if t.said or t.review then nil else "$font.mono",
					text_size = "$font.size.sm",
					color = "$text.tertiary",
				},
			},
			ui.show(
				function(): boolean
					return now().added ~= nil
				end,
				function(): Node
					return ui.row {
						shrink = 0,
						gap = "$zeron.space.tight",
						font = "$font.mono",
						text_size = "$font.size.sm",
						ui.text {
							function(): string
								return `+{now().added or 0}`
							end,
							tabular = true,
							color = "$success",
						},
						ui.show(function(): boolean
							local r = now().removed
							return r ~= nil and r > 0
						end, ui.text {
							function(): string
								return `−{now().removed or 0}`
							end,
							tabular = true,
							color = "$danger",
						}),
					}
				end
			),
			tag(now),
			if t.kind == "workflow"
				then ui.text {
					function(): string
						local run = now().workflow
						return if run then WorkflowRun.progress(run) else ""
					end,
					class = "workflow-progress",
					shrink = 0,
					tabular = true,
					text_size = "$font.size.xs",
					color = "$text.tertiary",
				}
				else nil,
			ui.show(
				function(): boolean
					return lane() == nil and has_expandable()
				end,
				function(): Node
					return chevron(showing)
				end
			),
			ui.show(
				function(): boolean
					return lane() ~= nil
				end,
				function(): Node
					return ui.div {
						w = GLYPH_SIZE,
						h = GLYPH_SIZE,
						shrink = 0,
						items = "center",
						justify = "center",
						color = "$text.tertiary",
						Icon { name = "arrow-up-right", size = 14 },
					}
				end
			),
		}
	end
	local function expanded_exec_header(): Node
		return ui.row {
			w_full = true,
			min_w = 0,
			h = ROW,
			pl = "$space.2",
			pr = "$space.1",
			gap = "$space.2",
			items = "center",
			ui.row {
				grow = 1,
				min_w = 0,
				gap = "$space.1",
				items = "center",
				ui.button {
					h = 24,
					p = 0,
					gap = "$space.2",
					shrink = 0,
					items = "center",
					rounded = "$radius.sm",
					bg = "#00000000",
					color = "$text.primary",
					hover = { bg = "#00000000" },
					active = { bg = "#00000000" },
					focus = control.ring,
					selectable = false,
					label = label,
					expanded = true,
					cursor = "pointer",
					on_click = toggle,
					glyph_node(),
					ui.text {
						said,
						literal = true,
						shrink = 0,
						text_size = "$font.size.md",
						color = function(): string
							return if failed() then "$danger" else "$text.primary"
						end,
					},
				},
				ui.scroll_x {
					grow = 1,
					min_w = 0,
					fade_x = { 12, 24 },
					fade_overflow = true,
					class = "tool-command-scroll",
					ui.presence(function(): string
						return single_line_command(now())
					end, function(cmd: string): Node
						return ToolDetail.highlighted_node(cmd, "shell", {
							shrink = 0,
							pr = "$space.2",
							color = "$text.primary",
						})
					end),
				},
			},
			ui.row {
				shrink = 0,
				gap = ui.raw(2, "tight icon pair"),
				items = "center",
				selectable = false,
				ui.show(
					function(): boolean
						local c = now().copy_command
						return type(c) == "string" and c ~= ""
					end,
					function(): Node
						return ToolDetail.CopyButton {
							text = function(): string
								return copy_command_text(now())
							end,
							compact = true,
						}
					end
				),
				tag(now),
				ui.button {
					label = locale.t("common.close"),
					w = 24,
					h = 24,
					p = 0,
					shrink = 0,
					items = "center",
					justify = "center",
					rounded = "$radius.sm",
					bg = "#00000000",
					color = "$text.tertiary",
					hover = { bg = "$hover", color = "$text.primary" },
					active = { bg = "$pressed" },
					focus = control.ring,
					cursor = "pointer",
					selectable = false,
					on_click = toggle,
					Icon { name = "alt-arrow-down", size = 14 },
				},
			},
		}
	end
	-- The step that asked stands aside for its question until it's answered.
	local function asking(): boolean
		local a = if ask then ask.ask() else nil
		return a ~= nil and a.tool ~= nil and asks_about(now(), a.tool)
	end
	local function step(): Node
		return ui.column {
			w_full = true,
			min_w = 0,
			overflow = "hidden",
			my = function(): any
				return if showing() then "$space.1" else 0
			end,
			p = function(): any
				return if showing() then ui.raw(3, "four from the outer edge, its hairline counted") else 0
			end,
			rounded = function(): string
				return if showing() then "$radius.xl" else "$radius.md"
			end,
			border = function(): number
				return if showing() then 1 else 0
			end,
			border_color = "$border",
			bg = function(): string
				return if showing() then "$surface.raised" else "#00000000"
			end,
			if t.kind == "exec"
				then ui.show(showing, expanded_exec_header, standard_header)
				else standard_header(),
			ui.show(showing, function(): Node
				if now().merged then
					return ui.column {
						w_full = true,
						ui.each(ui.computed(function(): { Tool }
							return now().merged or {}
						end), function(_m: Tool, _i: number, item: State<Tool>): Node
							return row(function(): Tool
								return item:get()
							end, function(): boolean
								return false
							end, function(): boolean
								return false
							end, open_subagent, nil, nil, nil, true, pictures, nil, nil, true)
						end, { key = key_of }),
					}
				end
				return Opened { now = now, pictures = pictures, open_subagent = open_subagent }
			end),
		}
	end
	return ui.column {
		w_full = true,
		relative = true,
		on_resize = resized,
		if nested then nil else tree_line.line(below),
		ui.div {
			w_full = true,
			pl = if nested then 0 else ui.raw(TIP, "past the trunk"),
			if ask
				then ui.show(asking, function(): Node
					return ui.div { w_full = true, py = "$space.1", Ask.Card { view = ask, tool = now } }
				end, step)
				else step(),
		},
	}
end

-- Reads in a row are one step: the noisiest kind, and rarely what's looked for.
local function merges(t: Tool): boolean
	return t.kind == "read" and not t.failed and not t.asked and not t.review and (t.pictures == nil or #t.pictures == 0)
end
local function merger(): (list: { Tool }) -> { Tool }
	local made: { [string]: Tool } = {}
	return function(list: { Tool }): { Tool }
		local any = false
		for i = 2, #list do
			if merges(list[i]) and merges(list[i - 1]) then
				any = true
				break
			end
		end
		if not any then
			return list
		end
		local out: { Tool } = {}
		local i = 1
		while i <= #list do
			local last = i
			while merges(list[i]) and list[last + 1] and merges(list[last + 1]) do
				last += 1
			end
			if last == i then
				table.insert(out, list[i])
			else
				local id = `reads:{key_of(list[i])}`
				local was = made[id]
				local same = was ~= nil and #(was.merged :: { Tool }) == last - i + 1
				if same then
					for k = i, last do
						if (was.merged :: { Tool })[k - i + 1] ~= list[k] then
							same = false
							break
						end
					end
				end
				if not same then
					was = { id = id, kind = "read", verb = "Read", merged = table.move(list, i, last, 1, {}) }
					made[id] = was
				end
				table.insert(out, was)
			end
			i = last + 1
		end
		return out
	end
end

return ui.component(function(props: Props): Node
	local function open_step(): boolean
		if props.going and props.going() then
			for _, t in props.tools() do
				if t.open then
					return true
				end
			end
		end
		return false
	end
	local under_way = ui.computed(open_step)
	local function live(): boolean
		return (props.live ~= nil and props.live()) or under_way:get()
	end
	local ask = props.ask
	local function asked_here(): boolean
		local a = if ask then ask.ask() else nil
		if not a or not a.tool then
			return false
		end
		for _, t in props.tools() do
			if t.id == a.tool then
				return true
			end
		end
		return false
	end
	local asking = ui.computed(asked_here)
	local own = ui.use_state(nil :: boolean?)
	local key = props.key
	local function choice(): boolean?
		return if key then GROUPS_CHOSEN:get()[key] else own:get()
	end
	local function choose(on: boolean)
		if key then
			GROUPS_CHOSEN:set_key(key, on)
		else
			own:set(on)
		end
	end
	local function open(): boolean
		local c = choice()
		if c ~= nil and not asking:get() then
			return c
		end
		if live() or asking:get() then
			return true
		end
		-- A workflow outlives the turn that started it.
		for _, t in props.tools() do
			if t.workflow and t.workflow.state == "running" then
				return true
			end
		end
		return false
	end
	local opened = ui.computed(open)
	local group_key = key or tostring(own)
	local prev_dirty: { DirtyEntry }? = nil
	local merge = merger()
	local raw_tools = ui.computed(function(): { Tool }
		local raw = props.tools()
		if type(raw) ~= "table" then
			prev_dirty = nil
			return {}
		end
		local n_raw = #raw
		if n_raw == 0 then
			prev_dirty = nil
			return raw
		end
		if n_raw == 1 then
			local first = raw[1]
			if type(first) == "table" and type(first.id) == "string" and first.id ~= "" then
				prev_dirty = nil
				return raw
			end
		end
		local id_counts: { [string]: number } = {}
		local dirty = false
		for i = 1, n_raw do
			local t = raw[i]
			if type(t) ~= "table" or type(t.id) ~= "string" or t.id == "" or id_counts[t.id] ~= nil then
				dirty = true
				break
			end
			id_counts[t.id] = 1
		end
		if not dirty then
			prev_dirty = nil
			return raw
		end
		table.clear(id_counts)
		local fb_counts: { [string]: number } = {}
		local rows: { any } = {}
		for i = 1, n_raw do
			local t = raw[i]
			if type(t) == "table" then
				table.insert(rows, t)
				if type(t.id) == "string" and t.id ~= "" then
					id_counts[t.id] = (id_counts[t.id] or 0) + 1
				end
				local fb = fallback_identity(t)
				if fb then
					fb_counts[fb] = (fb_counts[fb] or 0) + 1
				end
			end
		end
		local used_keys: { [string]: boolean } = {}
		local assigned: { [number]: string } = {}
		local pending: { number } = {}
		for i = 1, #rows do
			local t = rows[i]
			if type(t.id) == "string" and t.id ~= "" and id_counts[t.id] == 1 then
				used_keys[t.id] = true
			end
		end
		for i = 1, #rows do
			local t = rows[i]
			if type(t.id) == "string" and t.id ~= "" and id_counts[t.id] == 1 then
				continue
			end
			local fb = fallback_identity(t)
			if fb and fb_counts[fb] == 1 then
				local k = `{group_key}\0fb\0{fb}`
				if not used_keys[k] then
					used_keys[k] = true
					assigned[i] = k
					continue
				end
			end
			table.insert(pending, i)
		end
		local next_dirty: { DirtyEntry } = {}
		if #pending > 0 then
			local prev = prev_dirty
			local prev_used: { [number]: boolean } = {}
			if prev and #prev > 0 then
				local by_ref: { [any]: { number } } = {}
				for pi = 1, #prev do
					local r = prev[pi].ref
					local list = by_ref[r]
					if not list then
						list = {}
						by_ref[r] = list
					end
					table.insert(list, pi)
				end
				local cur_ref_count: { [any]: number } = {}
				for _, idx in pending do
					local r = rows[idx]
					cur_ref_count[r] = (cur_ref_count[r] or 0) + 1
				end
				for _, idx in pending do
					local r = rows[idx]
					local list = by_ref[r]
					if list and #list == 1 and cur_ref_count[r] == 1 then
						local pi = list[1]
						local cand = prev[pi].key
						if not prev_used[pi] and not used_keys[cand] and same_row_snapshot(prev[pi], r) then
							prev_used[pi] = true
							used_keys[cand] = true
							assigned[idx] = cand
						end
					end
				end
			end
			for _, idx in pending do
				local r = rows[idx]
				local k = assigned[idx]
				if not k then
					repeat
						anon_gen += 1
						k = `{group_key}\0__anon:{anon_gen}`
					until not used_keys[k]
					used_keys[k] = true
					assigned[idx] = k
				end
				table.insert(next_dirty, {
					ref = r,
					id = r.id,
					kind = r.kind,
					verb = r.verb,
					target = r.target,
					call = r.call,
					out = r.output,
					diff = r.diff,
					stats = r.stats,
					pictures = r.pictures,
					key = k,
				})
			end
		end
		prev_dirty = if #next_dirty > 0 then next_dirty else nil
		local out: { Tool } = {}
		for i = 1, #rows do
			local t = rows[i]
			local k = assigned[i]
			if k then
				local copy: any = table.clone(t)
				copy._list_key = k
				table.insert(out, copy)
			else
				table.insert(out, t)
			end
		end
		return out
	end)
	local tools = ui.computed(function(): { Tool }
		return merge(raw_tools:get())
	end)
	local count = ui.computed(function(): number
		return #tools:get()
	end)
	-- Only thoughts: the head is the thought, its words right under it.
	local alone = ui.computed(function(): boolean
		local list = tools:get()
		return #list == 1 and list[1].kind == "thought"
	end)
	local function setup(): boolean
		local first = tools:get()[1]
		return first ~= nil and (first.kind == "cloud" or first.kind == "git")
	end
	local counted = ui.computed(function(): { said: { Phrase }, failed: number }
		local going = live()
		local a = if ask then ask.ask() else nil
		local said, failed = summary(raw_tools:get(), function(t: Tool): boolean
			return (going and t.open == true) or (a ~= nil and a.tool ~= nil and t.id == a.tool)
		end)
		return { said = said, failed = failed }
	end)
	local function lead(): string
		if asking:get() then
			return locale.s("ds.composer_ask.needs_you")
		end
		local given = if setup() and props.summary then props.summary() else nil
		if given then
			return given
		end
		if alone:get() then
			local id = key_of(tools:get()[1])
			local secs = THOUGHT_SECS:get()[id]
			return if live()
				then locale.s("ds.activity.thinking")
				elseif secs then locale.s("ds.activity.thought_for", { time = status.elapsed(secs) })
				else locale.s("ds.activity.thought")
		end
		if live() then
			return locale.s("ds.activity.working")
		end
		local secs = if props.worked then props.worked() else nil
		return if secs then locale.s("ds.activity.worked_for", { time = status.elapsed(secs) }) else locale.s("ds.activity.worked")
	end
	local function rest(): { Phrase }
		return if setup() or alone:get() then {} else counted:get().said
	end
	local function failures(): string?
		local n = counted:get().failed
		return if n > 0 and not setup() then locale.s("ds.activity.failed", { n = tostring(n) }) else nil
	end
	local title = ui.computed(function(): string
		local parts = { lead() }
		local bad = failures()
		for _, p in rest() do
			table.insert(parts, p.text)
		end
		if bad then
			table.insert(parts, bad)
		end
		return table.concat(parts, " · ")
	end)
	local mounted = ui.use_state(opened:peek())
	local chevron_open = ui.use_state(opened:peek())
	local tree_made = ui.use_state(opened:peek())
	local unfolded = ui.use_state(opened:peek())
	local folding: (() -> ())? = nil
	ui.effect(function()
		local on = opened:get()
		chevron_open:set(on)
		if folding then
			folding()
			folding = nil
		end
		if on then
			ui.batch(function()
				tree_made:set(true)
				mounted:set(true)
			end)
		elseif mounted:peek() then
			folding = ui.after(FOLD, function()
				folding = nil
				mounted:set(false)
			end)
		end
	end)
	local Tree = ui.component(function(_: {}): Node
		local own_key = group_key
		local heights = ui.use_state({} :: { number })
		local listed: { string } = {}
		local arriving: { [string]: boolean } = {}
		local was_mounted = false
		local line = ui.theme.get("zeron.prose.small.line") :: number
		local first_folded = ROW + THOUGHT_LINES * line + (ROW - line) / 2
		local function height_of(t: Tool): number
			local h = MEASURED[`{own_key}:{key_of(t)}`]
			local open = call_open(CALLS_OPEN:peek(), key_of(t), t)
			if t.kind ~= "thought" then
				if not open then
					return ROW
				end
				if h then
					return h
				end
				if t.workflow then
					return ROW + WorkflowRun.height(t.workflow)
				end
				-- Reasonable initial height estimate for unmeasured expanded tool cards so
				-- first-scroll virtualization doesn't resize every row from 26 px to 340 px.
				if type(t.diff) == "table" and type((t.diff :: any).lines) == "table" then
					local n = #((t.diff :: any).lines)
					return ROW + math.min(340, math.max(60, n * 21 + 48))
				end
				if type(t.stats) == "table" and #(t.stats :: any) > 0 then
					return ROW + math.min(260, #(t.stats :: any) * 24 + 32)
				end
				if type(t.output) == "string" and t.output ~= "" then
					local _, nl = string.gsub(t.output, "\n", "")
					return ROW + math.min(286, math.max(52, (nl + 1) * 19 + 46))
				end
				return ROW + 84
			end
			local id = key_of(t)
			local chosen = THOUGHTS_SHOWN:peek()[id]
			local shown = alone:peek() or (if chosen == nil then t.live == true else chosen)
			if not shown then
				return ROW
			end
			if h and h > ROW and (open or h <= first_folded) then
				return h
			end
			return first_folded
		end
		ui.effect(function()
			local list = tools:get()
			local m = mounted:get()
			local n = #list
			local same = #listed <= n
				and (#listed == 0 or (key_of(list[1]) == listed[1] and key_of(list[#listed]) == listed[#listed]))
			ui.batch(function()
				if not same then
					heights:set({})
					table.clear(listed)
				end
				for i = #listed + 1, n do
					local t = list[i]
					local tk = key_of(t)
					listed[i] = tk
					if m and was_mounted then
						arriving[tk] = true
					end
					heights:push(height_of(t))
				end
			end)
			was_mounted = m
		end)
		local function row_view(t: Tool?, index: State<number>, item: State<Tool>): Node
			if type(t) ~= "table" then
				return ui.div {}
			end
			local id = key_of(t)
			local function place(): number
				return index:get()
			end
			local function resized(size: { w: number, h: number })
				local k = `{own_key}:{id}`
				local prev = MEASURED[k]
				if prev == nil or math.abs(prev - size.h) >= 0.5 then
					kept_set(MEASURED, k, size.h)
				end
				local i = index:peek()
				local held = heights:peek()[i]
				if held ~= nil and math.abs(held - size.h) >= 0.5 then
					heights:set_key(i, size.h)
				end
			end
			local last: Tool = t
			local function made(): Node
				return row(function(): Tool
					local cur = item:get()
					if type(cur) == "table" then
						last = cur
					end
					return last
				end, function(): boolean
					return place() < count:get()
				end, function(): boolean
					-- Each step says whether it's under way; from a host that doesn't, the last one is.
					local open = item:get().open
					if open == nil then
						return live() and place() == count:get()
					end
					return open and live()
				end, props.open_subagent, props.thought, props.key, resized, if t.open == nil then place() < count:peek() else not (t.open and live()), props.pictures, alone:peek(), ask)
			end
			if arriving[id] then
				arriving[id] = nil
				return ui.presence(function(): string
					return "row"
				end, made, { enter = ENTER, initial = true, w_full = true })
			end
			return made()
		end

		return ui.column {
			w_full = true,
			overflow = "hidden",
			layout = "height",
			layout_clip = true,
			layout_duration = FOLD,
			layout_ease = "outQuart",
			max_h = function(): number
				return if opened:get() and unfolded:get() then 1e6 else 0
			end,
			on_mount = function()
				if not unfolded:peek() then
					ui.after(0, function()
						unfolded:set(true)
					end)
				end
			end,
			if props.body
				then ui.presence(function(): string?
					return if mounted:get() then "body" else nil
				end, function(): Node
					return (props.body :: () -> Node)()
				end, { w_full = true })
				else ui.show(
				mounted,
				ui.list {
					w_full = true,
					virtualize = "ancestor",
					data = tools,
					-- (A thought standing alone is built again as a row once steps follow it.)
					key = function(t: Tool): string
						return if alone:get() then `alone:{key_of(t)}` else key_of(t)
					end,
					heights = heights,
					row = row_view,
				}
			),
		}
	end)

	local function state(): StatusGlyph.Kind
		return if asking:get() then "waiting" elseif live() and not alone:get() then "working" else "idle"
	end
	local begun = live()
	return ui.column {
		w_full = true,
		ui.show(
			function()
				return count:get() > 0
			end,
			ui.button {
				label = title,
				expanded = opened,
				selectable = false,
				h = HEADER,
				px = "$space.2",
				bg = "#00000000",
				hover = { bg = "$hover" },
				active = { bg = "$pressed" },
				rounded = "$radius.md",
				w_full = true,
				items = "center",
				gap = "$space.2",
				cursor = "pointer",
				focus = control.ring,
				on_click = function()
					choose(not open())
				end,
				on_press = function() end,
				on_release = function() end,
				ui.div {
					w = LOADER,
					h = LOADER,
					shrink = 0,
					items = "center",
					justify = "center",
					ui.show(function(): boolean
						return state() ~= "idle"
					end, function(): Node
						return StatusGlyph { kind = state }
					end, function(): Node
						return ui.div {
							w = 14,
							h = 14,
							items = "center",
							justify = "center",
							color = "$text.tertiary",
							rotate = motion.spring(chevron_open, { from = 0, to = 90, stiffness = 380, damping = 30 }),
							Icon { name = "alt-arrow-right", size = 14 },
						}
					end),
				},
				ui.text {
					lead,
					shrink = 0,
					text_size = "$font.size.md",
					color = function(): string
						return if asking:get() then "$zeron.status.approval" else "$text.secondary"
					end,
				},
				ui.show(function(): boolean
					return #rest() > 0
				end, function(): Node
					-- One line of whole phrases: one that doesn't fit wraps out of sight.
					return ui.row {
						flex_wrap = true,
						items = "center",
						h = "$font.line.sm",
						overflow = "hidden",
						shrink = 1,
						min_w = 0,
						ui.each(ui.computed(rest), function(_p: Phrase, _i: number, phrase: State<Phrase>): Node
							return FadeText {
								function(): string
									local p = phrase:get()
									local first = rest()[1]
									return if first and first.kind == p.kind then p.text else ` · {p.text}`
								end,
								roll = begun,
								glide = false,
								shrink = 1,
								min_w = 0,
								max_w = "100%",
								text_size = "$font.size.sm",
								line_height = "$font.line.sm",
								color = "$text.tertiary",
							}
						end, {
							key = function(p: Phrase): string
								return p.kind
							end,
						}),
					}
				end),
				ui.show(function(): boolean
					return failures() ~= nil
				end, function(): Node
					return ui.text {
						function(): string
							return `· {failures() or ""}`
						end,
						shrink = 0,
						text_size = "$font.size.sm",
						color = "$danger",
					}
				end),
			}
		),
		ui.show(tree_made, Tree {}),
	}
end)
