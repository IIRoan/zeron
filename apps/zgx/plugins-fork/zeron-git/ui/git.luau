-- Reuse the design system without modifying it for other plugins. The
-- fork adds file icons, combined diffs, native paint and sideways scrolling.
local Git = require("@ds/git")
local Badge = require("@ds/badge")
local FileIcon = require("@ds/file_icons")
local FadeText = require("@ds/fade_text")
local Inline = require("@ds/inline_block")
local locale = require("@ds/locale")
local Syntax = require("@ds/syntax")
local lex = require("@ds/syntax/lex")

local M = table.clone(Git)
export type Line = Git.Line
export type Pair = Git.Pair
export type BlockCtx = Git.BlockCtx
export type Block = Git.Block

export type File = { path: string, status: string, add: number, del: number }

function M.file_row(f: File, check: Node?, label: string?, opts: { h: number?, px: any? }?): Node
	return ui.row {
		w_full = true,
		h = (opts and opts.h) or 36,
		px = (opts and opts.px) or "$space.3",
		gap = "$space.2",
		items = "center",
		check,
		Badge.FileStatus { status = f.status :: any },
		FileIcon { name = string.match(f.path, "[^/]+$") or f.path, size = 16 },
		FadeText {
			label or f.path,
			grow = 1,
			text_size = "$font.size.md",
			color = if f.status == "deleted" then "$text.tertiary" else "$text.primary",
		},
		Badge.DiffStat { added = f.add, removed = f.del },
	}
end

