-- (Linux Workbench) Find in Files: the Explorer's other mode, in the tree's
-- place. Files | Search and the search's own actions in the band; the query
-- with Aa (case), ab (whole word) and .* (regular expression) inside it, its
-- replacement under it when asked for; a folder and globs to include and
-- exclude; what was found; then the matching lines under their files, each
-- line trimmed to its match. With a replacement, a line shows what it becomes,
-- and can be replaced or skipped alone, with its file, or all at once: one
-- undo for the lot (./files_replace). The list holds only so many lines;
-- replacing takes those left out of it too. ↑ ↓ move from the field, ⏎ opens,
-- ← → fold.
local route = require("@app/screens/shell/route")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local Button = require("@ds/button")
local FileIcon = require("@ds/file_icons")
local ToggleButton = require("@ds/toggle_button")
local Segmented = require("@ds/segmented")
local Checkbox = require("@ds/checkbox")
local TextField = require("@ds/text_field")
local Badge = require("@ds/badge")
local Banner = require("@ds/banner").Banner
local Menu = require("@ds/menu")
local Pane = require("@ds/pane")
local control = require("@ds/control")
local toast = require("@ds/toast")
local StatusGlyph = require("@ds/status_glyph")
local FadeText = require("@ds/fade_text")
local api = require("@app/screens/files/api")
local S = require("./files_search")
local Replace = require("./files_replace")
local fm = require("../ui/fork_motion")

local ROW = 28
local LIMIT, PER_FILE = 300, 20
-- Bytes of a line shown before its match, when it starts further in.
local LEAD = 24
-- Files named in a message; the rest are only counted.
local NAMED = 5

local function t(key: string, args: { [string]: any }?): string
	return ui.t(`files.search.{key}`, args):get()
end