-- Stop at the display limit without allocating a line table for an
-- entire lockfile. Ignore file headers and a final newline.
function M.parse(patch: string, limit: number): ({ Line }, boolean)
	local out: { Line } = {}
	local old, new = 0, 0
	-- A combined diff's hunks (a conflict's, `diff --cc`:
	-- `@@@ -a,b -c,d +e,f @@@`) sign each line once per parent: `cols`
	-- columns of signs, read against the first parent (HEAD), as a unified
	-- diff of HEAD and the file now. A line only another parent had is
	-- neither side's, and left out.
	local cols = 1
	local function each(line: string)
		local a, c = string.match(line, "^@@ %-(%d+),?%d* %+(%d+)")
		local ats: string? = nil
		if not a then
			ats, a, c = string.match(line, "^(@@@+) %-(%d+),?%d* .-%+(%d+)")
		end
		if a then
			old, new = tonumber(a) :: number, tonumber(c) :: number
			cols = if ats then #ats - 1 else 1
			table.insert(out, { kind = "hunk", text = line })
			return
		end
		local first = string.sub(line, 1, 1)
		local text = string.sub(line, cols + 1)
		if first == " " and cols > 1 and string.find(string.sub(line, 2, cols), "-", 1, true) then
			return
		end
		if first == "\\" then
			return
		elseif first == "+" then
			table.insert(out, { kind = "+", new = new, text = text })
			new += 1
		elseif first == "-" then
			table.insert(out, { kind = "-", old = old, text = text })
			old += 1
		else
			table.insert(out, { kind = " ", old = old, new = new, text = text })
			old += 1
			new += 1
		end
	end
	local at = if string.sub(patch, 1, 2) == "@@" then 1 else (string.find(patch, "\n@@", 1, true) or #patch) + 1
	for _ = 1, limit do
		if at > #patch then break end
		local stop = string.find(patch, "\n", at, true) or #patch + 1
		each(string.sub(patch, at, stop - 1))
		at = stop + 1
	end
	return out, at <= #patch
end

function M.paint_request(path: string, source: any, lines: { Line }): any
	local old, new, pairs = {}, {}, {}
	for _, line in lines do
		if line.old then table.insert(old, line.old) end
		if line.new then table.insert(new, line.new) end
	end
	for _, pair in Git.pairs(lines) do
		if pair.left and pair.right and pair.left.kind == "-" and pair.right.kind == "+" then
			table.insert(pairs, { pair.left.old, pair.right.new })
		end
	end
	return { path = path, oldText = source.oldText, newText = source.newText, oldLines = old, newLines = new, pairs = pairs }
end

local TAB = 4
local function expand(text: string): string
	if #text > 16384 then return text end -- keep pathological lines as plain text
	if not string.find(text, "\t", 1, true) then
		return text
	end
	local out, col = {}, 0
	for ch in string.gmatch(text, utf8.charpattern) do
		if ch == "\t" then
			local n = TAB - col % TAB
			table.insert(out, string.rep(" ", n))
			col += n
		else
			table.insert(out, ch)
			col += 1
		end
	end
	return table.concat(out)
end

-- A diff's lines coloured as their language is (ds/syntax: the editor's
-- own highlighters), worked out once per list of lines, the first time
-- one of them is drawn: each line's runs by its index (none for a hunk's
-- header). A hunk starts the lexer afresh (a comment open across one
-- isn't known); a language Zeron doesn't colour, none at all.
export type Run = { text: string, color: string, bg: string? }
local painted: { [any]: any } = setmetatable({}, { __mode = "k" }) :: any
M.paint_version=ui.state("git.native_paint_version",0)
local TEXT = lex.C.text
local function runs(line: string, spans: { any }): { Run }
	local out: { Run } = {}
	local at = 1
	for _, sp in spans do
		local from, to = math.max(sp[1], at), math.min(sp[2], #line)
		if from > at then
			table.insert(out, { text = string.sub(line, at, from - 1), color = TEXT })
		end
		if to >= from then
			table.insert(out, { text = string.sub(line, from, to), color = sp[3] })
			at = to + 1
		end
	end
	if at <= #line then
		table.insert(out, { text = string.sub(line, at), color = TEXT })
	end
	return out
end
-- Fallback lexing yields between small batches. A native result replaces
-- its cache, so an obsolete fallback job cannot overwrite full-file syntax.
-- The module owns the pump, rather than a virtual row: scrolling a row
-- away must not cancel a file's unfinished highlighting forever.
local fallback_jobs: { () -> boolean } = {}
local fallback_wake = ui.state("git.fork_fallback_wake", 0)
ui.effect(function()
	fallback_wake:get()
	local function pump()
		local job = fallback_jobs[1]
		if not job then return end
		if job() then table.remove(fallback_jobs, 1) end
		if #fallback_jobs > 0 then ui.after(1, pump) end
	end
	if #fallback_jobs > 0 then ui.after(1, pump) end
end)
local FALLBACK_LINES = 2000
function M.highlight(lines: { Line }, path: string?): { [number]: { Run } }?
	local known = painted[lines]
	if known ~= nil then return if known then known else nil end
	local h = if path then Syntax.highlighter(Syntax.language(path)) else nil
	if not h then painted[lines] = false; return nil end
	local out: { [number]: { Run } } = {}
	painted[lines] = out
	local source = setmetatable({ lines }, { __mode = "v" })
	local index, old_state, new_state = 1, 0 :: any, 0 :: any
	-- (Its first FALLBACK_LINES lines alone, the rest plain: a conflicted
	-- lockfile's or translation file's 10,000 lines, coloured whole, ran
	-- the Git plugin out of memory.)
	local function batch()
		local list = source[1]
		if not list or painted[list] ~= out then return true end
		local most = math.min(#list, FALLBACK_LINES)
		local start, bytes, count = os.clock(), 0, 0
		while index <= most and count < 32 and bytes < 8192 and os.clock() - start < 0.002 do
			local i, l = index, list[index]
			index += 1; count += 1; bytes += #l.text
			if l.kind == "hunk" or #l.text > 8192 then
				old_state, new_state = 0, 0
			else
				local text = expand(l.text)
				local spans
				if l.kind == "-" then spans, old_state = h(text, old_state)
				elseif l.kind == "+" then spans, new_state = h(text, new_state)
				else
					local ignored; ignored, old_state = h(text, old_state)
					spans, new_state = h(text, new_state)
				end
				if #spans <= 128 then out[i] = runs(text, spans) end
			end
		end
		if index > most then M.paint_version:add(1); return true end
		return false
	end
	table.insert(fallback_jobs, batch)
	fallback_wake:add(1)
	return out
end

-- Native syntax is already parsed off the UI thread. Keep it as a lazy
-- cache: virtual rows paint only the lines actually on screen. A line's
-- ranges are sorted/disjoint, so cursors replace the old quadratic scans.
local function paint_line(line: Line, data: any): { Run }?
	if line.kind == "hunk" or #line.text > 16384 then return nil end
	local side = if line.kind == "-" then "old" else "new"
	local number = if side == "old" then line.old else line.new
	local spans = (data[side] or {})[tostring(number)] or {}
	local marks = (data[if side == "old" then "removed" else "added"] or {})[tostring(number)] or {}
	-- Highlighting is optional; pathological lines still show their text.
	if #spans + #marks > 128 then return nil end
	local bounds = { [1] = true, [#line.text + 1] = true }
	for _, ranges in { spans, marks } do
		for _, r in ranges do bounds[r[1]] = true; bounds[r[2] + 1] = true end
	end
	local ordered = {}
	for n in bounds do if n >= 1 and n <= #line.text + 1 then table.insert(ordered, n) end end
	table.sort(ordered)
	local result, col, si, mi = {}, 0, 1, 1
	for n = 1, #ordered - 1 do
		local a, b = ordered[n], ordered[n + 1] - 1
		while si <= #spans and spans[si][2] < a do si += 1 end
		while mi <= #marks and marks[mi][2] < a do mi += 1 end
		local sp, mark = spans[si], marks[mi]
		local color = if sp and a >= sp[1] and a <= sp[2] then sp[3] else TEXT
		local bg = if mark and a >= mark[1] and a <= mark[2]
			then (if side == "old" then "$zeron.tone.danger.edge" else "$zeron.tone.success.edge") else nil
		local text = string.sub(line.text, a, b)
		-- The normal, tab-free case needs no per-character allocations.
		if string.find(text, "\t", 1, true) then
			local from, parts = 1, {}
			for at in string.gmatch(text, "()\t") do
				local part = string.sub(text, from, at - 1)
				col += utf8.len(part) or #part
				local width = TAB - col % TAB
				table.insert(parts, part); table.insert(parts, string.rep(" ", width))
				col += width; from = at + 1
			end
			local part = string.sub(text, from)
			table.insert(parts, part); col += utf8.len(part) or #part
			text = table.concat(parts)
		else col += utf8.len(text) or #text end
		table.insert(result, { text = text, color = color, bg = bg })
	end
	return result
end
function M.paint(lines: { Line }, data: any)
	if data.limited then return end
	local source = setmetatable({ lines }, { __mode = "v" })
	local cache = setmetatable({}, { __index = function(cache: any, i: number): any
		local list = source[1]
		local line = list and list[i]
		local result = if line then paint_line(line, data) else nil
		if result then rawset(cache, i, result) end
		return result
	end })
	painted[lines] = cache
	M.paint_version:add(1)
end

local NUM, SIGN = 36, 16
function M.gutter(narrow: boolean?): number
	return Inline.SLOT + (if narrow then NUM else NUM * 2) + SIGN
end

-- One line of the diff. With `on_comment`, the + shows in its slot at the
-- line's start under the pointer, to say something about it.
-- The text of a line: its colours (`runs`), or plain, never wrapped: in a
-- box of its own that clips it, scrolled sideways by the list's `shift`
-- (its `x`), each line's text box held by the list (`track`, its width
-- read as it's laid out) and its room told (`room`), so the numbers before
-- it stay put.
export type Shift = { x: State<number>, track: (ref: any) -> (), room: (w: number) -> () }
local function code(l: Line, runs_of: { Run }?, shift: Shift?): Node
	local base: { [any]: any } = {
		literal = true,
		shrink = 0,
		pr = "$space.3",
		font = "$font.mono",
		text_size = "$font.size.sm",
		color = "$text.primary",
	}
	local text: Node
	if not runs_of or #runs_of == 0 then
		base[1] = expand(l.text)
		text = ui.text(base)
	else
		for k, r in runs_of do
			base[k] = ui.span { r.text, color = r.color, bg = r.bg, literal = true }
		end
		text = ui.rich(base)
	end
	return ui.row {
		grow = 1,
		min_w = 0,
		items = "center",
		overflow = "hidden",
		on_resize = if shift
			then function(size)
				shift.room(size.w)
			end
			else nil,
		-- (The text as wide as it runs, moved by the list's shift.)
		ui.row {
			shrink = 0,
			ref = if shift then shift.track(ui.ref()) else nil,
			x = if shift
				then function(): number
					return -shift.x:get()
				end
				else nil,
			text,
		},
	}
end

local function add_props(base: { [string]: any }, extra: { [string]: any }?, dragging: State<boolean>): { [string]: any }
	if not extra then
		return base
	end
	local p = table.clone(base)
	for k, v in extra do
		p[k] = v
	end
	local drag, ended = extra.on_drag, extra.on_drag_end
	if drag then
		p.on_drag = function(): any
			dragging:set(true)
			return drag()
		end
		p.on_drag_end = function(payload: any, accepted: boolean)
			dragging:set(false)
			if ended then
				ended(payload, accepted)
			end
		end
	end
	return p
end
local DiffLine = ui.component(function(props: { line: Line, narrow: boolean?, on_comment: (() -> ())?, runs: { Run }?, shift: Shift?, mark: (() -> string?)?, slot: { [string]: any }?, row: { [string]: any }? }): Node
	local over = ui.use_state(false)
	local dragging = ui.use_state(false)
	local l = props.line
	local wash = if l.kind == "+" then "$zeron.tone.success.wash" elseif l.kind == "-" then "$zeron.tone.danger.wash" else nil
	local ink = if l.kind == "+" then "$zeron.diff.added" elseif l.kind == "-" then "$zeron.diff.removed" else "$text.tertiary"
	local slot: { [any]: any } = {
		w = Inline.SLOT,
		h = M.LINE_H,
		shrink = 0,
		items = "center",
		justify = "center",
		if props.on_comment
			then ui.show(function()
				return over:get() or dragging:get()
			end, Inline.Add(add_props({
				label = if l.new
					then locale.s("ds.git.comment_on_line", { n = tostring(l.new) })
					else locale.s("ds.git.comment_on_old_line", { n = tostring(l.old) }),
				on_click = props.on_comment,
			}, props.slot, dragging) :: any))
			else nil,
	}
	local numbers: { Node } = { ui.div(slot) }
	if props.narrow then
		table.insert(numbers, ui.text { tostring(l.new or l.old or ""), w = NUM, shrink = 0, align = "right", font = "$font.mono", text_size = "$font.size.xs", color = "$text.tertiary", tabular = true })
	else
		table.insert(numbers, ui.text { if l.old then tostring(l.old) else "", w = NUM, shrink = 0, align = "right", font = "$font.mono", text_size = "$font.size.xs", color = "$text.tertiary", tabular = true })
		table.insert(numbers, ui.text { if l.new then tostring(l.new) else "", w = NUM, shrink = 0, align = "right", font = "$font.mono", text_size = "$font.size.xs", color = "$text.tertiary", tabular = true })
	end
	table.insert(numbers, ui.text { if l.kind == " " then "" else l.kind, w = SIGN, shrink = 0, align = "center", font = "$font.mono", text_size = "$font.size.sm", color = ink })
	local kids: { Node } = numbers
	table.insert(kids, code(l, props.runs, props.shift))
	local mark = Git.mark_of(props.mark)
	if mark then
		table.insert(kids, mark)
	end
	local row: { [any]: any } = {
		class = "diff-line",
		label = `{if l.kind == " " then " " else l.kind}{l.text}`,
		w_full = true,
		h = M.LINE_H,
		items = "center",
		relative = true,
		bg = wash,
		on_hover = if props.on_comment
			then function(inside: boolean)
				over:set(inside)
			end
			else nil,
		table.unpack(kids),
	}
	for k, v in props.row or {} do
		row[k] = v
	end
	return ui.row(row)
end)
M.DiffLine = DiffLine

-- A pair of lines side by side (`M.pairs`): each half its number, sign
-- and text, on its own wash; a half with no line (a line only put in, or
-- only taken out) a quiet blank. Comments go on the right: what's said
-- is said of the change as it now stands.
local function half(l: Line?, side: string, runs_of: { Run }?, shift: Shift?, slot: Node?): Node
	if not l then
		return ui.row {
			w = 0,
			grow = 1,
			min_w = 0,
			min_h = M.LINE_H,
			h_full = true,
			bg = "$zeron.secondary.bg",
			aria_hidden = true,
		}
	end
	local kind = l.kind
	local wash = if kind == "+" then "$zeron.tone.success.wash" elseif kind == "-" then "$zeron.tone.danger.wash" else nil
	local ink = if kind == "+" then "$zeron.diff.added" elseif kind == "-" then "$zeron.diff.removed" else "$text.tertiary"
	local n = if side == "left" then l.old else l.new
	return ui.row {
		w = 0,
		grow = 1,
		min_w = 0,
		min_h = M.LINE_H,
		h_full = true,
		items = "center",
		overflow = "hidden",
		bg = wash,
		slot,
		ui.text { if n then tostring(n) else "", w = NUM, shrink = 0, align = "right", font = "$font.mono", text_size = "$font.size.xs", color = "$text.tertiary", tabular = true },
		ui.text { if kind == " " then "" else kind, w = SIGN, shrink = 0, align = "center", font = "$font.mono", text_size = "$font.size.sm", color = ink },
		code(l, runs_of, shift),
	}
end

local SplitLine = ui.component(function(props: { pair: Pair, left_runs: { Run }?, right_runs: { Run }?, shift: Shift?, on_comment: (() -> ())?, mark: (() -> string?)?, slot: { [string]: any }?, row: { [string]: any }? }): Node
	local over = ui.use_state(false)
	local dragging = ui.use_state(false)
	local p = props.pair
	local r = p.right
	local slot_props: { [any]: any } = {
		w = Inline.SLOT,
		h = M.LINE_H,
		shrink = 0,
		items = "center",
		justify = "center",
		if props.on_comment and r
			then ui.show(function()
				return over:get() or dragging:get()
			end, Inline.Add(add_props({
				label = locale.s("ds.git.comment_on_line", { n = tostring(r.new or "") }),
				on_click = props.on_comment,
			}, props.slot, dragging) :: any))
			else nil,
	}
	local slot = ui.div(slot_props)
	local function said(l: Line?): string
		return if l then `{if l.kind == " " then " " else l.kind}{l.text}` else ""
	end
	local row: { [any]: any } = {
		class = "diff-pair",
		label = if p.left == p.right then said(r) else `{said(p.left)} │ {said(r)}`,
		w_full = true,
		h = M.LINE_H,
		items = "stretch",
		relative = true,
		on_hover = if props.on_comment
			then function(inside: boolean)
				over:set(inside)
			end
			else nil,
		half(p.left, "left", props.left_runs, props.shift, ui.div { w = Inline.SLOT, shrink = 0 }),
		ui.div { w = 1, shrink = 0, bg = "$zeron.settings.rule", aria_hidden = true },
		half(r, "right", props.right_runs, props.shift, slot),
		Git.mark_of(props.mark),
	}
	for k, v in props.row or {} do
		row[k] = v
	end
	return ui.row(row)
end)
M.SplitLine = SplitLine

return M