-- Where a match's line is shown from (a byte, 1-based), and whether words
-- are left out there: past its indentation, and near its first match, which
-- a narrow Explorer cut off at the row's end.
local function starts_at(text: string, ranges: { any }): (number, boolean)
	local first = #text + 1
	for _, r in ranges do
		first = math.min(first, (tonumber(r.from) or 0) + 1)
	end
	local from = math.min(#(string.match(text, "^%s*") :: string) + 1, first)
	if first > #text or first - from <= LEAD then
		return from, false
	end
	from = first - LEAD
	-- (Never inside a UTF-8 character.)
	while from < first and bit32.band(string.byte(text, from) :: number, 0xC0) == 0x80 do
		from += 1
	end
	return from, true
end

-- A match's line with what matched lit (`ranges`: 0-based bytes); with a
-- replacement, what goes struck out before what comes.
local function preview(hit: any, with: string?, keep: boolean): Node
	local text = tostring(hit.text or "")
	local spans: { [any]: any } = {
		literal = true,
		font = "$font.mono",
		text_size = "$font.size.sm",
		color = "$text.secondary",
	}
	local at, cut = starts_at(text, hit.ranges or {})
	if cut then
		table.insert(spans, ui.span { "…", literal = true, color = "$text.tertiary" })
	end
	for _, r in hit.ranges or {} do
		local from, to = (tonumber(r.from) or 0) + 1, tonumber(r.to) or 0
		if from > at then
			table.insert(spans, ui.span { string.sub(text, at, from - 1), literal = true })
		end
		if to >= from then
			local was = string.sub(text, from, to)
			if with then
				table.insert(spans, ui.span { was, literal = true, strike = true, color = "$danger", bg = "$zeron.tone.danger.wash" })
				local now = Replace.cased(was, with, keep)
				if now ~= "" then
					table.insert(spans, ui.span { now, literal = true, color = "$success", bg = "$zeron.tone.success.wash" })
				end
			else
				table.insert(spans, ui.span { was, literal = true, bg = "$zeron.editor.match", color = "$text.primary" })
			end
		end
		at = math.max(at, to + 1)
	end
	if at <= #text then
		table.insert(spans, ui.span { string.sub(text, at), literal = true })
	end
	return ui.rich(spans)
end

-- (`head`, `lead`: the pane's band, its height and the room its tree
-- toggle keeps at its start, so the field stands where the tree's filter does.)
return ui.component(function(props: { head: number?, lead: (() -> number)?, open: ((path: string, at: any) -> ())? }): Node
	local delayed = ui.debounced(S.query, 180)
	local again = ui.use_state(0)
	local collapsed = ui.use_state({} :: { [string]: boolean })
	local field = ui.ref()
	ui.effect(function()
		S.focus:get()
		ui.after(0, function()
			local el = field:peek()
			if el then
				el:focus()
				-- (Typing replaces what it opened with.)
				el:select_all()
			end
		end)
	end)
	local function target_of(): any
		local c = route.session:peek()
		return if c then { chat = c.id, space = c.project, device = c.device, root = c.cwd } else nil
	end
	-- Files just written, told to the next search: the engine's index may still
	-- have them as they were.
	local changed: { string } = {}
	-- (`every`: all its lines, past those the list holds, to replace them;
	-- `folder`: only what is in there.)
	local function ask(query: string, every: boolean, folder: string?): any
		return ui.call("files.search_content", {
			target = target_of(),
			query = query,
			limit = LIMIT,
			per_file = PER_FILE,
			options = {
				matchCase = S.match_case:get(),
				wholeWord = S.whole:get(),
				useRegex = S.regex:get(),
				include = S.include:get(),
				exclude = S.exclude:get(),
				folder = folder or S.folder:get(),
				includeIgnored = S.ignored:get(),
				every = every,
				changed = if #changed > 0 then changed else nil,
			},
		})
	end
	local result = ui.resource(function(): any
		again:get()
		local c = route.session:get()
		local q = delayed:get()
		if not c or q == "" then
			return nil
		end
		local told = changed
		local found = ask(q, false):await()
		if changed == told then
			changed = {}
		end
		return found
	end)
	-- What the last search failed with (a pattern that doesn't parse, say). The
	-- results before it stay under it until it does.
	local function failure(): string?
		local e = result.error:get()
		if S.query:get() == "" or not e or tostring(e) == "superseded" then
			return nil
		end
		return (string.gsub(tostring(e), "^bad params: ", ""))
	end
	local last: any = nil
	local function answer(): any
		if S.query:get() == "" then
			last = nil
			return nil
		end
		last = result.data:get() or last
		return last
	end
	local skipped = ui.use_state({} :: { [string]: boolean })
	-- (Skipped until something else is searched for: the same search answers
	-- again after each replacement.)
	ui.effect(function()
		local _ = { S.query:get(), S.match_case:get(), S.whole:get(), S.regex:get(), S.include:get(), S.exclude:get(), S.folder:get(), S.ignored:get(), route.session:get() } :: { any }
		skipped:set({})
	end)
	local function id_of(m: any): string
		return `{m.path}:{m.line}:{m.column}`
	end
	local function matches(): { any }
		local r = answer()
		local gone = skipped:get()
		local out = {}
		for _, m in (r and r.matches) or {} do
			if not gone[id_of(m)] then
				table.insert(out, m)
			end
		end
		return out
	end
	local function files_in(list: { any }): { string }
		local seen, out = {}, {}
		for _, m in list do
			if not seen[m.path] then
				seen[m.path] = true
				table.insert(out, m.path)
			end
		end
		return out
	end
	local function counted(list: { any }): string
		return t("found", { n = #list, files = #files_in(list) })
	end
	local function replacing(): boolean
		return S.replacing:get()
	end
	-- Files in the order their matches came, each then its lines.
	local rows = ui.computed(function(): { any }
		local hits = matches()
		local by: { [string]: { any } } = {}
		for _, m in hits do
			by[m.path] = by[m.path] or {}
			table.insert(by[m.path], m)
		end
		local shut = collapsed:get()
		local with = if replacing() then S.with:get() else nil
		local keep = S.keep_case:get()
		local out = {}
		for _, path in files_in(hits) do
			table.insert(out, { key = `f:{path}`, path = path, count = #by[path] })
			if not shut[path] then
				for _, m in by[path] do
					table.insert(out, { key = `m:{id_of(m)}`, hit = m, with = with, keep = keep })
				end
			end
		end
		return out
	end)
	local function filtered(): boolean
		return S.folder:get() ~= "" or S.include:get() ~= "" or S.exclude:get() ~= ""
	end
	local function searching(): boolean
		local r = result.data:get()
		return S.query:get() ~= "" and not failure() and (result.loading:get() or (r ~= nil and r.indexing == true) or S.query:get() ~= delayed:get())
	end
	-- The matches listed are an earlier search's while a new one runs, or fails.
	local function stale(): boolean
		return searching() or failure() ~= nil
	end
	-- (What it answers while it still indexes isn't all of it: asked again.)
	ui.effect(function()
		local r = result.data:get()
		if r and r.indexing == true then
			ui.on_cleanup(ui.after(700, function()
				again:set(again:peek() + 1)
			end))
		end
	end)
	local function status(): string
		local r = answer()
		local list = matches()
		if #list == 0 then
			return if searching() then t(if r and r.indexing then "indexing" else "searching") else ""
		end
		-- Put the qualification first so a narrow Explorer never shows a
		-- previous count as final, even before the debounced request starts.
		local count = counted(list)
		if S.query:get() ~= delayed:get() or result.loading:get() then
			return t("updating") .. " · " .. count
		elseif failure() then
			return t("previous") .. " · " .. count
		elseif r.indexing or r.truncated then
			return t("partial") .. " · " .. count
		end
		return count
	end
	local function all_collapsed(shut: boolean)
		local next = {}
		if shut then
			for _, m in matches() do
				next[m.path] = true
			end
		end
		collapsed:set(next)
	end
	local function fold(path: string, shut: boolean)
		local next = table.clone(collapsed:peek())
		next[path] = if shut then true else nil
		collapsed:set(next)
	end
	local function copy()
		local out = {}
		for _, m in matches() do
			table.insert(out, `{m.path}:{m.line}: {m.text}`)
		end
		if #out > 0 then
			ui.clipboard.write(table.concat(out, "\n"))
		end
	end
	local function open(hit: any)
		if props.open then
			props.open(hit.path, { line = hit.line, column = hit.column })
			return
		end
		local c = route.session:peek()
		if c then
			require("@app/screens/panel").open_file(c, hit.path, nil, { line = hit.line, column = hit.column })
		end
	end

	-- Replacing. A file open with unsaved edits is never written.
	local busy = ui.use_state(false)
	local function edited(path: string): boolean
		local w = S.workspace
		return w ~= nil and (w.dirty[path] == true or w.drafts:peek()[path] ~= nil)
	end
	local function names(paths: { string }): string
		local out = {}
		for i, path in paths do
			if i > NAMED then
				table.insert(out, "…")
				break
			end
			table.insert(out, string.match(path, "([^/]+)$") or path)
		end
		return table.concat(out, ", ")
	end
	local function search_again(written: { any })
		changed = table.clone(changed)
		for _, w in written do
			table.insert(changed, w.path)
		end
		again:set(again:peek() + 1)
	end
	-- (A read-only file's lines come without their text.)
	local function read_only(m: any): boolean
		return m.text == "" and #m.ranges == 0
	end
	-- Every line the search finds, not only those listed, or the `wanted` ones
	-- of them (`folder`: where those are).
	local function replace(wanted: ((any) -> boolean)?, folder: string?)
		local target = target_of()
		if busy:peek() or stale() or #matches() == 0 or not target then
			return
		end
		busy:set(true)
		local listed, gone = answer().matches, skipped:peek()
		local with, keep = S.with:peek(), S.keep_case:peek()
		local function takes(m: any): boolean
			return not gone[id_of(m)] and (wanted == nil or wanted(m))
		end
		ui.task(function()
			local ok, all = pcall(function(): any
				return ask(S.query:peek(), true, folder):await()
			end)
			local hits, locked = {}, {}
			local now: { [string]: any } = {}
			for _, m in if ok then all.matches else {} do
				now[id_of(m)] = m
				if takes(m) then
					table.insert(if read_only(m) then locked else hits, m)
				end
			end
			-- A file whose listed lines aren't as the person saw them is left alone.
			local moved: { [string]: boolean } = {}
			for _, m in listed do
				local same = now[id_of(m)]
				if not same then
					moved[m.path] = true
					if takes(m) then
						table.insert(hits, m)
					end
				elseif same.text ~= m.text and not read_only(same) then
					moved[m.path] = true
				end
			end
			local done = Replace.run(api, target, hits, with, keep, function(path: string): boolean
				return moved[path] == true or edited(path)
			end)
			busy:set(false)
			search_again(done.written)
			local left = {}
			if #locked > 0 then
				table.insert(left, `{t("replace.read_only", { files = names(files_in(locked)) })} ({counted(locked)})`)
			end
			if #done.skipped > 0 then
				local alone = {}
				for _, m in hits do
					if table.find(done.skipped, m.path) then
						table.insert(alone, m)
					end
				end
				table.insert(left, `{t("replace.skipped", { files = names(done.skipped) })} ({counted(alone)})`)
			end
			if ok and (all.truncated or all.indexing) then
				table.insert(left, `{t("limited")} {t("limited_body")}`)
			end
			local body = if #left > 0 then table.concat(left, "\n") else nil
			if #done.written == 0 then
				toast.show { title = t("replace.none"), body = body, tone = "warning" }
				return
			end
			toast.show {
				title = t("replace.done", { n = done.matches, files = #done.written }),
				body = body,
				tone = if body then "warning" else "success",
				duration = 12000,
				action = {
					label = t("replace.undo"),
					run = function()
						ui.task(function()
							local stuck = Replace.undo(api, target, done.written, edited)
							search_again(done.written)
							toast.show(if #stuck == 0
								then { title = t("replace.undone"), tone = "success" }
								else { title = t("replace.not_undone", { files = names(stuck) }), tone = "warning" })
						end)
					end,
				},
			}
		end)
	end
	local function folder_of(path: string): string?
		return (string.match(path, "^(.*)/[^/]*$"))
	end

	-- The row the keys are on, from the field.
	local at = ui.use_state("")
	local list = ui.ref()
	local function step(by: number)
		local now = rows:peek()
		local i = 0
		for n, row in now do
			if row.key == at:peek() then
				i = n
			end
		end
		i = math.clamp(i + by, 1, math.max(1, #now))
		if now[i] then
			at:set(now[i].key)
			local el = list:peek()
			if el then
				el:scroll_to_row(i, { align = "nearest" })
			end
		end
	end
	local function current(): any
		for _, row in rows:peek() do
			if row.key == at:peek() then
				return row
			end
		end
		return nil
	end
	local function act(row: any)
		if row.path then
			fold(row.path, not collapsed:peek()[row.path])
		else
			open(row.hit)
		end
	end
	local function enter()
		local row = current()
		if not row then
			step(1)
			row = current()
			if row and row.path then
				step(1)
				row = current()
			end
		end
		if row then
			act(row)
		end
	end
	-- The lines listed answer earlier words: Enter waits for these words' own,
	-- and is forgotten once they change.
	local waiting: string? = nil
	local function earlier(): boolean
		return S.query:get() ~= "" and (S.query:get() ~= delayed:get() or result.loading:get())
	end
	ui.effect(function()
		local ready = not earlier()
		if waiting ~= nil and waiting ~= S.query:get() then
			waiting = nil
		elseif waiting ~= nil and ready then
			waiting = nil
			if not failure() then
				ui.after(0, enter)
			end
		end
	end)
	local function keys(e: any): boolean?
		local row = current()
		if e.key == "ArrowDown" or e.key == "ArrowUp" then
			step(if e.key == "ArrowDown" then 1 else -1)
			return true
		elseif e.key == "Enter" and e.alt and (e.cmd or e.ctrl) then
			if replacing() then
				replace()
			end
			return true
		elseif e.key == "Enter" then
			if earlier() then
				waiting = S.query:peek()
			else
				enter()
			end
			return true
		elseif row and (e.key == "ArrowLeft" or e.key == "ArrowRight") and at:peek() ~= "" then
			local path = row.path or row.hit.path
			fold(path, e.key == "ArrowLeft")
			if e.key == "ArrowLeft" then
				at:set(`f:{path}`)
			end
			return true
		elseif e.key == "Escape" then
			if S.query:peek() ~= "" then
				S.query:set("")
			else
				S.mode:set("files")
			end
			return true
		end
		return nil
	end
	ui.effect(function()
		S.query:get()
		at:set("")
	end)

	local function option(on: any, text: string, key: string): Node
		return ToggleButton { on = on, text = text, label = ui.t(`files.search.{key}`), size = "sm", w = 20, h = 20 }
	end
	local focused = ui.use_state(false)
	-- (The query's field holds its options, so it is drawn here.)
	local query_field = ui.row {
		grow = 1,
		min_w = 0,
		h = "$zeron.size.button",
		pl = "$space.2",
		pr = ui.raw(3, "a 20 option as far from the end as from the field's edges"),
		gap = "$zeron.space.hair",
		items = "center",
		rounded = "$radius.md",
		bg = "$zeron.field.bg",
		border = 1,
		border_color = function(): string
			return if failure() then "$zeron.field.edge_error" elseif focused:get() then "$zeron.field.edge_focus" else "$zeron.field.edge"
		end,
		color = "$text.tertiary",
		Icon { name = "search", size = 16 },
		ui.input {
			ref = field,
			value = S.query,
			label = ui.t("files.search.query"),
			placeholder = ui.t("files.search.query"),
			placeholder_color = "$zeron.field.placeholder",
			grow = 1,
			min_w = 0,
			h_full = true,
			px = "$space.1",
			py = 0,
			bg = "#00000000",
			border = 0,
			font = "$font.mono",
			text_size = "$font.size.sm",
			color = "$text.primary",
			focus = { border = 0, outline = 0 },
			on_focus = function()
				focused:set(true)
			end,
			on_blur = function()
				focused:set(false)
			end,
			on_key = keys,
		},
		option(S.match_case, "Aa", "match_case"),
		option(S.whole, "ab", "whole_word"),
		option(S.regex, ".*", "regex"),
	}
	local function filter_field(key: string, value: any, placeholder: any): Node
		local label = ui.t(`files.search.{key}`)
		return ui.row {
			w_full = true,
			gap = "$space.2",
			items = "center",
			ui.text { label, w = 56, shrink = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			TextField { value = value, name = label, placeholder = placeholder, size = "sm", grow = 1 },
		}
	end
	local menu_open = ui.use_state(false)
	local more = IconButton {
		icon = "more-horizontal",
		label = ui.t("common.more"),
		size = "md",
		tone = "quiet",
		tooltip = false,
		lit = menu_open,
		on_click = function()
			menu_open:toggle()
		end,
	}
	local function choice(icon: any, key: string, run: () -> ()): Node
		return Menu.Row {
			icon = icon,
			label = ui.t(`files.search.{key}`),
			on_click = function()
				menu_open:set(false)
				run()
			end,
		}
	end
	local function found(): boolean
		return #matches() > 0
	end
	local mode = ui.use_state("search")
	ui.effect(function()
		if mode:get() == "files" then
			S.mode:set("files")
		end
	end)

	local function result_row(row: any): Node
		local function lit(): boolean
			return at:get() == row.key
		end
		local over = ui.use_state(false)
		local base: { [any]: any } = {
			w_full = true,
			h = ROW,
			px = "$space.2",
			gap = "$space.2",
			items = "center",
			justify = "start",
			rounded = "$radius.md",
			bg = function(): string
				return if lit() then "$zeron.selected.flat.bg" else "#00000000"
			end,
			hover = { bg = "$hover" },
			focus = control.ring,
			on_click = function()
				at:set(row.key)
				act(row)
			end,
		}
		local node: Node
		local tools: { Node } = {}
		if row.path then
			local path = row.path
			local name = string.match(path, "([^/]+)$") or path
			base.class = "code-search-file"
			base.label = path
			base.expanded = function(): boolean
				return not collapsed:get()[path]
			end
			table.insert(base, ui.div {
				shrink = 0,
				color = "$text.tertiary",
				rotate = if collapsed:peek()[path] then 0 else 90,
				Icon { name = "alt-arrow-right", size = 12 },
			})
			table.insert(base, FileIcon { name = name, size = 16 })
			table.insert(base, ui.text { name, literal = true, shrink = 0, text_size = "$font.size.md", color = "$text.primary" })
			table.insert(base, FadeText { string.match(path, "^(.*)/[^/]*$") or "", grow = 1, min_w = 0, font = "$font.mono", text_size = "$font.size.sm", color = "$text.tertiary" })
			table.insert(base, Badge.Count { n = row.count })
			tools = {
				IconButton { icon = "pen", label = ui.t("files.search.replace.file"), size = "sm", tone = "quiet", disabled = stale, on_click = function()
					replace(function(m: any): boolean
						return m.path == path
					end, folder_of(path))
				end },
			}
		else
			local hit = row.hit
			base.class = "code-search-match"
			base.label = `{hit.path}:{hit.line} {hit.text or ""}`
			table.insert(base, ui.text { tostring(hit.line), w = 28, shrink = 0, align = "right", font = "$font.mono", text_size = "$font.size.sm", color = "$text.tertiary", tabular = true })
			table.insert(base, ui.row { grow = 1, min_w = 0, overflow = "hidden", fade_x = { 0, 12 }, preview(hit, row.with, row.keep) })
			tools = {
				IconButton { icon = "pen", label = ui.t("files.search.replace.this"), size = "sm", tone = "quiet", disabled = stale, on_click = function()
					replace(function(m: any): boolean
						return id_of(m) == id_of(hit)
					end, folder_of(hit.path))
				end },
				IconButton { icon = "close", label = ui.t("files.search.replace.skip"), size = "sm", tone = "quiet", on_click = function()
					local next = table.clone(skipped:peek())
					next[id_of(hit)] = true
					skipped:set(next)
				end },
			}
		end
		node = ui.button(base)
		if row.with == nil and not (row.path and S.replacing:peek()) then
			return ui.div { w_full = true, h = ROW, px = "$space.1", node }
		end
		return ui.div {
			w_full = true,
			h = ROW,
			px = "$space.1",
			relative = true,
			on_hover = function(inside: boolean)
				over:set(inside)
			end,
			node,
			ui.show(function(): boolean
				return over:get() or lit()
			end, ui.row {
				absolute = true,
				right = 8,
				top = 2,
				bottom = 2,
				items = "center",
				rounded = "$radius.md",
				bg = "$surface.raised",
				table.unpack(tools),
			}),
		}
	end

	return ui.column {
		id = "fork-code-search",
		w_full = true,
		on_key = function(e: any): boolean?
			if string.lower(e.key) == "f" and e.alt and (e.cmd or e.ctrl) then
				S.replacing:set(not S.replacing:peek())
				return true
			end
			return nil
		end,
		h_full = true,
		min_h = 0,
		ui.row {
			w_full = true,
			shrink = 0,
			h = if props.head then ui.raw(props.head, "the pane's band") else "$zeron.size.bar",
			pl = function(): any
				return ui.raw(math.max(8, if props.lead then props.lead() else 0), "past the pane's tree toggle")
			end,
			pr = "$zeron.space.tight",
			gap = "$zeron.space.hair",
			items = "center",
			border_sides = { 0, 0, 1, 0 },
			border_color = "$border",
			Segmented {
				value = mode,
				label = ui.t("files.search.mode"),
				options = { { value = "files", label = ui.t("files.search.files") }, { value = "search", label = ui.t("files.search.title") } },
			},
			ui.div { grow = 1 },
			IconButton {
				icon = "tuning",
				label = ui.t("files.search.filters"),
				size = "md",
				tone = "quiet",
				lit = function(): boolean
					return S.filters_open:get() or S.ignored:get() or filtered()
				end,
				on_click = function()
					S.filters_open:set(not S.filters_open:peek())
				end,
			},
			IconButton { icon = "collapse-arrows", label = ui.t("files.search.collapse"), size = "md", tone = "quiet", on_click = function()
				all_collapsed(true)
			end },
			ui.menu(Menu.panel {
				open = menu_open,
				anchor = more,
				placement = { side = "bottom", align = "end", offset = 4 },
				w = "$zeron.menu.width",
				Menu.Group {
					choice("refresh", "refresh", function()
						again:set(again:peek() + 1)
					end),
					choice("expand-arrows", "expand", function()
						all_collapsed(false)
					end),
					choice("copy", "copy", copy),
					choice("close", "clear", function()
						S.query:set("")
					end),
				},
			}),
		},
		ui.column {
			w_full = true,
			shrink = 0,
			px = "$space.2",
			pt = "$space.2",
			gap = "$space.1",
			ui.row {
				w_full = true,
				gap = "$space.1",
				items = "center",
				IconButton {
					icon = function(): any
						return if replacing() then "alt-arrow-down" else "alt-arrow-right"
					end,
					label = ui.t("files.search.replace.toggle"),
					tooltip = ui.t("files.search.replace.toggle"),
					keys = "cmd+alt+f",
					size = "sm",
					tone = "quiet",
					on_click = function()
						S.replacing:set(not S.replacing:peek())
					end,
				},
				query_field,
			},
			ui.show(replacing, ui.row {
				w_full = true,
				pl = ui.raw(28, "under the query's field"),
				TextField {
					value = S.with,
					name = ui.t("files.search.replace.with"),
					placeholder = ui.t("files.search.replace.with"),
					grow = 1,
					trailing = option(S.keep_case, "AB", "replace.keep_case"),
					on_key = function(e: any): boolean?
						if e.key == "Enter" and e.alt and (e.cmd or e.ctrl) then
							replace()
							return true
						end
						return nil
					end,
				},
			}),
			ui.show(function(): boolean
				return failure() ~= nil
			end, ui.text {
				function(): string
					return failure() or ""
				end,
				id = "fork-code-search-error",
				literal = true,
				wrap = true,
				w_full = true,
				pl = ui.raw(28, "under the query's field"),
				font = "$font.mono",
				text_size = "$font.size.sm",
				line_height = "$font.line.sm",
				color = "$danger",
			}),
			fm.show(S.filters_open, ui.column {
				id = "fork-code-search-filters",
				w_full = true,
				shrink = 0,
				pl = ui.raw(28, "under the query's field"),
				gap = "$space.1",
				filter_field("folder", S.folder, ui.t("files.search.folder_hint")),
				filter_field("include", S.include, "src/**, *.rs"),
				filter_field("exclude", S.exclude, "tests/**"),
				ui.div { pl = ui.raw(64, "under the filters' fields"), py = "$space.1", Checkbox { value = S.ignored, label = ui.t("files.search.ignored") } },
			}),
		},
		ui.show(function(): boolean
			return S.query:get() ~= "" and status() ~= ""
		end, ui.row {
			w_full = true,
			shrink = 0,
			h = "$zeron.size.bar",
			pl = "$space.3",
			pr = "$space.2",
			gap = "$space.2",
			items = "center",
			ui.show(function(): boolean
				return searching() and not found()
			end, StatusGlyph { kind = "working" }),
			ui.text { status, literal = true, grow = 1, min_w = 0, text_size = "$font.size.sm", color = "$text.tertiary", truncate = true, tabular = true },
			ui.show(function(): boolean
				return replacing() and found()
			end, Button {
				function(): string
					return t(if S.with:get() == "" then "replace.delete_all" else "replace.all")
				end,
				size = "sm",
				keys = "alt+cmd+enter",
				busy = busy,
				disabled = stale,
				on_click = function()
					replace()
				end,
			}),
		}),
		ui.show(function(): boolean
			local r = answer()
			return r ~= nil and r.truncated == true
		end, Banner {
			edge = true,
			tone = "warning",
			title = ui.t("files.search.limited"),
			body = ui.t("files.search.limited_body"),
		}),
		ui.show(found, ui.list {
			id = "fork-code-search-results",
			ref = list,
			w_full = true,
			grow = 1,
			h = 0,
			height = ROW,
			data = rows,
			key = "key",
			scrollbar = true,
			row = function(row: any, _index: any): Node
				return result_row(row)
			end,
		}),
		ui.show(function(): boolean
			return not found() and not searching() and failure() == nil
		end, ui.presence(function(): string
			return if not route.session:get() then "closed" elseif S.query:get() == "" then "idle" else `none:{S.query:get()}`
		end, function(kind: string): Node
			local where = {}
			for _, v in { S.folder:peek(), S.include:peek() } do
				if v ~= "" then
					table.insert(where, v)
				end
			end
			return Pane.State(if kind == "closed"
				then { icon = "search", title = t("closed"), text = t("closed_body") }
				elseif kind == "idle" then { icon = "search", title = t("idle"), text = t("idle_body") }
				else {
					icon = "search",
					title = t("none", { q = S.query:peek() }),
					text = if #where > 0
						then t("none_in", { where = table.concat(where, " · ") })
						elseif not S.ignored:peek() then t("none_ignored")
						else nil,
				})
		end)),
	}
end)
