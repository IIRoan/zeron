--!strict
-- (PR Review: a copy of the GitHub plugin's viewer.luau, three-way merged
-- with upstream's (plugins-fork/upstream-copies.txt). Its additions, each
-- marked "PR Review": `props.review`, the page's and the panel's hooks (ask
-- the chat that wrote the code, its header's controls); GitHub's Viewed box
-- on each file and how many are viewed; a comment on a range of lines; Ask
-- beside Comment under a line; and at the window's width the files' list
-- beside every file's diff in one scroll, as GitHub's Files changed is.)
-- A pull request in a chat's panel (the `github-pr` tab), and beside the
-- board's list: the gallery's review (demos/example_git_review), drawn from
-- Zeron's design system as it is lent to plugins (`@ds`, the running app's,
-- so it follows the template in use), with what GitHub says of it. Its
-- behaviour is Zeron's viewer's (crates/ui/src/pull_request_detail.rs).
--
-- Its header: its state and number, its title, who opened it and when,
-- from which branch into which, how much it changes; a way to it on GitHub
-- and to ask again. Then the app's three tabs:
--   - Summary, where to act: its checks folded to a line (first, when one
--     failed), its description, the verdicts so far and a comment;
--   - Code, the change: its files and their diffs, a + on any line to
--     comment there (as you: "github.write"), each line's threads under
--     it, to reply to and resolve;
--   - Activity, what was said and decided, in order, and a comment.
--
-- Two widths, as the gallery's: a side pane's (under 640, its header
-- stacked, its tabs' badges under them, a file opening its diff in place)
-- and the window's; past 880 the Code tab's list stands beside the diff.

local git = require("@ds/git")
local Changes = require("@ds/git_changes")
local Badge = require("@ds/badge")
local Button = require("@ds/button")
local IconButton = require("@ds/icon_button").IconButton
local Markdown = require("@ds/markdown")
local Html = require("./html")
local Lightbox = require("@ds/lightbox")
local Links = require("@ds/links")
local MenuAt = require("@ds/menu_at")
local Inline = require("@ds/inline_block")
local comment = require("@ds/comment")
local Settings = require("@ds/settings")
local Notice = require("./fork_notice")
local FadeText = require("@ds/fade_text")
local TextArea = require("@ds/text_area")
local Tooltip = require("@ds/tooltip")
local RadioGroup = require("@ds/radio")
local Switch = require("@ds/switch")
local ProgressRing = require("@ds/progress").ProgressRing
local Menu = require("@ds/menu")
local Glass = require("@ds/glass")
local people = require("@ds/people")
local progress = require("@ds/progress")
local EmptyState = require("@ds/empty_state")
local Icon = require("@ds/icon")
local StatusGlyph = require("@ds/status_glyph")
local control = require("@ds/control")
local Checkbox = require("@ds/checkbox")
local Kbd = require("@ds/kbd")
local material = require("@ds/material")

export type Detail = {
	title: string,
	body: string,
	url: string,
	number: number,
	author: { login: string? }?,
	baseRefName: string?,
	headRefName: string?,
	state: string?,
	isDraft: boolean?,
	createdAt: string?,
	reviewDecision: string?,
	additions: number?,
	deletions: number?,
	ci: { state: string?, totalCount: number? }?,
	statusCheckRollup: { Check }?,
	files: { { path: string, additions: number?, deletions: number?, status: string?, viewed: boolean? } }?,
	headRefOid: string?,
	baseRefOid: string?,
	comments: { Comment }?,
	reviews: { Comment }?,
	reviewThreads: { Thread }?,
	-- Who you are on GitHub (the engine's `viewer`).
	viewerLogin: string?,
	-- Whether and how it can go in (pulls.luau's merge fields).
	id: string?,
	mergeable: string?,
	mergeStateStatus: string?,
	merged: boolean?,
	mergedAt: string?,
	mergedBy: { login: string? }?,
	closedAt: string?,
	isCrossRepository: boolean?,
	viewerDidAuthor: boolean?,
	commitCount: number?,
	repo: { squash: boolean?, merge: boolean?, rebase: boolean?, deleteOnMerge: boolean?, permission: string? }?,
}
export type Comment = { id: string?, author: { login: string? }?, body: string?, state: string?, createdAt: string?, submittedAt: string?, url: string?, replyTo: any?, viewerDidAuthor: boolean? }
export type Thread = { id: string, path: string, line: number?, originalLine: number?, diffSide: string?, isResolved: boolean?, isOutdated: boolean?, comments: { Comment } }
export type Check = { name: string?, context: string?, status: string?, conclusion: string?, state: string?, detailsUrl: string?, targetUrl: string? }

-- A file's diff shows at most this many lines (and says so past them).
local MAX_LINES = 2000
-- Under this width the header stacks, the gutters tighten and a file opens
-- its diff in place (the gallery's side-pane layout); past the second, the
-- Code tab's list stands beside the diff (its window layout).
local NARROW, SPLIT = 640, 880

-- The plugin's words (the SDK's `s` and `t`, locales/en.json), set as the
-- viewer is made: every line here says them through it.
local T: any = nil

-- What went wrong, from a promise's rejection.
local function reason(err: any): string
	return if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
end

-- A time as GitHub gives it (`2026-11-01T10:00:00Z`), in seconds since
-- the epoch (nil if it can't be read).
local UTC_OFFSET = os.time() - os.time(os.date("!*t") :: any)
local function epoch(iso: string?): number?
	local y, mo, d, h, mi, se = string.match(iso or "", "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return nil
	end
	local t = os.time({ year = tonumber(y) :: number, month = tonumber(mo) :: number, day = tonumber(d) :: number, hour = tonumber(h) :: number, min = tonumber(mi) :: number, sec = tonumber(se) :: number })
	return t + UTC_OFFSET
end

-- How long ago, in words, for a line that is text ("12 minutes ago").
local function ago(at: number?): string
	if not at then
		return ""
	end
	local s = math.max(0, os.time() - at)
	if s < 60 then
		return T.s("time.just_now")
	elseif s < 3600 then
		return T.s("time.minutes", { n = s // 60 })
	elseif s < 86400 then
		return T.s("time.hours", { n = s // 3600 })
	end
	return T.s("time.days", { n = s // 86400 })
end

-- Someone's GitHub picture (set up with the plugin).
local face_of: ((login: string) -> () -> string?)? = nil

-- Someone on GitHub, as the design system's people are: their picture once
-- it's here, their gradient until then.
local function who(author: { login: string?, avatarUrl: string? }?): people.Who
	local login = (author and author.login) or T.s("people.someone")
	local own = author and type(author.avatarUrl) == "string" and string.match(author.avatarUrl, "^https://avatars%.githubusercontent%.com/") and author.avatarUrl or nil
	local src = if own
		then function(): string?
			return own
		end
		elseif face_of and author and author.login then face_of(login)
		else nil
	return { id = login, name = login, src = src }
end

-- Its state as the badge says it: GitHub's, a draft its own.
local function state_of(d: Detail): string
	local s = string.lower(d.state or "open")
	if d.isDraft and s == "open" then
		return "draft"
	end
	return if s == "merged" or s == "closed" then s else "open"
end

-- Where its review stands (GitHub's decision): approved, changes asked
-- for, or waiting.
local function review_of(d: Detail): string
	local r = string.lower((string.gsub(d.reviewDecision or "", "_", "")))
	return if r == "approved" then "approved" elseif r == "changesrequested" then "changes" else "pending"
end

-- A check's status, as GitHub gives it: its conclusion, else its state,
-- else its status (pull_request_detail.rs's `check_status`).
local function check_status(c: Check): string
	for _, v in { c.conclusion, c.state, c.status } do
		if v and v ~= "" then
			return string.upper(v)
		end
	end
	return ""
end

local function humanize(raw: string): string
	local text = string.lower((string.gsub(raw, "_", " ")))
	if text == "" then
		return T.s("checks.not_reported")
	end
	return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

-- What a status says and how it stands, as Zeron's viewer has them
-- (`status_style`): passing, failing, running, or anything else.
local function style(raw: string): (string, string)
	local key = string.gsub(string.upper(raw), " ", "_")
	if key == "SUCCESS" then
		return T.s("checks.passed"), "passing"
	elseif key == "FAILURE" or key == "ERROR" or key == "TIMED_OUT" or key == "ACTION_REQUIRED" then
		return humanize(raw), "failing"
	elseif key == "IN_PROGRESS" or key == "PENDING" or key == "QUEUED" or key == "WAITING" then
		return humanize(raw), "running"
	end
	return humanize(raw), "other"
end

-- Its checks, as the design system's: each its name, how it stands, and a
-- way to its page on GitHub, where it has one.
local function checks_of(zeron: any, d: Detail): { git.Check }
	local out: { git.Check } = {}
	for _, c in d.statusCheckRollup or {} do
		local label, kind = style(check_status(c))
		local link = if c.detailsUrl and c.detailsUrl ~= "" then c.detailsUrl else c.targetUrl
		local name = if c.name and c.name ~= "" then c.name elseif c.context and c.context ~= "" then c.context else T.s("checks.check")
		table.insert(out, {
			name = name,
			state = kind,
			detail = label,
			link = if link and link ~= "" then (if kind == "failing" then T.s("checks.see_failed") else T.s("checks.details")) else "",
			on_open = if link and link ~= ""
				then function()
					zeron.open_url(link)
				end
				else nil,
		})
	end
	return out
end

-- The size each `<img>` asked for (its width and height, in points), by
-- its address, as GitHub sets it, for a picture markdown draws.
local asked_size: { [string]: { w: number?, h: number? } } = {}
local function note_size(img: Html.Image)
	if img.w or img.h then
		asked_size[img.src] = { w = img.w, h = img.h }
	end
end

local function is_svg(src: string): boolean
	local lower = string.lower(src)
	return string.match(lower, "%.svg$") ~= nil or string.match(lower, "%.svg[?#]") ~= nil
end

-- How large a picture shows: as its `<img>` asked; an SVG that didn't ask
-- (a bot's "View in …" button) a badge's height, as GitHub draws it at its
-- own; anything else its own size.
local BADGE_H = 28
local function picture_size(src: string): (number?, number?)
	local a = asked_size[src]
	if a then
		return a.w, a.h
	end
	if is_svg(src) then
		return nil, BADGE_H
	end
	return nil, nil
end

-- A picture in GitHub's words, from the web ("network"); anything else stays
-- its alt text.
local function picture(src: string): string?
	return if string.match(src, "^https://") then src else nil
end

-- One of a line of pictures (a bot's buttons): the source for the theme
-- (a `<picture>`'s dark or light), at the size it asked for (or a badge's
-- height for an SVG that didn't, else its own), never past the column; a
-- link opens where links go.
local LinePicture = ui.component(function(props: { img: Html.Image }): Node
	local img = props.img
	local natural = ui.use_state({ w = 0, h = 0 })
	local function src(): string
		local dark = string.find(ui.theme.kind(), "dark", 1, true) ~= nil
		local chosen = (if dark then img.dark else img.light) or img.src
		return picture(chosen) or ""
	end
	local function size(): (number, number)
		local n = natural:get()
		local aspect = if n.h > 0 then n.w / n.h else 0
		if img.w and img.h then
			return img.w, img.h
		elseif img.w then
			return img.w, if aspect > 0 then img.w / aspect else 0
		elseif img.h then
			return img.h * aspect, img.h
		elseif is_svg(img.src) then
			return BADGE_H * aspect, BADGE_H
		end
		return n.w, n.h
	end
	-- (A web picture that didn't come is asked for again by zgx while it
	-- shows.)
	local link = img.href
	return ui.div {
		class = "github-line-picture",
		relative = true,
		shrink = 1,
		min_w = 0,
		max_w = "100%",
		-- (Its own size, as it loads: `on_load` on a point-sized stand-in,
		-- so nothing is decoded at full size to measure it.)
		ui.image {
			src = src,
			aria_hidden = true,
			absolute = true,
			left = 0,
			top = 0,
			w = 1,
			h = 1,
			opacity = 0,
			pointer_events = "none",
			on_load = function(s: { w: number, h: number })
				if s.w > 0 and s.h > 0 and (s.w ~= natural:peek().w or s.h ~= natural:peek().h) then
					natural:set({ w = s.w, h = s.h })
				end
			end,
		},
		ui.div {
			w = function(): number
				local w = size()
				return w
			end,
			h = function(): number
				local _, h = size()
				return h
			end,
			max_w = "100%",
			cursor = if link then "pointer" else "zoom_in",
			role = if link then "link" else "button",
			label = if link then (if img.alt ~= "" then img.alt else nil) else T.s("viewer.pictures.view", { name = if img.alt ~= "" then img.alt else T.s("viewer.pictures.image") }),
			focusable = true,
			-- A link opens where links go; a picture alone opens in the
			-- lightbox, whole.
			on_click = function()
				if link then
					Links.open(link)
					return
				end
				local n = natural:peek()
				local shown = src()
				Lightbox.open({ { src = shown, name = if img.alt ~= "" then img.alt else "image", w = n.w, h = n.h } }, 1, `github:{shown}`)
			end,
			ui.image { src = src, aria_hidden = true, w_full = true, h_full = true, fit = "contain" },
		},
	}
end)

-- A `<details>` block: its summary on a line that opens and closes it (a
-- chevron turning at its start), folded as GitHub folds it unless it stands
-- `open`. What it holds is built as it opens, not before: a bot's folded
-- commit lists and release notes (hundreds of lines and links) cost
-- nothing while folded, which is most of the time.
-- Where a long text is windowed (ds/markdown's `window`): the page's scroll
-- and its offset, so only the blocks near the view are built and laid out
-- (a description of pages, with tables, costs what shows of it).
export type Window = { key: string, view: any, offset: State<number> }
local segments: (list: { Html.Segment }, window: Window?) -> { Node }
local Details = ui.component(function(props: { seg: Html.Segment }): Node
	local seg = props.seg
	local open = ui.use_state(seg.open == true)
	local summary = if seg.summary and seg.summary ~= "" then seg.summary else T.s("viewer.details")
	local bold = if string.find(summary, "**", 1, true) then summary else `**{summary}**`
	local plain = string.gsub(summary, "[%*`_%[%]]", "")
	return ui.column {
		class = "github-details",
		w_full = true,
		min_w = 0,
		gap = "$space.2",
		ui.row {
			w_full = true,
			gap = "$space.1",
			items = "center",
			cursor = "pointer",
			role = "button",
			label = function(): string
				return T.s(if open:get() then "viewer.pictures.hide" else "viewer.pictures.show", { name = plain })
			end,
			expanded = open,
			focusable = true,
			rounded = "$radius.md",
			hover = { bg = "$hover" },
			on_click = function()
				open:set(not open:peek())
			end,
			on_key = function(e: KeyEvent): boolean?
				if (e.key == "Enter" or e.key == " " or e.key == "Space") and not (e.cmd or e.ctrl or e.alt) then
					open:set(not open:peek())
					return true
				end
				return nil
			end,
			-- (Pointing along the line folded, down open: the design
			-- system's, never left rotated, so no layer of its own.)
			ui.div {
				w = 16,
				h = 16,
				shrink = 0,
				items = "center",
				justify = "center",
				git.chevron(function(): number
					return if open:get() then 0 else -90
				end, 14),
			},
			ui.column { grow = 1, min_w = 0, Markdown { text = bold, image = picture, image_size = picture_size } },
		},
		ui.presence(function(): string?
			return if open:get() then "open" else nil
		end, function(): Node
			return ui.column {
				w_full = true,
				min_w = 0,
				gap = "$space.3",
				-- (In from the chevron, under the summary's words.)
				pl = ui.raw(20, "the chevron's box and its gap"),
				table.unpack(segments(seg.body or {})),
			}
		end, { w_full = true, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 } }),
	}
end)

-- Markdown as GitHub's words are, pictures and all, set at the size the
-- gallery sets a comment's words: a thread's comment (`md`, ds/comment's) or
-- an activity's note (`sm`, ds/git's). GitHub's HTML read first (html.luau):
-- a line of pictures side by side, a `<sub>` line a step smaller, a
-- `<details>` its summary in bold over what it holds.
function segments(list: { Html.Segment }, window: Window?): { Node }
	local out: { Node } = {}
	for i, seg in list do
		local w = if window then { key = `{window.key}:{i}`, view = window.view, offset = window.offset } else nil
		-- (Windowed, the words are given as a function: ds/markdown windows
		-- only a text that is one, as a transcript's reply is; a plain
		-- string is built whole whatever `window` says.)
		local words = seg.text or ""
		local text: any = if w then function(): string
			return words
		end else words
		if seg.kind == "md" then
			table.insert(out, Markdown { text = text, image = picture, image_size = picture_size, window = w })
		elseif seg.kind == "small" then
			table.insert(out, Markdown { text = text, small = true, image = picture, image_size = picture_size, window = w })
		elseif seg.kind == "images" then
			local row: { Node } = {}
			for _, img in seg.items or {} do
				table.insert(row, LinePicture { img = img })
			end
			table.insert(out, ui.row { class = "github-pictures", w_full = true, flex_wrap = true, gap = "$space.1", items = "center", table.unpack(row) })
		elseif seg.kind == "details" then
			table.insert(out, Details { seg = seg })
		end
	end
	return out
end

-- What GitHub's words were read as, kept by the words: a page built again
-- (its width's layout changing, the pull request read again) reads them
-- once. (A few texts at a time: the pull request's and its comments'.)
local parsed: { [string]: { Html.Segment } } = {}
local parsed_n = 0
local function read(text: string): { Html.Segment }
	local found = parsed[text]
	if found then
		return found
	end
	if parsed_n >= 64 then
		parsed, parsed_n = {}, 0
	end
	local segs = Html.segments(text, note_size)
	parsed[text] = segs
	parsed_n += 1
	return segs
end

local function prose(text: string, size: ("md" | "sm")?, window: Window?): Node
	return ui.column {
		w_full = true,
		min_w = 0,
		gap = "$space.3",
		theme = if size
			then { zeron = { prose = { size = `\{font.size.{size}\}`, line = `\{font.line.{size}\}` } } }
			else nil,
		table.unpack(segments(read(text), window)),
	}
end

-- The box to comment on the pull request as you, and its button: under the
-- verdicts (Summary), and at the foot of what was said (Activity). Sent, it
-- empties at once and the comment stands in Activity (`send` puts it there);
-- if GitHub says no, the words come back with why.
local CommentBox = ui.component(function(props: {
	send: (body: string, failed: (why: string) -> ()) -> (),
	anchor: string?,
	-- A review's verdict too (the Summary's box, a pull request still open
	-- and not yours): "APPROVE" or "REQUEST_CHANGES" with the note, then
	-- `failed` with why if GitHub says no. `busy`: the verdict on its way.
	verdict: ((event: string, body: string, failed: (why: string) -> ()) -> ())?,
	busy: (() -> string?)?,
	narrow: boolean?,
}): Node
	local draft = ui.use_state("")
	local said = ui.use_state(nil :: string?)
	local function fail_with(body: string): (why: string) -> ()
		return function(why: string)
			draft:set(body)
			said:set(why)
		end
	end
	local function send()
		local body = draft:peek()
		if string.match(body, "%S") == nil then
			return
		end
		draft:set("")
		said:set(nil)
		props.send(body, fail_with(body))
	end
	local function empty(): boolean
		return string.match(draft:get(), "%S") == nil
	end
	local function busy(): string?
		return if props.busy then props.busy() else nil
	end
	local narrow = props.narrow == true
	local reviewing = props.verdict ~= nil
	-- (GitHub's no, beside what was pressed; the words are back in the box.)
	local function problem(ml: number?): Node
		return Notice {
			ml = ml,
			items = function(): { Notice.Item }
				local why = said:get()
				return if why
					then { {
						title = T.s("viewer.code.send_failed"),
						body = why,
						dismiss = function()
							said:set(nil)
						end,
					} }
					else {}
			end,
			eager = true,
		}
	end
	local comment = Button {
		T.t("viewer.comment"),
		tone = if reviewing then "ghost" else nil,
		w_full = narrow and reviewing,
		disabled = empty,
		on_click = send,
	}
	local buttons: { Node } = { comment }
	if reviewing then
		local function verdict(event: string)
			return function()
				local body = draft:peek()
				draft:set("")
				said:set(nil);
				(props.verdict :: any)(event, body, fail_with(body))
			end
		end
		-- (Asking for changes needs words; an approval doesn't.)
		local changes = Button {
			function(): string
				return if busy() == "REQUEST_CHANGES" then T.s("viewer.requesting_changes") else T.s("viewer.request_changes")
			end,
			tone = "secondary",
			w_full = narrow,
			disabled = function(): boolean
				return busy() ~= nil or empty()
			end,
			on_click = verdict("REQUEST_CHANGES"),
		}
		local approve = Button {
			function(): string
				return if busy() == "APPROVE" then T.s("viewer.approving") else T.s("viewer.approve")
			end,
			w_full = narrow,
			disabled = function(): boolean
				return busy() ~= nil
			end,
			on_click = verdict("APPROVE"),
			Icon { name = "check", size = 16 },
		}
		-- (Narrow, the three stack, the way on first: the gallery's.)
		buttons = if narrow then { ui.row { w_full = true, items = "center", ui.div { grow = 1, min_w = 0, approve }, problem(8) }, changes, comment } else { comment, changes, approve }
	end
	return ui.column {
		id = props.anchor,
		class = "github-comment-box",
		w_full = true,
		gap = "$space.3",
		TextArea { value = draft, placeholder = T.s(if reviewing then "viewer.leave_review" else "viewer.leave_comment"), name = T.s("viewer.comment"), rows = 3, max_rows = 8, w_full = true, on_submit = send },
		if narrow and reviewing
			then ui.column { w_full = true, gap = "$space.2", table.unpack(buttons) }
			else ui.row { w_full = true, gap = "$space.2", items = "center", ui.div { grow = 1 }, problem(), table.unpack(buttons) },
	}
end)

-- A review thread under its line: the design system's band, the thread's
-- comments in it (each a way to it on GitHub), whether it is resolved, a
-- reply at its foot. Resolving and replying ask GitHub, then the pull
-- request again.
-- A comment's words, or, yours, being edited (a box and Save) or about to
-- go (Delete, said once more): which, as `editing` and `confirming` say.
local CommentBody = ui.component(function(props: {
	id: string,
	body: string,
	editing: State<string>,
	confirming: State<string>,
	draft: State<string>,
	save: (text: string) -> (),
	remove: () -> (),
}): Node
	local function cancel()
		props.editing:set("")
		props.confirming:set("")
	end
	local function save()
		local text = props.draft:peek()
		if string.match(text, "%S") == nil then
			return
		end
		props.editing:set("")
		if text ~= props.body then
			props.save(text)
		end
	end
	return ui.presence(function(): string
		if props.editing:get() == props.id then
			return "edit"
		end
		return if props.confirming:get() == props.id then "confirm" else "read"
	end, function(key: string): Node
		if key == "edit" then
			return ui.column {
				w_full = true,
				gap = "$space.2",
				TextArea { value = props.draft, name = T.s("viewer.edit_comment"), rows = 3, max_rows = 12, w_full = true, autofocus = true, on_submit = save },
				ui.row {
					w_full = true,
					gap = "$space.2",
					items = "center",
					justify = "end",
					Button { T.t("viewer.cancel"), tone = "ghost", size = "sm", on_click = cancel },
					Button {
						T.t("viewer.save"),
						size = "sm",
						disabled = function(): boolean
							return string.match(props.draft:get(), "%S") == nil
						end,
						on_click = save,
					},
				},
			}
		elseif key == "confirm" then
			return ui.column {
				w_full = true,
				gap = "$space.2",
				prose(props.body, "md"),
				ui.row {
					w_full = true,
					gap = "$space.2",
					items = "center",
					ui.text { T.t("viewer.delete_ask"), grow = 1, text_size = "$font.size.sm", color = "$text.secondary" },
					Button { T.t("viewer.cancel"), tone = "ghost", size = "sm", on_click = cancel },
					Button {
						T.t("viewer.delete"),
						label = T.s("viewer.delete_comment"),
						tone = "danger",
						size = "sm",
						on_click = function()
							cancel()
							props.remove()
						end,
					},
				},
			}
		end
		return prose(props.body, "md")
	end, { w_full = true })
end)

-- (PR Review) The reactions GitHub knows, as it shows them.
local REACTIONS: { { string } } = {
	{ "THUMBS_UP", "👍" },
	{ "THUMBS_DOWN", "👎" },
	{ "LAUGH", "😄" },
	{ "HOORAY", "🎉" },
	{ "CONFUSED", "😕" },
	{ "HEART", "❤" },
	{ "ROCKET", "🚀" },
	{ "EYES", "👀" },
}

-- (PR Review) A comment's reactions, each a chip that adds or takes back
-- yours; `picking` (its corner's React) shows every one to choose from.
-- Said at once; put back if GitHub says no.
local Reactions = ui.component(function(props: { groups: { any }?, picking: () -> boolean, react: (content: string, on: boolean) -> any, done: () -> () }): Node
	local start: { [string]: { n: number, mine: boolean } } = {}
	for _, g in props.groups or {} do
		local n = (g.reactors and tonumber(g.reactors.totalCount)) or 0
		if type(g.content) == "string" and (n > 0 or g.viewerHasReacted) then
			start[g.content] = { n = n, mine = g.viewerHasReacted == true }
		end
	end
	local now = ui.use_state(start)
	local function toggle(content: string)
		local was = now:peek()[content] or { n = 0, mine = false }
		local on = not was.mine
		local next = table.clone(now:peek())
		next[content] = { n = math.max(0, was.n + (if on then 1 else -1)), mine = on }
		now:set(next)
		props.done()
		props.react(content, on):after(function() end, function()
			local back = table.clone(now:peek())
			back[content] = was
			now:set(back)
		end)
	end
	local function chip(content: string, emoji: string, n: number, mine: boolean): Node
		return ui.row {
			role = "button",
			focusable = true,
			cursor = "pointer",
			label = T.s(if mine then "review.unreact" else "review.react_with", { emoji = emoji }),
			gap = "$space.1",
			items = "center",
			h = 24,
			px = "$space.2",
			rounded = "$radius.full",
			border = 1,
			border_color = if mine then "$accent" else "$border.subtle",
			hover = { bg = "$hover" },
			on_click = function()
				toggle(content)
			end,
			-- ponytail: the renderer paints no COLRv1 colour emoji (Fedora's
			-- Noto Color Emoji), so the monochrome face draws them; without it,
			-- the usual fallback.
			ui.text { emoji, literal = true, font = "Noto Emoji", text_size = "$font.size.sm", color = if mine then "$accent" else "$text.secondary" },
			if n > 0 then ui.text { tostring(n), literal = true, tabular = true, text_size = "$font.size.xs", color = if mine then "$accent" else "$text.secondary" } else nil,
		}
	end
	return ui.presence(function(): string
		local parts: { string } = { if props.picking() then "pick" else "" }
		for content, g in now:get() do
			table.insert(parts, `{content}:{g.n}:{g.mine}`)
		end
		table.sort(parts)
		return table.concat(parts, ",")
	end, function(): Node
		local row: { any } = { w_full = true, flex_wrap = true, gap = "$space.1", items = "center" }
		local have = now:peek()
		for _, r in REACTIONS do
			local g = have[r[1]]
			if g and g.n > 0 then
				table.insert(row, chip(r[1], r[2], g.n, g.mine))
			end
		end
		if props.picking() then
			for _, r in REACTIONS do
				local g = have[r[1]]
				if not (g and g.n > 0) then
					table.insert(row, chip(r[1], r[2], 0, false))
				end
			end
		end
		if #row == 0 then
			return ui.div { hidden = true }
		end
		return ui.row(row)
	end, { w_full = true })
end)

-- (PR Review) The suggested change in a comment (GitHub's ```suggestion
-- block): the lines it would put in.
local function suggestion_of(body: string?): string?
	return string.match(body or "", "```suggestion[^\n]*\n(.-)\n?```")
end

local ThreadBlock = ui.component(function(props: {
	t: Thread,
	zeron: any,
	gh: any,
	url: string,
	ctx: git.BlockCtx,
	-- Replies sent and not yet read back, drawn as the thread's own.
	replies: { { body: string, at: number } },
	me: people.Who,
	reply: (text: string, failed: (why: string) -> ()) -> (),
	resolve: (now: boolean, failed: (why: string) -> ()) -> (),
	-- Your comments edited or deleted and not yet read back: their words now,
	-- and those gone.
	edits: { [string]: string },
	deleted: { [string]: boolean },
	edit: (id: string, body: string) -> (),
	remove: (id: string) -> (),
	-- (PR Review: ask the chat to deal with the thread; to apply a
	-- reviewer's suggested change; a reaction added or taken back; whether
	-- it was just stepped to, to be shown whole.)
	fix: (() -> ())?,
	apply: ((suggestion: string) -> ())?,
	react: ((subject: string, content: string, on: boolean) -> any)?,
	take_reveal: (() -> boolean)?,
}): Node
	local t = props.t
	local draft = ui.use_state("")
	local resolved = ui.use_state(t.isResolved == true)
	local editing = ui.use_state("")
	local confirming = ui.use_state("")
	local edit_draft = ui.use_state("")
	-- (PR Review: a resolved thread folds to a line; a long one shows its
	-- first comment and its last two; the comment whose reactions are open.)
	local unfolded = ui.use_state(t.isResolved ~= true)
	local every = ui.use_state(false)
	local picking = ui.use_state("")
	local suggestion: string? = nil
	local comments: { any } = {}
	for _, c in t.comments or {} do
		if c.id and props.deleted[c.id] then
			continue
		end
		local link = c.url
		local body = (c.id and props.edits[c.id]) or c.body or ""
		-- Its corner's actions, drawn by the design system (ds/comment's
		-- Actions: in the hovered comment's own corner).
		local actions: { comment.Action } = {}
		-- Yours: edit it, or delete it (GitHub's own, as you).
		if c.viewerDidAuthor and c.id then
			local id = c.id
			table.insert(actions, {
				icon = "pen",
				label = T.s("viewer.edit"),
				on_click = function()
					edit_draft:set(body)
					confirming:set("")
					editing:set(id)
				end,
			})
			table.insert(actions, {
				icon = "trash-bin-minimalistic",
				label = T.s("viewer.delete"),
				danger = true,
				on_click = function()
					editing:set("")
					confirming:set(id)
				end,
			})
		end
		if link and link ~= "" then
			table.insert(actions, {
				icon = "arrow-up-right",
				label = T.s("viewer.open_github"),
				role = "link",
				on_click = function()
					props.zeron.open_url(link)
				end,
			})
		end
		-- (PR Review: React, in its corner; the reactions under its words.)
		local react = props.react
		local id = c.id
		if react and id then
			table.insert(actions, 1, {
				icon = "emoji-funny-circle",
				label = T.s("review.react"),
				on_click = function()
					picking:set(if picking:peek() == id then "" else id)
				end,
			})
		end
		suggestion = suggestion_of(body) or suggestion
		local words = if c.id
			then CommentBody {
				id = c.id,
				body = body,
				editing = editing,
				confirming = confirming,
				draft = edit_draft,
				save = function(text: string)
					props.edit(c.id, text)
				end,
				remove = function()
					props.remove(c.id)
				end,
			}
			else prose(body, "md")
		table.insert(comments, {
			author = who(c.author),
			at = epoch(c.createdAt) or os.time(),
			body = body,
			content = if react and id
				then ui.column {
					w_full = true,
					gap = "$space.2",
					words,
					Reactions {
						groups = (c :: any).reactionGroups,
						picking = function(): boolean
							return picking:get() == id
						end,
						react = function(content: string, on: boolean): any
							return react(id, content, on)
						end,
						done = function()
							picking:set("")
						end,
					},
				}
				else words,
			actions = actions,
		})
	end
	for _, r in props.replies do
		table.insert(comments, { author = props.me, at = r.at, body = r.body, content = prose(r.body, "md"), actions = {} })
	end
	local location = `{t.path}:{t.line or t.originalLine or "?"}{if t.isOutdated then ` · {T.s("viewer.outdated")}` else ""}`
	local function on_reply(text: string)
		props.reply(text, function()
			draft:set(text)
		end)
	end
	-- (Said at once; set back if GitHub says no.)
	local function on_resolve(now: boolean)
		resolved:set(now)
		props.resolve(now, function()
			resolved:set(not now)
		end)
	end
	-- (PR Review: its head drawn here, to put Fix with agent (and Apply,
	-- for a suggested change) beside Resolve; its comments and the reply
	-- box under it, as the design system's thread draws them. Resolved, it
	-- folds to a line until it's shown.)
	if props.fix then
		local apply, found = props.apply, suggestion
		local function cards(): Node
			return ui.presence(function(): string
				return if every:get() or #comments <= 4 then "all" else "some"
			end, function(key: string): Node
				local items: { any } = { gap = "$space.4" }
				if key == "all" then
					for _, c in comments do
						table.insert(items, comment.CommentCard(c :: any))
					end
				else
					table.insert(items, comment.CommentCard(comments[1] :: any))
					table.insert(items, ui.row {
						Button {
							T.s("review.more_replies", { n = #comments - 3 }),
							tone = "ghost",
							size = "sm",
							ml = ui.raw(-10, "a small button's padding"),
							on_click = function()
								every:set(true)
							end,
						},
					})
					table.insert(items, comment.CommentCard(comments[#comments - 1] :: any))
					table.insert(items, comment.CommentCard(comments[#comments] :: any))
				end
				return ui.column(items)
			end, { w_full = true })
		end
		return ui.div {
			class = "github-thread",
			w_full = true,
			-- (Stepped to with n or p: shown whole once it's laid out.)
			on_resize = function(_size, el)
				if props.take_reveal and props.take_reveal() and props.ctx.reveal then
					ui.after(0, function()
						Inline.reveal(el, props.ctx.reveal :: any)
					end)
				end
			end,
			ui.presence(function(): string
				return if unfolded:get() then "open" else "folded"
			end, function(key: string): Node
				if key == "folded" then
					return Inline.InlineBlock {
						inset = props.ctx.inset,
						joined = props.ctx.joined,
						ui.row {
							w_full = true,
							gap = "$space.2",
							items = "center",
							ui.div { shrink = 0, color = "$success", Icon { name = "check-circle", size = 14 } },
							ui.text {
								T.s("review.folded", { where = location, n = #comments }),
								literal = true,
								truncate = true,
								grow = 1,
								min_w = 0,
								text_size = "$font.size.sm",
								color = "$text.secondary",
							},
							Button {
								T.t("review.show"),
								tone = "ghost",
								size = "sm",
								mr = ui.raw(-10, "a small button's padding"),
								on_click = function()
									unfolded:set(true)
								end,
							},
						},
					}
				end
				return Inline.InlineBlock {
					inset = props.ctx.inset,
					joined = props.ctx.joined,
					ui.column {
						w_full = true,
						gap = "$space.4",
						ui.row {
							w_full = true,
							gap = "$space.2",
							items = "center",
							comment.Location(location),
							ui.div { grow = 1 },
							if apply and found
								then Button {
									tone = "ghost",
									size = "sm",
									on_click = function()
										apply(found :: string)
									end,
									Icon { name = "magic-stick", size = 14 },
									T.t("review.apply"),
								}
								else nil,
							Button {
								tone = "ghost",
								size = "sm",
								on_click = props.fix,
								Icon { name = "magic-stick", size = 14 },
								T.t("review.fix"),
							},
							Button {
								tone = "ghost",
								size = "sm",
								mr = ui.raw(-10, "a small button's padding"),
								on_click = function()
									on_resolve(not resolved:peek())
								end,
								ui.div {
									y = -0.5,
									Icon {
										name = function()
											return if resolved:get() then "check-circle" else "check"
										end,
										size = 14,
									},
								},
								function(): string
									return T.s(if resolved:get() then "review.resolved" else "review.resolve")
								end,
							},
						},
						cards(),
						comment.ReplyComposer { value = draft, me = props.me, on_submit = on_reply },
					},
				}
			end, { w_full = true }),
		}
	end
	return ui.div {
		class = "github-thread",
		w_full = true,
		Inline.Thread {
			inset = props.ctx.inset,
			joined = props.ctx.joined,
			location = location,
			resolved = resolved,
			draft = draft,
			-- (Your face before Reply, as the gallery's review has it.)
			me = props.me,
			comments = comments,
			on_reply = on_reply,
			on_resolve = on_resolve,
		},
	}
end)

-- (PR Review) Whether `key` is set in a state's map, now.
local function fold_of(state: any, key: string): boolean
	return state:peek()[key] == true
end

-- A unified diff by file: each file's lines from its first hunk on, and
-- the status its header says (a new file, one deleted, one renamed).
local function by_file(diff: string): { [string]: { lines: { git.Line }, status: string, cut: boolean } }
	local raw: { [string]: { string } } = {}
	local status: { [string]: string } = {}
	local current: { string }? = nil
	local path: string? = nil
	for line in string.gmatch(diff .. "\n", "([^\n]*)\n") do
		local named = string.match(line, "^diff %-%-git a/.- b/(.+)$")
		if named then
			path = named
			current = {}
			raw[named] = current :: { string }
			status[named] = "modified"
		elseif current and path then
			if #current == 0 and string.sub(line, 1, 2) ~= "@@" then
				if string.match(line, "^new file mode") then
					status[path] = "added"
				elseif string.match(line, "^deleted file mode") then
					status[path] = "deleted"
				elseif string.match(line, "^rename from") then
					status[path] = "renamed"
				end
			else
				table.insert(current, line)
			end
		end
	end
	local out: { [string]: { lines: { git.Line }, status: string, cut: boolean } } = {}
	for p, lines in raw do
		-- (A diff ends in a newline: no line of its own after it.)
		if lines[#lines] == "" then
			table.remove(lines)
		end
		local parsed = git.parse(lines, MAX_LINES)
		out[p] = { lines = parsed, status = status[p], cut = #lines > MAX_LINES }
	end
	return out
end

-- (PR Review) A file a tool wrote rather than a person: a lockfile, a
-- build's output, a snapshot. It starts folded in the diff.
local GENERATED: { [string]: boolean } = {
	["bun.lock"] = true,
	["bun.lockb"] = true,
	["package-lock.json"] = true,
	["npm-shrinkwrap.json"] = true,
	["yarn.lock"] = true,
	["pnpm-lock.yaml"] = true,
	["Cargo.lock"] = true,
	["go.sum"] = true,
	["poetry.lock"] = true,
	["uv.lock"] = true,
	["Pipfile.lock"] = true,
	["Gemfile.lock"] = true,
	["composer.lock"] = true,
	["flake.lock"] = true,
	["mix.lock"] = true,
	["pubspec.lock"] = true,
	["Package.resolved"] = true,
	["deno.lock"] = true,
}
local function generated(path: string): boolean
	local name = string.match(path, "[^/]+$") or path
	if GENERATED[name] then
		return true
	end
	for _, pattern in { "%.min%.js$", "%.min%.css$", "%.js%.map$", "%.css%.map$", "%.snap$", "%.pb%.go$", "_pb2%.pyi?$", "%.generated%.", "%.g%.dart$" } do
		if string.match(path, pattern) then
			return true
		end
	end
	local dirs = `/{path}`
	for _, dir in { "/__snapshots__/", "/dist/", "/generated/", "/__generated__/", "/vendor/" } do
		if string.find(dirs, dir, 1, true) then
			return true
		end
	end
	return false
end

-- (PR Review) A file's whole text with its diff in it: the lines between
-- and around its hunks as they are at its head, its changes where they
-- stand. (`text`: the file at its head.)
local function whole_lines(diff: { git.Line }, text: string): ({ git.Line }, boolean)
	local file: { string } = {}
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		table.insert(file, line)
	end
	if file[#file] == "" then
		table.remove(file)
	end
	local out: { git.Line } = {}
	-- (The next line of the file not yet put in, and how far its number
	-- before the change is from its number now.)
	local new_at, delta = 1, 0
	local function context(upto: number)
		for i = new_at, math.min(upto, #file) do
			table.insert(out, { kind = " ", old = i + delta, new = i, text = (string.gsub(file[i], "\r$", "")) })
		end
	end
	for _, l in diff do
		if l.kind == "hunk" then
			local a, b, c, n = string.match(l.text, "^@@ %-(%d+),?(%d*) %+(%d+),?(%d*)")
			if a then
				local old_start, new_start = tonumber(a) :: number, tonumber(c) :: number
				local old_n = if b == "" then 1 else tonumber(b) :: number
				local new_n = if n == "" then 1 else tonumber(n) :: number
				-- (A side with no lines names the line before it.)
				context(if new_n == 0 then new_start else new_start - 1)
				local next_old = if old_n == 0 then old_start + 1 else old_start + old_n
				local next_new = if new_n == 0 then new_start + 1 else new_start + new_n
				new_at, delta = next_new, next_old - next_new
			end
		else
			table.insert(out, l)
		end
	end
	context(#file)
	local cut = #out > MAX_LINES
	if cut then
		out = { table.unpack(out, 1, MAX_LINES) }
	end
	return out, cut
end

-- (PR Review) What a failed job's log says of why. Logs run to megabytes
-- and a handler has a time budget, so plain searches find the failure and
-- only the lines around it are split, GitHub's timestamps off.
local FAIL_MARKS = { " FAIL [", "FAILED", "panicked at", " error[", " error: ", "✕ ", "✗ ", "● " }

local function log_around(text: string, at: number, before: number, after: number): ({ string }, number)
	local from = math.max(1, at - 400 * (before + 1))
	local starts: { number } = {}
	for p in string.gmatch(string.sub(text, from, at), "()\n") do
		table.insert(starts, from + p)
	end
	local start = starts[math.max(1, #starts - before)] or from
	local out: { string } = {}
	local last = start
	for line, stop in string.gmatch(string.sub(text, start, math.min(#text, at + 500 * (after + 1))), "([^\n]+)()") do
		if #out > before + after then
			break
		end
		line = string.gsub(line, "^%d%d%d%d%-%d%d%-%d%dT[%d:%.]+Z ", "")
		line = string.gsub(line, "\r$", "")
		line = string.gsub(line, "^##%[error%]", "Error: ")
		table.insert(out, if #line > 400 then string.sub(line, 1, 400) .. "…" else line)
		last = start + stop - 1
	end
	return out, last
end

local function log_excerpt(text: string): { string }
	local stop = string.find(text, "##[error]", 1, true)
	-- A test runner's FAIL, a panic or a compiler error says more than the
	-- step's closing "exit code" line.
	local failed: number? = nil
	for _, mark in FAIL_MARKS do
		local p = string.find(text, mark, 1, true)
		if p and (not stop or p < stop) and (not failed or p < failed) then
			failed = p
		end
	end
	if failed then
		local out, last = log_around(text, failed, 3, 30)
		if stop and stop > last then
			table.insert(out, "…")
			for _, line in log_around(text, stop, 8, 4) do
				table.insert(out, line)
			end
		end
		return out
	end
	if stop then
		return (log_around(text, stop, 30, 12))
	end
	return (log_around(text, #text, 39, 0))
end

return function(zeron: any, pulls: any): (props: { tab: any }) -> Node
	T = zeron
	-- A link in GitHub's words opens where Zeron opens links: this VM's own
	-- copy of the design system's links, set for the plugin's markdown.
	Links.opener = function(url: string): boolean
		zeron.open_url(url)
		return true
	end
	-- Its menus: Open, where Zeron opens links ("links.open"), the only
	-- place it may. Copy link needs "clipboard" in zeron-plugin.json, which
	-- it doesn't ask for: left out until it does.
	Links.system = false
	Links.can_copy = false
	-- People's GitHub pictures: GitHub's own address for each, loaded as any
	-- remote image is ("network"), a face's gradient showing until it's here.
	face_of = function(login: string): () -> string?
		local src = if #login <= 39 and string.match(login, "^%w[%w%-]*$") then `https://github.com/{login}.png?size=96` else nil
		return function(): string?
			return src
		end
	end
	-- Whether the checks block stands open, remembered (as the gallery's).
	local checks_open = ui.persist("github_checks_open", false)
	-- Who you are on GitHub, as its answers to what you send say, kept for
	-- a pull request that doesn't (the engine's `viewerLogin` comes first).
	local me_login = ui.persist("github_me", "")
	-- (PR Review: the head each pull request had when you last opened it,
	-- and the one before (`prev`, since `at`); the line comments of your
	-- review not yet sent, by pull request.)
	local seen_heads = zeron.store("seen_heads", {} :: { [string]: any })
	local review_drafts = zeron.store("review_drafts", {} :: { [string]: { any } })

	return ui.component(function(props: { tab: any, review: any? }): Node
		local data = props.tab.data or {}
		-- (PR Review: `ask(q)`, the chat to ask `ask_label()` (nil: none),
		-- `actions(d)` for the header.)
		local review = props.review
		local url = data.url
		-- GitHub, through gh on this Mac (pulls.luau).
		local gh = pulls
		local detail = ui.use_state(nil :: Detail?)
		local failed = ui.use_state(nil :: string?)
		local loading = ui.use_state(true)
		-- Each pull request read again (after a comment) is a new version:
		-- the page is drawn again for it, where it was.
		local version = ui.use_state(0)
		local tab = ui.use_state("summary")
		local width = ui.use_state(0)
		local scroll = ui.use_state(0)
		-- (The page's scroll, for what's windowed in it.)
		local page_ref = ui.ref()
		local resized_to = 0
		local settle_stop: (() -> ())? = nil
		local locale = ui.shared("zeron.locale", "en")
		-- The Code tab's: the diff (asked once, the first time it shows), the
		-- file chosen (the window's width) and the files open in place (a
		-- pane's), the folders folded, the filter, where its lists stand, the
		-- line a comment is being written on, its words, and what failed.
		local diffs = ui.use_state(nil :: { [string]: any }?)
		local diff_failed = ui.use_state(nil :: string?)
		-- (PR Review: the commits the diff was asked between, and the head of
		-- the one shown. A push while it's open asks for the new one, the old
		-- staying until it's here.)
		local asked_diff: string? = nil
		local shown_head: string? = nil
		-- (Which diff since it was opened: its rows aren't the last one's.)
		local shown_rev = 0
		local chosen = ui.use_state("")
		local open = ui.use_state({} :: { [string]: boolean })
		local folded = ui.use_state({} :: { [string]: boolean })
		local filter = ui.use_state("")
		local list_offset = ui.use_state(0)
		local pane_offset = ui.use_state(0)
		local list_frame: any = nil
		local pane_frame: any = nil
		local composing = ui.use_state("")
		local new_draft = ui.use_state("")
		local said = ui.use_state(nil :: string?)
		-- (PR Review: the lines a comment is being written on, first to
		-- last; the files you marked viewed or not since GitHub was asked;
		-- the folders folded in the diff beside the list; whether every
		-- file was opened there yet.)
		local composing_lines = ui.use_state(nil :: { git.Line }?)
		-- (PR Review: a "+" just pressed: its comment box takes the focus once
		-- laid out.)
		local focus_writer = false
		local viewed_now = ui.use_state({} :: { [string]: boolean })
		local diff_folded = ui.use_state({} :: { [string]: boolean })
		local offered: { [string]: boolean } = {}
		-- (PR Review: the files changed since you last opened it, and whether
		-- only they show; each file shown whole (its lines, or "loading");
		-- the thread still open last stepped to (and the one to show once
		-- it's laid out, or once the diff is here); whether the keys' line
		-- shows; what failed checks' annotations and logs say; its stack.)
		local since = ui.use_state(nil :: { [string]: boolean }?)
		local since_only = ui.use_state(false)
		local whole = ui.use_state({} :: { [string]: any })
		local thread_at = ui.use_state(0)
		local want_thread: string? = nil
		local reveal_later: any = nil
		local keys_shown = ui.use_state(true)
		local check_notes = ui.use_state({} :: { [string]: any })
		local logs_open = ui.use_state({} :: { [string]: boolean })
		local log_waiters: { [string]: { (lines: { string }?) -> () } } = {}
		local stack = ui.use_state({} :: { any })
		local comparison: { from: string, head: string }? = nil
		-- The merge section's: how it goes in, whether its branch goes after,
		-- what's on its way to GitHub (merging, closing, a verdict…) and what
		-- GitHub said no to.
		local method = ui.use_state("squash")
		local delete_after = ui.use_state(true)
		local acting = ui.use_state(nil :: string?)
		local act_failed = ui.use_state(nil :: { what: string, why: string }?)
		local after_note = ui.use_state(nil :: string?)
		-- (PR Review: Revert pressed once, to be said again.)
		local reverting = ui.use_state(false)
		-- What you sent and GitHub hasn't been read back with yet: each comment
		-- on a line, reply and comment on the pull request stands at once, and
		-- goes as the pull request read again has it (or as GitHub says no).
		local pending = ui.use_state({} :: { any })
		local sent = 0
		-- You, on GitHub: as the pull request says (its `viewerLogin`), else
		-- as GitHub's last answer to you did; not known yet, a skeleton.
		local function me(): people.Who
			local d = detail:peek()
			local login = (d and d.viewerLogin) or me_login:peek()
			if login and login ~= "" then
				return who({ login = login })
			end
			return { id = "you", name = T.s("people.you"), unknown = true }
		end
		local function learn(reply: any)
			local by = type(reply) == "table" and ((reply.author and reply.author.login) or (reply.user and reply.user.login)) or nil
			if type(by) == "string" and by ~= "" and by ~= me_login:peek() then
				me_login:set(by)
			end
		end
		local function hold(entry: any): number
			sent += 1
			entry.seq = sent
			entry.at = os.time()
			local list = table.clone(pending:peek())
			table.insert(list, entry)
			pending:set(list)
			return sent
		end
		local function release(keep: (entry: any) -> boolean)
			local list: { any } = {}
			for _, e in pending:peek() do
				if keep(e) then
					table.insert(list, e)
				end
			end
			if #list ~= #pending:peek() then
				pending:set(list)
			end
		end

		local function load(refresh: boolean)
			if type(url) ~= "string" then
				failed:set(T.s("viewer.no_pr"))
				loading:set(false)
				return
			end
			loading:set(true)
			-- (What was sent before this ask is in what it answers.)
			local upto = sent
			gh.pr(url, refresh, function(kept: Detail)
				-- (What was kept, at once, while GitHub is asked.)
				if not detail:peek() then
					detail:set(kept)
					version:set(version:peek() + 1)
					if review and review.loaded then
						review.loaded(kept, false)
					end
				end
			end):after(function(d: Detail)
				release(function(e: any): boolean
					return e.seq > upto
				end)
				failed:set(nil)
				loading:set(false)
				-- (PR Review: the page around it reads the same pull request.)
				if review and review.loaded then
					review.loaded(d, true)
				end
				-- (GitHub saying what was kept already redraws nothing: what
				-- was open a moment ago stays as it stood.)
				local before = detail:peek()
				if before and ui.json.encode(before) == ui.json.encode(d) then
					return
				end
				-- (PR Review: a file marked viewed before a push is viewed no
				-- longer if the push changed it: GitHub's word again.)
				if before and before.headRefOid ~= d.headRefOid then
					viewed_now:set({})
				end
				detail:set(d)
				version:set(version:peek() + 1)
			end, function(err: any)
				failed:set(reason(err))
				loading:set(false)
			end)
		end
		local function refresh()
			load(true)
		end
		-- (The same, pressed: its failure opens. Reads after something sent
		-- or on a timer don't.)
		local pressed = false
		local function press()
			pressed = true
			failed:set(nil)
			load(true)
		end
		-- Something done to the pull request on GitHub (`what` names it while
		-- it's on its way): then the pull request read again; GitHub's no said
		-- where it was asked (`elsewhere`: not in the merge section, so in
		-- the page's head).
		local function act(what: string, task: any, done: ((value: any) -> ())?, elsewhere: boolean?)
			if acting:peek() then
				return
			end
			acting:set(what)
			act_failed:set(nil)
			after_note:set(nil)
			task:after(function(value: any)
				if done then
					done(value)
				end
				acting:set(nil)
				load(true)
			end, function(why: any)
				acting:set(nil)
				act_failed:set({ what = what, why = reason(why), elsewhere = elsewhere == true })
			end)
		end
		-- That no, as a notice says it (fork_notice).
		local TITLED = { merge = true, close = true, reopen = true, draft = true, ready = true, update = true, auto = true, revert = true }
		local function refused(elsewhere: boolean): { Notice.Item }
			local f = act_failed:get()
			if not f or (f.elsewhere == true) ~= elsewhere then
				return {}
			end
			return { {
				title = T.s(if TITLED[f.what] then `viewer.merge.couldnt.{f.what}` else "viewer.merge.couldnt.other"),
				body = f.why,
				dismiss = function()
					act_failed:set(nil)
				end,
			} }
		end
		load(false)

		-- Sends `entry` to GitHub with `ask`: held meanwhile, then the pull
		-- request read again; let go with why (`failed`) if GitHub says no.
		local function send(entry: any, ask: any, failed_with: (why: string) -> ())
			local n = hold(entry)
			ask:after(function(reply: any)
				learn(reply)
				refresh()
			end, function(err: any)
				release(function(e: any): boolean
					return e.seq ~= n
				end)
				failed_with(reason(err))
			end)
		end
		local function comment_on_pr(body: string, failed_with: (why: string) -> ())
			send({ kind = "comment", body = body }, gh.comment(url, body), failed_with)
		end

		local function load_diff()
			local d = detail:peek()
			local between = d and `{d.headRefOid or ""}:{d.baseRefOid or ""}`
			if not d or asked_diff == between then
				return
			end
			asked_diff = between
			diff_failed:set(nil)
			gh.diff(url, { head = d.headRefOid, base = d.baseRefOid }):after(function(text: any)
				if asked_diff ~= between then
					return
				end
				shown_head = d.headRefOid
				shown_rev += 1
				-- (A file shown whole was the old head's.)
				whole:set({})
				diffs:set(by_file(if type(text) == "string" then text else ""))
			end, function(err: any)
				if asked_diff ~= between then
					return
				end
				asked_diff = nil
				diff_failed:set(reason(err))
			end)
		end
		ui.effect(function()
			if tab:get() == "code" and detail:get() then
				load_diff()
			end
		end)

		-- (PR Review) Once GitHub has answered: what changed since you last
		-- opened it (its head kept for next time; the change before stays
		-- for half a day), and the stack it stands in.
		ui.effect(function()
			local d = detail:get()
			if loading:get() or not d or type(d.headRefOid) ~= "string" then
				return
			end
			local head = d.headRefOid
			local previous = comparison
			if previous and previous.head == head then
				return
			end
			-- Keep the baseline from opening this tab, even as the saved
			-- head advances. On a first visit compare later pushes to it.
			local heads = seen_heads:peek() or {}
			local was = heads[url]
			local from = if previous then previous.from else head
			if not previous and type(was) == "table" and type(was.head) == "string" then
				if was.head ~= head then
					from = was.head
				elseif type(was.prev) == "string" and os.time() - (tonumber(was.at) or 0) < 12 * 3600 then
					from = was.prev
				end
			end
			local request = { from = from, head = head }
			comparison = request
			-- No filter until this head's own comparison is available.
			since:set(nil)
			if from ~= head then
				pulls.compare(url, from, head):after(function(paths: { string })
					if comparison ~= request then
						return
					end
					local set: { [string]: boolean } = {}
					for _, p in paths do
						set[p] = true
					end
					since:set(if next(set) ~= nil then set else nil)
				end, function() end)
			end
			if not (type(was) == "table" and was.head == d.headRefOid) then
				-- (The 150 opened last are kept.)
				local order: { any } = {}
				for k, v in heads do
					if type(v) == "table" then
						table.insert(order, { k = k, at = tonumber(v.at) or 0 })
					end
				end
				table.sort(order, function(a: any, b: any): boolean
					return a.at > b.at
				end)
				local keep: { [string]: any } = {}
				for i = 1, math.min(#order, 150) do
					keep[order[i].k] = heads[order[i].k]
				end
				keep[url] = { head = head, prev = if from ~= head then from else nil, at = os.time() }
				seen_heads:set(keep)
			end
			if previous then
				return
			end
			pulls.stack(url, d):after(function(list: { any })
				if #list > 1 then
					stack:set(list)
				end
			end, function() end)
		end)

		-- The files, as the design system's list keeps them (their status the
		-- diff's, once it's here). (PR Review: one a tool wrote says so.)
		local function files_of(d: Detail): { Changes.File }
			local known = diffs:peek() or {}
			local out: { Changes.File } = {}
			for _, f in d.files or {} do
				local seen = known[f.path]
				local file = Changes.file(f.path, f.status or (if seen then seen.status else "modified"), f.additions or 0, f.deletions or 0)
				file.rev = if shown_rev > 1 then tostring(shown_rev) else nil
				if generated(f.path) then
					file.name = T.s("review.generated_name", { name = file.name })
					file.title = T.s("review.generated_name", { name = f.path })
				end
				table.insert(out, file)
			end
			return out
		end
		-- (PR Review) The files the lists show: all, or those changed since
		-- you last looked.
		local function shown_files(d: Detail): { Changes.File }
			local all = files_of(d)
			local only = since:get()
			if not since_only:get() or not only then
				return all
			end
			local out: { Changes.File } = {}
			for _, f in all do
				if only[f.path] then
					table.insert(out, f)
				end
			end
			return out
		end

		-- (PR Review) Your review's line comments not sent yet: they go to
		-- GitHub together, as one review.
		local function drafts(): { any }
			return (review_drafts:get() or {})[url] or {}
		end
		local function set_drafts(list: { any })
			local all = table.clone(review_drafts:peek() or {})
			all[url] = if #list > 0 then list else nil
			review_drafts:set(all)
		end
		local function add_draft(x: any)
			local list = table.clone((review_drafts:peek() or {})[url] or {})
			x.id = `{os.time()}-{math.random(1, 1000000)}`
			table.insert(list, x)
			set_drafts(list)
		end

		-- (PR Review) The threads still open: those on a line of the diff in
		-- its files' order (to step through), and all (to fix).
		local function open_threads(d: Detail?): { Thread }
			local order: { [string]: number } = {}
			for i, f in (d and d.files) or {} do
				order[f.path] = i
			end
			local out: { Thread } = {}
			for _, t in (d and d.reviewThreads) or {} do
				if not t.isResolved and t.line and order[t.path] then
					table.insert(out, t)
				end
			end
			table.sort(out, function(a: Thread, b: Thread): boolean
				if a.path ~= b.path then
					return order[a.path] < order[b.path]
				end
				return (a.line or 0) < (b.line or 0)
			end)
			return out
		end
		local function unresolved_count(d: Detail?): number
			local n = 0
			for _, t in (d and d.reviewThreads) or {} do
				n += if t.isResolved then 0 else 1
			end
			return n
		end
		local function side_of(t: Thread): string
			return if string.upper(t.diffSide or "RIGHT") == "LEFT" then "o" else "n"
		end

		-- A file on GitHub, as it is at the pull request's head (or, gone
		-- in it, at its base).
		local function open_file(path: string)
			local d = detail:peek()
			local gone = false
			for _, f in (d and d.files) or {} do
				gone = gone or (f.path == path and f.status == "deleted")
			end
			local link = gh.file_url(url, path, d and (if gone then d.baseRefOid else d.headRefOid))
			if link then
				zeron.open_url(link)
			end
		end

		-- What stands under a line of a file, top to bottom: the threads on
		-- it (GitHub's, on the side they were written on), and the comment
		-- being written. A line is keyed as the design system keys it: the
		-- new side's number, or the old side's for a line taken out.
		-- (PR Review: the line a thread is on and the three above it, as a
		-- diff, for the chat asked to deal with it.)
		local function code_at(path: string, key: string): string?
			local known = diffs:peek()
			local entry = known and known[path]
			for i, l in (entry and entry.lines) or {} do
				if git.line_key(l) == key then
					local out: { string } = {}
					for j = math.max(1, i - 3), i do
						local x = entry.lines[j]
						table.insert(out, (if x.kind == "+" or x.kind == "-" then x.kind else " ") .. x.text)
					end
					return table.concat(out, "\n")
				end
			end
			return nil
		end

		-- (PR Review: a thread's lines as they are now, from its first to its
		-- last, for a suggested change to replace.)
		local function code_range(path: string, side: string, from: number, to: number): string?
			local known = diffs:peek()
			local entry = known and known[path]
			local out: { string } = {}
			for _, l in (entry and entry.lines) or {} do
				local n = if side == "o" then (if l.kind ~= "+" then l.old else nil) else (if l.kind ~= "-" then l.new else nil)
				if l.kind ~= "hunk" and n and n >= from and n <= to then
					table.insert(out, l.text)
				end
			end
			return if #out > 0 then table.concat(out, "\n") else nil
		end

		local function blocks_under(path: string, key: string): { git.Block }?
			local out: { git.Block } = {}
			local d = detail:get()
			for _, t in (d and d.reviewThreads) or {} do
				if t.path == path and t.line then
					local side = if string.upper(t.diffSide or "RIGHT") == "LEFT" then "o" else "n"
					if `{side}{t.line}` == key then
						local replies: { any } = {}
						local edits: { [string]: string } = {}
						local deleted: { [string]: boolean } = {}
						local mine: { [string]: boolean } = {}
						for _, c in t.comments or {} do
							if c.id then
								mine[c.id] = true
							end
						end
						local moved = {}
						for _, e in pending:get() do
							if e.kind == "reply" and e.thread == t.id then
								table.insert(replies, e)
							elseif e.kind == "edit" and mine[e.id] then
								edits[e.id] = e.body
								table.insert(moved, e.seq)
							elseif e.kind == "delete" and mine[e.id] then
								deleted[e.id] = true
								table.insert(moved, e.seq)
							end
						end
						local left = #replies
						for _, c in t.comments or {} do
							left += if c.id and deleted[c.id] then 0 else 1
						end
						-- (Every comment of it deleted: the thread goes too.)
						if left == 0 then
							continue
						end
						table.insert(out, {
							-- (Its comments, those on their way, what's edited or
							-- gone, and whether it's resolved in its key: one that
							-- moved is a new row, measured again.)
							kind = `thread:{t.id}:{#(t.comments or {})}:{#replies}:{table.concat(moved, ".")}:{t.isResolved == true}`,
							build = function(ctx: git.BlockCtx): Node
								return ThreadBlock {
									t = t,
									zeron = zeron,
									gh = gh,
									url = url,
									ctx = ctx,
									replies = replies,
									me = me(),
									reply = function(text: string, undo: (why: string) -> ())
										said:set(nil)
										send({ kind = "reply", thread = t.id, body = text }, gh.reply(url, t.id, text), function(why: string)
											undo(why)
											said:set(why)
										end)
									end,
									edits = edits,
									deleted = deleted,
									edit = function(id: string, body: string)
										said:set(nil)
										send({ kind = "edit", id = id, body = body }, gh.edit(id, body, true), function(why: string)
											said:set(why)
										end)
									end,
									remove = function(id: string)
										said:set(nil)
										send({ kind = "delete", id = id }, gh.delete(id, true), function(why: string)
											said:set(why)
										end)
									end,
									resolve = function(now: boolean, undo: (why: string) -> ())
										said:set(nil)
										gh.resolve(url, t.id, now):after(function()
											refresh()
										end, function(err: any)
											undo(reason(err))
											said:set(reason(err))
										end)
									end,
									fix = if review and review.fix
										then function()
											local said_list: { any } = {}
											for _, c in t.comments or {} do
												if not (c.id and deleted[c.id]) then
													table.insert(said_list, { login = (c.author and c.author.login) or "ghost", body = (c.id and edits[c.id]) or c.body or "" })
												end
											end
											for _, r in replies do
												table.insert(said_list, { login = me().name, body = r.body })
											end
											review.fix({
												where = `{t.path}:{t.line or t.originalLine or "?"}{if side == "o" then " (old)" else ""}{if t.isOutdated then " (outdated)" else ""}`,
												snippet = code_at(path, key),
												lang = string.match(path, "%.(%w+)$"),
												comments = said_list,
											})
										end
										else nil,
									-- (PR Review: a suggested change, made by the chat.)
									apply = if review and review.apply
										then function(suggestion: string)
											local said_list: { any } = {}
											for _, c in t.comments or {} do
												table.insert(said_list, { login = (c.author and c.author.login) or "ghost", body = c.body or "" })
											end
											local first = (t :: any).startLine or t.line or 0
											local last = t.line or first
											review.apply({
												where = if first ~= last then `{t.path}:{first}–{last}` else `{t.path}:{last}`,
												snippet = code_range(path, side, first, last),
												suggestion = suggestion,
												lang = string.match(path, "%.(%w+)$"),
												comments = said_list,
											})
										end
										else nil,
									react = function(subject: string, content: string, on: boolean): any
										return pulls.react(subject, content, on)
									end,
									take_reveal = function(): boolean
										if want_thread == t.id then
											want_thread = nil
											return true
										end
										return false
									end,
								}
							end,
						})
					end
				end
			end
			-- Comments on this line on their way: each its thread to be.
			for _, e in pending:get() do
				if e.kind == "thread" and e.path == path and e.key == key then
					local author, at, body = me(), e.at, e.body
					table.insert(out, {
						kind = `pending:{e.seq}`,
						build = function(ctx: git.BlockCtx): Node
							return ui.div {
								class = "github-thread",
								w_full = true,
								Inline.InlineBlock {
									inset = ctx.inset,
									joined = ctx.joined,
									ui.row { w_full = true, min_w = 0, comment.Location(e.where) },
									comment.CommentCard { author = author, at = at, body = body, content = prose(body, "md"), actions = {} },
								},
							}
						end,
					})
				end
			end
			-- (PR Review) Your review's comments on this line, not sent yet:
			-- each to take back with its ×.
			for _, x in drafts() do
				if x.path == path and x.key == key then
					local author, body, id = me(), x.body, x.id
					table.insert(out, {
						kind = `draft:{id}`,
						build = function(ctx: git.BlockCtx): Node
							return ui.div {
								class = "github-thread",
								w_full = true,
								Inline.InlineBlock {
									inset = ctx.inset,
									joined = ctx.joined,
									ui.row { w_full = true, min_w = 0, comment.Location(T.s("review.pending_where", { where = x.where })) },
									comment.CommentCard {
										author = author,
										body = body,
										content = prose(body, "md"),
										badge = ui.text { T.t("review.pending"), shrink = 0, text_size = "$font.size.sm", color = "$warning" },
										actions = {
											{
												icon = "close",
												label = T.s("review.drop_draft"),
												on_click = function()
													local keep: { any } = {}
													for _, y in drafts() do
														if y.id ~= id then
															table.insert(keep, y)
														end
													end
													set_drafts(keep)
												end,
											},
										},
									},
								},
							}
						end,
					})
				end
			end
			-- (PR Review) The chat's own review of the change: each finding
			-- on its line, to fix, ask about, put in your review or dismiss.
			local at = `{path}|{key}`
			local notes = review and review.notes and review.notes:get().lines[at]
			if notes then
				for _, f in notes do
					local where = `{path}:{f.line}`
					local lang = string.match(path, "%.(%w+)$")
					local said_as = if f.title ~= "" then `**{f.title}**\n\n{f.body}` else f.body
					table.insert(out, {
						kind = `note:{f.uid}`,
						build = function(ctx: git.BlockCtx): Node
							return ui.div {
								class = "github-thread",
								w_full = true,
								Inline.Note {
									inset = ctx.inset,
									joined = ctx.joined,
									from = T.s("review.note_from", { severity = T.s(`review.severity.{f.severity}`) }),
									body = said_as,
									actions = {
										{
											label = T.s("review.fix"),
											primary = true,
											on_click = function()
												review.fix({ where = where, snippet = code_at(path, key), lang = lang, comments = { { login = "agent review", body = said_as } } })
												review.dismiss(f.uid)
											end,
										},
										{
											label = T.s("review.note_ask"),
											on_click = function()
												review.queue({ question = T.s("review.note_question", { title = if f.title ~= "" then f.title else f.body }), where = where, snippet = code_at(path, key), lang = lang })
											end,
										},
										{
											label = T.s("review.note_add"),
											on_click = function()
												add_draft({
													path = path,
													key = key,
													line = f.line,
													side = if string.sub(key, 1, 1) == "o" then "LEFT" else "RIGHT",
													where = where,
													body = said_as,
												})
												review.dismiss(f.uid)
											end,
										},
										{
											label = T.s("review.note_dismiss"),
											on_click = function()
												review.dismiss(f.uid)
											end,
										},
									},
								},
							}
						end,
					})
				end
			end
			if composing:get() == at then
				local number = tonumber(string.sub(key, 2)) :: number
				local side = if string.sub(key, 1, 1) == "o" then "LEFT" else "RIGHT"
				-- (PR Review: a range dragged over lines starts at its first,
				-- on its own side.)
				local lines = composing_lines:peek() or {}
				local first = lines[1]
				local start_side = if first and first.kind == "-" then "LEFT" else "RIGHT"
				local start_n = if first then (if start_side == "LEFT" then first.old else first.new) else nil
				local ranged = #lines > 1 and start_n ~= nil and not (start_n == number and start_side == side)
				local where = if ranged then `{path}:{start_n}–{number}` else `{path}:{number}`
				if side == "LEFT" then
					where ..= " (old)"
				end
				-- (The lines as a diff, less the indent they share.)
				local indent: number? = nil
				for _, l in lines do
					local lead = string.match(l.text, "^(%s*)%S")
					if lead and (not indent or #lead < indent) then
						indent = #lead
					end
				end
				local snippet: { string } = {}
				for _, l in lines do
					table.insert(snippet, (if l.kind == "+" or l.kind == "-" then l.kind else " ") .. string.sub(l.text, (indent or 0) + 1))
				end
				local function empty(): boolean
					return string.match(new_draft:get(), "%S") == nil
				end
				local function post()
					local text = new_draft:peek()
					if string.match(text, "%S") == nil then
						return
					end
					new_draft:set("")
					composing:set("")
					said:set(nil)
					local now = detail:peek()
					local ask = pulls.line_comment(url, {
						path = path,
						line = number,
						side = side,
						-- (The commit whose lines these are.)
						commit = shown_head or (now and now.headRefOid) or "",
						start_line = if ranged then start_n else nil,
						start_side = if ranged then start_side else nil,
					}, text)
					send({ kind = "thread", path = path, key = key, where = where, body = text }, ask, function(why: string)
						-- (Kept: the words come back where they were written.)
						new_draft:set(text)
						composing:set(at)
						said:set(why)
					end)
				end
				-- (PR Review: the question waits with the others, to go to
				-- the chat as one message.)
				local function queue()
					local text = new_draft:peek()
					if not review or string.match(text, "%S") == nil then
						return
					end
					new_draft:set("")
					composing:set("")
					review.queue({ question = text, where = where, snippet = table.concat(snippet, "\n"), lang = string.match(path, "%.(%w+)$") })
				end
				-- (PR Review: the comment waits in your review, to go to
				-- GitHub with the others as one.)
				local function to_review()
					local text = new_draft:peek()
					if string.match(text, "%S") == nil then
						return
					end
					new_draft:set("")
					composing:set("")
					add_draft({
						path = path,
						key = key,
						line = number,
						side = side,
						start_line = if ranged then start_n else nil,
						start_side = if ranged then start_side else nil,
						where = where,
						body = text,
					})
				end
				-- (PR Review: a suggested change, the lines as they are to
				-- edit, GitHub's way.)
				local function suggest()
					local body: { string } = {}
					for _, l in lines do
						if l.kind ~= "-" then
							table.insert(body, l.text)
						end
					end
					local block = "```suggestion\n" .. table.concat(body, "\n") .. "\n```"
					local now = new_draft:peek()
					new_draft:set(if string.match(now, "%S") then now .. "\n\n" .. block else block)
				end
				table.insert(out, {
					kind = "composer",
					build = function(ctx: git.BlockCtx): Node
						return ui.div {
							class = "github-writer",
							w_full = true,
							Inline.InlineBlock {
								inset = ctx.inset,
								joined = ctx.joined,
								reveal = ctx.reveal,
								ui.row { w_full = true, min_w = 0, comment.Location(where) },
								-- (PR Review: focused once laid out, not as it mounts
								-- (`autofocus`): its row, just built, has no place in the
								-- list yet, and the list scrolled to where it thought the
								-- box was, the top.)
								ui.div {
									w_full = true,
									on_resize = function(_size, el)
										if focus_writer then
											focus_writer = false
											ui.after(0, function()
												el:focus()
											end)
										end
									end,
									TextArea {
										value = new_draft,
										placeholder = T.s(if review then "review.comment_or_ask" else "viewer.comment_line"),
										name = T.s("viewer.comment"),
										rows = 3,
										max_rows = 12,
										w_full = true,
										on_submit = function()
											if review then
												queue()
											else
												post()
											end
										end,
									},
								},
								ui.row {
									w_full = true,
									gap = "$space.2",
									items = "center",
									justify = "end",
									flex_wrap = true,
									if side == "RIGHT"
										then Button {
											T.t("review.suggest"),
											tone = "ghost",
											size = "sm",
											on_click = suggest,
										}
										else nil,
									ui.div { grow = 1 },
									Button {
										T.t("viewer.cancel"),
										tone = "ghost",
										size = "sm",
										on_click = function()
											composing:set("")
										end,
									},
									if review
										then Button { T.t("review.comment_now"), tone = "ghost", size = "sm", disabled = empty, on_click = post }
										else Button { T.t("viewer.comment"), size = "sm", disabled = empty, on_click = post },
									if review
										then Button { T.t("review.add_to_review"), tone = "secondary", size = "sm", disabled = empty, on_click = to_review }
										else nil,
									if review
										then Button {
											T.t("review.queue"),
											size = "sm",
											disabled = empty,
											on_click = queue,
											Icon { name = "magic-stick", size = 14 },
										}
										else nil,
								},
							},
						}
					end,
				})
			end
			return if #out > 0 then out else nil
		end

		local function lines_of(f: Changes.File): { git.Line }?
			-- (PR Review: the whole file, once it's here, if you asked.)
			local all = whole:get()[f.path]
			if type(all) == "table" then
				return all
			end
			local known = diffs:get()
			local entry = known and known[f.path]
			return if entry then entry.lines else nil
		end

		-- (PR Review) A file shown whole, as it is at the head, its changes
		-- in it; or back to its changes alone.
		local function toggle_whole(path: string)
			local now = table.clone(whole:peek())
			if now[path] ~= nil then
				now[path] = nil
				whole:set(now)
				return
			end
			local d = detail:peek()
			if not d or type(d.headRefOid) ~= "string" then
				return
			end
			now[path] = "loading"
			whole:set(now)
			pulls.contents(url, path, shown_head or d.headRefOid):after(function(text: string)
				local known = diffs:peek()
				local entry = known and known[path]
				local lines = whole_lines((entry and entry.lines) or {}, text)
				local next_whole = table.clone(whole:peek())
				if next_whole[path] == "loading" then
					next_whole[path] = lines
					whole:set(next_whole)
				end
			end, function(why: string)
				local next_whole = table.clone(whole:peek())
				next_whole[path] = nil
				whole:set(next_whole)
				said:set(why)
			end)
		end
		local function whole_button(f: Changes.File): Node?
			if f.status == "added" or f.status == "deleted" then
				return nil
			end
			return IconButton {
				icon = "document",
				label = T.s("review.whole_on", { path = f.path }),
				size = "sm",
				tone = "quiet",
				lit = function(): boolean
					return whole:get()[f.path] ~= nil
				end,
				on_click = function()
					toggle_whole(f.path)
				end,
			}
		end

		-- How an open file's diff stands: still coming, failed, nothing to
		-- show, cut short, or all there.
		local function diff_state(f: Changes.File): string
			if diff_failed:get() then
				return "failed"
			end
			local known = diffs:get()
			if not known then
				return "loading"
			end
			local entry = known[f.path]
			if not entry or #entry.lines == 0 then
				return "empty"
			end
			return if entry.cut then "cut" else "ready"
		end
		local function has_foot(f: Changes.File): boolean
			return diff_state(f) ~= "ready"
		end

		-- PR Review: whether you've viewed each file (GitHub's mark, and
		-- yours since), how many, and the box that marks it. Viewed, a file
		-- folds away in the diff, as GitHub's does.
		local viewed_map = ui.computed(function(): { [string]: boolean }
			local out: { [string]: boolean } = {}
			local d = detail:get()
			for _, f in (d and d.files) or {} do
				out[f.path] = f.viewed == true
			end
			for path, on in viewed_now:get() do
				out[path] = on
			end
			return out
		end)
		-- (PR Review: at the window's width every file not yet viewed stands
		-- open in the one diff, those a tool wrote folded; each is opened
		-- once, so one you fold stays folded. A push's new files, and those it
		-- takes the mark off, open as they come.)
		local function open_unviewed(files: { any })
			local all: { [string]: boolean } = table.clone(open:peek())
			local marks = viewed_map:peek()
			for _, f in files do
				if marks[f.path] then
					offered[f.path] = nil
				elseif not offered[f.path] then
					offered[f.path] = true
					if not generated(f.path) then
						all[f.path] = true
					end
				end
			end
			open:set(all)
		end
		ui.effect(function()
			local d = detail:get()
			if d and next(offered) ~= nil then
				open_unviewed(d.files or {})
			end
		end)
		local function set_viewed(path: string, on: boolean)
			local d = detail:peek()
			if not d or type(d.id) ~= "string" then
				return
			end
			local marks = table.clone(viewed_now:peek())
			marks[path] = on
			viewed_now:set(marks)
			local opened = table.clone(open:peek())
			opened[path] = if on then nil else true
			open:set(opened)
			pulls.viewed(d.id, path, on):after(function() end, function(why: string)
				local back = table.clone(viewed_now:peek())
				back[path] = not on
				viewed_now:set(back)
				said:set(why)
			end)
		end
		local function viewed_box(f: Changes.File): Node
			return ui.row {
				shrink = 0,
				items = "center",
				-- (Changed since you last looked: a dot before its box.)
				ui.show(function(): boolean
					local s = since:get()
					return s ~= nil and s[f.path] == true
				end, ui.div {
					w = 6,
					h = 6,
					ml = ui.raw(-10, "the dot hangs in the row's padding"),
					mr = "$space.1",
					rounded = "$radius.full",
					bg = "$accent",
					label = T.s("review.since_file"),
				}),
				Checkbox {
					value = function(): boolean
						return viewed_map:get()[f.path] == true
					end,
					on_change = function(on: boolean)
						set_viewed(f.path, on)
					end,
					name = T.s("review.viewed_file", { path = f.path }),
				},
			}
		end
		local function viewed_count(): string
			local n, total = 0, 0
			for _, on in viewed_map:get() do
				total += 1
				n += if on then 1 else 0
			end
			return T.s("review.viewed", { n = n, total = total })
		end
		-- Where each file's row starts in the diff beside the list, worked
		-- out as ds/git_changes lays its rows (a folder's header, a file's,
		-- a hunk's, a line's or a pair's, a thread at its guess until it was
		-- seen, a foot): the list's own geometry, so choosing a file scrolls
		-- to it, and scrolling chooses the file at the top.
		-- ponytail: a thread already measured counts at the list's guess (140), so a jump past many can land a little off; the sticky header says which file.
		-- (PR Review: the list a pane's width shows works the same way, its
		-- filter and folders its own.)
		local tops = ui.computed(function(): { order: { string }, at: { [string]: number }, total: number }
			local out = { order = {} :: { string }, at = {} :: { [string]: number }, total = 0 }
			local d = detail:get()
			if not d or not review or width:get() == 0 then
				return out
			end
			diffs:get()
			local in_split = width:get() >= SPLIT
			local opened = open:get()
			local fold = if in_split then diff_folded:get() else folded:get()
			local q = if in_split then "" else string.lower(filter:get())
			local side_by_side = git.prefs.split:get()
			local threads: { [string]: number } = {}
			for _, t in d.reviewThreads or {} do
				if t.line then
					threads[t.path] = (threads[t.path] or 0) + 1
				end
			end
			local order: { string } = {}
			local by_dir: { [string]: { Changes.File } } = {}
			for _, f in shown_files(d) do
				if q ~= "" and not string.find(string.lower(f.path), q, 1, true) then
					continue
				end
				if not by_dir[f.dir] then
					by_dir[f.dir] = {}
					table.insert(order, f.dir)
				end
				table.insert(by_dir[f.dir], f)
			end
			local grouped = #order > 1
			local y = if grouped then 0 else ((ui.theme.get("zeron.list.gap") :: number?) or 2)
			for _, dir in order do
				if grouped then
					y += Changes.GROUP
				end
				if grouped and fold[dir] then
					continue
				end
				for _, f in by_dir[dir] do
					table.insert(out.order, f.path)
					out.at[f.path] = y
					y += Changes.FILE
					if opened[f.path] then
						local lines = lines_of(f) or {}
						if side_by_side then
							for _, pair in git.pairs(lines) do
								y += if pair.hunk then Changes.HUNK else Changes.LINE
							end
						else
							for _, l in lines do
								y += if l.kind == "hunk" then Changes.HUNK else Changes.LINE
							end
						end
						y += (threads[f.path] or 0) * 140
						if has_foot(f) then
							y += Changes.FOOT
						end
					end
				end
			end
			out.total = y
			return out
		end)
		-- (The file at the top of the diff is the one chosen in the list; at
		-- the diff's end, where the last files can't reach the top, the one
		-- chosen stays while it's in sight.)
		local pane_h = ui.use_state(0)
		ui.effect(function()
			if width:get() < SPLIT then
				return
			end
			local y = pane_offset:get()
			local t = tops:get()
			local h = pane_h:get()
			local now = t.at[chosen:peek()]
			if h > 0 and y >= t.total - h - 8 and now and now >= y - 1 and now < y + h then
				return
			end
			local pick: string? = nil
			for _, path in t.order do
				if t.at[path] <= y + 1 then
					pick = path
				else
					break
				end
			end
			if pick and chosen:peek() ~= pick then
				chosen:set(pick)
			end
		end)
		local function jump(f: Changes.File)
			chosen:set(f.path)
			if fold_of(diff_folded, f.dir) then
				local folds = table.clone(diff_folded:peek())
				folds[f.dir] = nil
				diff_folded:set(folds)
			end
			if not open:peek()[f.path] then
				local opened = table.clone(open:peek())
				opened[f.path] = true
				open:set(opened)
			end
			local top = tops:peek().at[f.path]
			if top then
				pane_offset:set(top)
			end
		end

		-- (PR Review) Where a line of a file stands in the diff's list (as
		-- `tops` works it out, each thread above it at the list's guess).
		local function line_top(path: string, key: string): number?
			local y = tops:peek().at[path]
			local d = detail:peek()
			if not y or not d then
				return nil
			end
			y += Changes.FILE
			local blocks: { [string]: number } = {}
			for _, t in d.reviewThreads or {} do
				if t.path == path and t.line then
					local k = `{side_of(t)}{t.line}`
					blocks[k] = (blocks[k] or 0) + 1
				end
			end
			local all = whole:peek()[path]
			local known = diffs:peek()
			local lines: { git.Line } = if type(all) == "table" then all else ((known and known[path] and known[path].lines) or {})
			if git.prefs.split:peek() then
				for _, p in git.pairs(lines) do
					if p.hunk then
						y += Changes.HUNK
					else
						local lk = p.left and git.line_key(p.left)
						local rk = p.right and git.line_key(p.right)
						if lk == key or rk == key then
							return y
						end
						y += Changes.LINE
						if lk and p.left ~= p.right then
							y += (blocks[lk] or 0) * 140
						end
						if rk then
							y += (blocks[rk] or 0) * 140
						end
					end
				end
			else
				for _, l in lines do
					if l.kind == "hunk" then
						y += Changes.HUNK
					else
						local k = git.line_key(l)
						if k == key then
							return y
						end
						y += Changes.LINE + (blocks[k] or 0) * 140
					end
				end
			end
			return y
		end

		-- (PR Review) A file opened where the Code tab shows it: scrolled to
		-- at the window's width; at a pane's, opened in place and scrolled
		-- to.
		local function show_file(path: string)
			local d = detail:peek()
			if not d then
				return
			end
			for _, f in files_of(d) do
				if f.path == path then
					if width:peek() >= SPLIT then
						jump(f)
					else
						chosen:set(path)
						if not open:peek()[path] then
							local opened = table.clone(open:peek())
							opened[path] = true
							open:set(opened)
						end
						local top = tops:peek().at[path]
						if top then
							list_offset:set(top)
						end
					end
					return
				end
			end
		end

		-- (PR Review) The next (or previous) thread still open, from the
		-- one last stepped to: its file opened, its line scrolled to, and it
		-- shown whole once it's laid out. (Before the diff is here, once it
		-- is.)
		local function reveal(t: Thread)
			-- (Its file left out by "Since last look": all of them show again.)
			local only = since:peek()
			if since_only:peek() and not (only and only[t.path]) then
				since_only:set(false)
			end
			show_file(t.path)
			want_thread = t.id
			if diffs:peek() == nil then
				reveal_later = t
				return
			end
			local y = line_top(t.path, `{side_of(t)}{t.line}`)
			if y then
				local offset = if width:peek() >= SPLIT then pane_offset else list_offset
				offset:set(math.max(0, y - 96))
			end
		end
		ui.effect(function()
			if diffs:get() ~= nil and reveal_later then
				local t = reveal_later
				reveal_later = nil
				ui.after(60, function()
					reveal(t)
				end)
			end
		end)
		local function go_thread(step: number)
			local list = open_threads(detail:peek())
			if #list == 0 then
				return
			end
			if tab:peek() ~= "code" then
				tab:set("code")
			end
			local i = thread_at:peek() + step
			if i < 1 then
				i = #list
			elseif i > #list then
				i = 1
			end
			thread_at:set(i)
			-- (The Code tab, just chosen, is built first.)
			ui.after(0, function()
				reveal(list[i])
			end)
		end

		-- (PR Review) Under the files at the window's width: the threads on
		-- them and what the chat's own review found, in the files' order, each
		-- shown in the diff by a press.
		type Listed = { id: string, path: string, line: number?, by: string, state: string, severity: string?, at: Thread }
		local listed_threads = ui.computed(function(): { rows: { Listed }, n: number, open: number }
			local d = detail:get()
			local order: { [string]: number } = {}
			for i, f in (d and d.files) or {} do
				order[f.path] = i
			end
			local out = { rows = {} :: { Listed }, n = 0, open = 0 }
			for _, t in (d and d.reviewThreads) or {} do
				local first = t.comments and t.comments[1]
				out.n += 1
				out.open += if t.isResolved then 0 else 1
				table.insert(out.rows, {
					id = t.id,
					path = t.path,
					line = t.line or t.originalLine,
					by = (first and first.author and first.author.login) or T.s("people.someone"),
					state = if t.isResolved then "resolved" elseif t.isOutdated then "outdated" else "open",
					at = t,
				})
			end
			for _, notes in (review and review.notes and review.notes:get().lines) or {} do
				for _, f in notes do
					table.insert(out.rows, {
						id = f.uid,
						path = f.path,
						line = f.line,
						by = T.s("review.agent"),
						state = "finding",
						severity = f.severity,
						at = { id = f.uid, path = f.path, line = f.line, diffSide = if string.sub(f.key, 1, 1) == "o" then "LEFT" else "RIGHT", comments = {} },
					})
				end
			end
			table.sort(out.rows, function(a: Listed, b: Listed): boolean
				local x, y = order[a.path] or math.huge, order[b.path] or math.huge
				if x ~= y then
					return x < y
				elseif a.line ~= b.line then
					return (a.line or 0) < (b.line or 0)
				end
				return a.id < b.id
			end)
			return out
		end)
		local function thread_list(): Node
			return ui.show(function(): boolean
				return #listed_threads:get().rows > 0
			end, ui.column {
				id = "pr-review-threads",
				role = "group",
				label = T.s("review.threads"),
				w_full = true,
				shrink = 0,
				rounded = git.RADIUS,
				bg = "$zeron.settings.card",
				border = git.EDGE,
				border_color = "$zeron.settings.edge",
				overflow = "hidden",
				ui.row {
					w_full = true,
					h = "$zeron.size.bar",
					shrink = 0,
					px = "$space.3",
					gap = "$space.2",
					items = "center",
					ui.text { T.t("review.threads"), text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.secondary" },
					ui.text {
						function(): string
							local now = listed_threads:get()
							return if now.n > 0 then T.s("review.threads_of", { open = now.open, n = now.n }) else ""
						end,
						literal = true,
						tabular = true,
						text_size = "$font.size.sm",
						color = "$text.tertiary",
					},
				},
				ui.scroll {
					w_full = true,
					h = function(): number
						return ui.raw(math.min(#listed_threads:get().rows, 8) * (ui.theme.get("zeron.size.row") :: number) + 8, "its rows, eight at most, and the list's padding")
					end,
					ui.each(ui.computed(function()
						return listed_threads:get().rows
					end), function(r: Listed): Node
						local finding = r.state == "finding"
						local place = `{string.match(r.path, "[^/]+$") or r.path}:{r.line or "?"} · {r.by}`
						local state = if finding then T.s(`review.severity.{r.severity}`) else T.s(`review.thread_state.{r.state}`)
						return ui.button {
							class = "pr-review-thread-row",
							label = `{r.path}:{r.line or "?"} · {r.by} · {state}`,
							w_full = true,
							h = "$zeron.size.row",
							px = "$space.2",
							gap = "$space.2",
							items = "center",
							justify = "start",
							rounded = "$radius.md",
							border = 0,
							bg = "#00000000",
							hover = { bg = "$hover" },
							active = { bg = "$pressed" },
							focus = control.ring,
							on_click = function()
								thread_at:set(0)
								for i, t in open_threads(detail:peek()) do
									if t.id == r.id then
										thread_at:set(i)
									end
								end
								reveal(r.at)
							end,
							ui.div { shrink = 0, color = if finding then "$accent" else "$text.tertiary", Icon { name = if finding then "magic-stick" else "chat-round-line", size = 14 } },
							ui.text { place, literal = true, grow = 1, min_w = 0, truncate = true, align = "left", text_size = "$font.size.sm", color = if r.state == "open" or finding then "$text.primary" else "$text.tertiary" },
							ui.text { state, literal = true, shrink = 0, text_size = "$font.size.sm", color = if finding and r.severity ~= "nit" then "$warning" elseif r.state == "open" then "$text.secondary" else "$text.tertiary" },
						}
					end, {
						key = function(r: Listed): string
							return `{r.id}|{r.state}|{r.line or ""}`
						end,
						w_full = true,
						p = "$space.1",
					}),
				},
			})
		end

		-- (PR Review) The next or previous file shown, from the one chosen.
		local function step_file(step: number)
			local d = detail:peek()
			if not d then
				return
			end
			local list = shown_files(d)
			if #list == 0 then
				return
			end
			local at = 0
			for i, f in list do
				if f.path == chosen:peek() then
					at = i
				end
			end
			local i = math.clamp(at + step, 1, #list)
			show_file(list[i].path)
		end
		-- Under an open file's lines, while there's something to say: that it's
		-- still coming, failed, has nothing to show, or was cut short.
		local function foot(f: Changes.File): Node
			return ui.switch(function(): string
				return diff_state(f)
			end, {
				loading = ui.row { gap = "$space.2", items = "center", progress.ProgressRing { size = 14, tone = "neutral", label = T.s("viewer.loading") }, ui.text { T.t("viewer.code.loading"), text_size = "$font.size.sm", color = "$text.tertiary" } },
				failed = ui.row {
					gap = "$space.2",
					items = "center",
					ui.text { T.t("viewer.code.failed"), text_size = "$font.size.sm", color = "$danger" },
					Button { T.t("viewer.try_again"), tone = "ghost", size = "sm", on_click = load_diff },
				},
				empty = ui.row { gap = "$space.3", items = "center", ui.text { T.t("viewer.code.empty"), text_size = "$font.size.sm", color = "$text.tertiary" }, nil },
				cut = ui.row { gap = "$space.3", items = "center", ui.text { T.s("viewer.code.cut", { n = Changes.count(MAX_LINES) }), text_size = "$font.size.sm", color = "$text.tertiary" } },
				ready = ui.div {},
			} :: any)
		end

		-- The way to a file on GitHub, a quiet icon at the end of a diff card's
		-- head (the window's width).
		local function file_link(path: string): Node
			return IconButton {
				icon = "arrow-up-right",
				label = T.s("viewer.code.open_file", { path = path }),
				role = "link",
				size = "sm",
				tone = "quiet",
				on_click = function()
					open_file(path)
				end,
			}
		end

		-- (PR Review) Every thread still open, as the chat is asked to deal
		-- with it: where, the lines, what was said.
		local function fix_items(d: Detail?): { any }
			local out: { any } = {}
			for _, t in (d and d.reviewThreads) or {} do
				if not t.isResolved then
					local side = side_of(t)
					local said_list: { any } = {}
					for _, c in t.comments or {} do
						table.insert(said_list, { login = (c.author and c.author.login) or "ghost", body = c.body or "" })
					end
					table.insert(out, {
						where = `{t.path}:{t.line or t.originalLine or "?"}{if side == "o" then " (old)" else ""}{if t.isOutdated then " (outdated)" else ""}`,
						snippet = if t.line then code_at(t.path, `{side}{t.line}`) else nil,
						lang = string.match(t.path, "%.(%w+)$"),
						comments = said_list,
						question = (t.comments[1] and t.comments[1].body) or "",
					})
				end
			end
			return out
		end
		local function fix_all()
			if review and review.fix_all then
				local items = fix_items(detail:peek())
				if #items > 0 then
					review.fix_all(items)
				end
			end
		end
		-- (Lent to the Ask pane: how many are open, and sending them all.)
		if review and review.attach then
			local lent = {
				unresolved = function(): number
					return unresolved_count(detail:get())
				end,
				fix_all = fix_all,
			}
			ui.after(0, function()
				review.attach(lent)
			end)
		end

		-- (PR Review) Over the Code tab: only what changed since you last
		-- looked; stepping through the threads still open, and the chat
		-- asked to deal with them all; the chat asked to review it.
		local function toolbar(narrow: boolean): Node
			local since_n = function(): number
				local n = 0
				for _ in since:get() or {} do
					n += 1
				end
				return n
			end
			local since_chip = ui.show(function(): boolean
				return since_n() > 0
			end, ui.presence(function(): string
				return tostring(since_only:get())
			end, function(on: string): Node
				return Button {
					function(): string
						return T.s("review.since", { n = since_n() })
					end,
					tone = if on == "true" then "secondary" else "ghost",
					size = "sm",
					on_click = function()
						since_only:set(not since_only:peek())
					end,
					ui.div { w = 6, h = 6, rounded = "$radius.full", bg = "$accent" },
				}
			end))
			local threads_nav = ui.show(function(): boolean
				return #open_threads(detail:get()) > 0
			end, ui.row {
				gap = "$space.1",
				items = "center",
				IconButton {
					icon = "alt-arrow-left",
					label = T.s("review.prev_thread"),
					size = "sm",
					tone = "quiet",
					on_click = function()
						go_thread(-1)
					end,
				},
				ui.text {
					function(): string
						local n = #open_threads(detail:get())
						local i = thread_at:get()
						return if i > 0 and i <= n then T.s("review.thread_of", { i = i, n = n }) else T.s("review.threads_open", { n = n })
					end,
					tabular = true,
					text_size = "$font.size.sm",
					color = "$text.secondary",
				},
				IconButton {
					icon = "alt-arrow-right",
					label = T.s("review.next_thread"),
					size = "sm",
					tone = "quiet",
					on_click = function()
						go_thread(1)
					end,
				},
			})
			local fixing = if review and review.fix_all
				then ui.show(function(): boolean
					return unresolved_count(detail:get()) > 0
				end, Button {
					T.t("review.fix_all"),
					tone = "ghost",
					size = "sm",
					on_click = fix_all,
					Icon { name = "magic-stick", size = 14 },
				})
				else nil
			local reviewing = if review and review.review_code
				then ui.presence(function(): string
					return review.review_state()
				end, function(state: string): Node
					if state == "waiting" then
						return ui.row {
							gap = "$space.2",
							items = "center",
							ProgressRing { size = 14, tone = "neutral", label = T.s("review.reviewing") },
							ui.text { T.t("review.reviewing"), text_size = "$font.size.sm", color = "$text.tertiary" },
						}
					end
					return ui.row {
						gap = "$space.2",
						items = "center",
						if state == "done"
							then ui.text {
								function(): string
									return T.s("review.notes", { n = review.notes:get().count })
								end,
								text_size = "$font.size.sm",
								color = "$text.tertiary",
							}
							else nil,
						Button {
							T.t(if state == "done" then "review.review_again" else "review.review_agent"),
							tone = "ghost",
							size = "sm",
							on_click = function()
								review.review_code()
							end,
							Icon { name = "magic-stick", size = 14 },
						},
					}
				end)
				else nil
			return ui.row {
				id = "pr-review-code-bar",
				w_full = true,
				shrink = 0,
				gap = "$space.2",
				items = "center",
				flex_wrap = narrow,
				since_chip,
				threads_nav,
				fixing,
				ui.div { grow = 1 },
				reviewing,
			}
		end

		-- (PR Review) Your review, not sent yet: how many comments, and
		-- sending them as one (a comment, an approval, changes asked for), or
		-- throwing them away.
		local function review_bar(d: Detail, narrow: boolean): Node
			local verdicts = string.upper(d.state or "OPEN") == "OPEN" and not d.viewerDidAuthor
			local function submit(event: string)
				local list = drafts()
				if #list == 0 or acting:peek() or type(d.id) ~= "string" then
					return
				end
				acting:set("review")
				said:set(nil)
				local threads: { any } = {}
				for _, x in list do
					table.insert(threads, { path = x.path, line = x.line, side = x.side, startLine = x.start_line, startSide = x.start_side, body = x.body })
				end
				pulls.submit_review(d.id, d.headRefOid, event, nil, threads):after(function()
					acting:set(nil)
					set_drafts({})
					load(true)
				end, function(why: any)
					acting:set(nil)
					said:set(reason(why))
				end)
			end
			local function busy(): boolean
				return acting:get() ~= nil
			end
			return ui.show(function(): boolean
				return #drafts() > 0
			end, ui.row {
				id = "pr-review-pending",
				w_full = true,
				min_h = "$zeron.size.two",
				shrink = 0,
				gap = "$space.2",
				items = "center",
				flex_wrap = narrow,
				px = "$space.4",
				py = "$space.1",
				border_sides = { 1, 0, 0, 0 },
				border_color = "$border",
				StatusGlyph { kind = "waiting" },
				ui.text {
					function(): string
						return T.s("review.pending_n", { n = #drafts() })
					end,
					grow = 1,
					min_w = 0,
					truncate = true,
					text_size = "$font.size.sm",
					weight = "$font.weight.medium",
				},
				ui.show(busy, ProgressRing { size = 14, tone = "neutral", label = T.s("review.sending") }),
				Button {
					T.t("review.discard"),
					tone = "ghost",
					size = "sm",
					disabled = busy,
					on_click = function()
						set_drafts({})
					end,
				},
				Button {
					T.t(if verdicts then "review.submit_comment" else "review.submit"),
					tone = if verdicts then "secondary" else "primary",
					size = "sm",
					disabled = busy,
					on_click = function()
						submit("COMMENT")
					end,
				},
				if verdicts
					then Button {
						T.t("viewer.request_changes"),
						tone = "secondary",
						size = "sm",
						disabled = busy,
						on_click = function()
							submit("REQUEST_CHANGES")
						end,
					}
					else nil,
				if verdicts
					then Button {
						T.t("viewer.approve"),
						size = "sm",
						disabled = busy,
						on_click = function()
							submit("APPROVE")
						end,
					}
					else nil,
			})
		end

		-- (PR Review) The keys, a line under the diff (? hides it).
		local function keys_line(): Node
			local function group(keys: { string }, what: string): Node
				local row: { any } = { gap = "$space.1", items = "center" }
				for _, k in keys do
					table.insert(row, Kbd { text = k, size = "sm" })
				end
				table.insert(row, ui.text { T.t(what), text_size = "$font.size.xs", color = "$text.tertiary", pl = "$space.1" })
				return ui.row(row)
			end
			return ui.show(keys_shown, ui.row {
				id = "pr-review-keys",
				w_full = true,
				shrink = 0,
				gap = "$space.4",
				items = "center",
				px = "$space.1",
				group({ "j", "k" }, "keys.files"),
				group({ "n", "p" }, "keys.threads"),
				group({ "v" }, "keys.viewed"),
				group({ "1", "2", "3" }, "keys.tabs"),
				group({ "?" }, "keys.hide"),
			})
		end

		-- Code: the changed files as one list, in their folders, with a filter
		-- and what there is over it. At a pane's width a file opens its diff in
		-- place under its row, threads and all (the list is the one scroll
		-- surface); past SPLIT (PR Review) every file's diff stands beside the
		-- list in one card, one scroll. Both draw only the rows in sight.
		local function code(d: Detail, split: boolean): Node
			local files = files_of(d)
			if #files == 0 then
				return EmptyState { icon = "document", title = T.s("viewer.code.no_files_title"), body = T.s("viewer.code.no_files_body"), size = "sm", fill = true }
			end
			if chosen:peek() == "" then
				-- (PR Review: the first a person wrote, not a lockfile.)
				local first = files[1]
				for _, f in files do
					if not generated(f.path) then
						first = f
						break
					end
				end
				chosen:set(first.path)
				if not split then
					open:set({ [first.path] = true })
				end
			end
			if review and split and next(offered) == nil then
				open_unviewed(files)
			end
			-- (PR Review: the lists show the files changed since you last
			-- looked, when that's chosen; a file's row, hovered, shows it
			-- whole or on GitHub.)
			-- (The pull request as it is now, not as the tab was built: a
			-- push adds files, and its diff says what became of each.)
			local listed = function(): { Changes.File }
				diffs:get()
				return shown_files(detail:get() or d)
			end
			local function trail(f: Changes.File): Node?
				return ui.row { gap = "$zeron.space.hair", items = "center", whole_button(f), file_link(f.path) }
			end
			local after = blocks_under
			local function on_comment(path: string, key: string, line: git.Line, range: { git.Line }?)
				composing_lines:set(range or { line })
				focus_writer = true
				composing:set(`{path}|{key}`)
			end
			local box = if review then viewed_box else nil
			local extra = if review then viewed_count else nil
			if not split then
				return ui.column {
					id = "github-pr-code",
					w_full = true,
					grow = 1,
					min_h = 0,
					gap = "$space.3",
					if review then toolbar(true) else nil,
					Changes.panel {
						files = if review then listed else files,
						filter = filter,
						narrow = true,
						folded = folded,
						open = open,
						lines = lines_of,
						foot = foot,
						foot_when = has_foot,
						after = after,
						on_comment = on_comment,
						ranges = true,
						box = box,
						extra = extra,
						trail = if review then trail else nil,
						reveal = {
							offset = list_offset,
							frame = function()
								return list_frame
							end,
						},
						offset = list_offset,
						on_frame = function(el)
							list_frame = el
						end,
						row_class = "github-file",
					},
				}
			end
			-- PR Review: the files' list (its filter, how many are viewed,
			-- side by side and wrapping) beside every file's diff in one
			-- scroll, each file's row sticking to the top over its lines, its
			-- Viewed box on it. Choosing a file in the list scrolls to it.
			return ui.column {
				id = "github-pr-code",
				w_full = true,
				grow = 1,
				min_h = 0,
				gap = "$space.3",
				if review then toolbar(false) else nil,
				ui.row {
					w_full = true,
					grow = 1,
					min_h = 0,
					gap = "$space.4",
					items = "stretch",
					ui.column {
						w = ui.raw(330, "the file list beside the diff, its head and count on one line"),
						shrink = 0,
						min_h = 0,
						gap = "$space.3",
						Changes.panel {
							files = if review then listed else files,
							filter = filter,
							folded = folded,
							chosen = chosen,
							on_choose = jump,
							box = box,
							extra = extra,
							offset = list_offset,
							row_class = "github-file",
						},
						if review then thread_list() else nil,
					},
					ui.column {
						grow = 1,
						min_w = 0,
						min_h = 0,
						on_resize = function(size)
							pane_h:set(size.h)
						end,
						git.frame {
							fill = true,
							Changes.list {
								id = "pr-review-diff",
								files = if review then listed else files,
								narrow = true,
								columns = 2,
								open = open,
								folded = diff_folded,
								lines = lines_of,
								foot = foot,
								foot_when = has_foot,
								after = after,
								on_comment = on_comment,
								ranges = true,
								box = box,
								trail = if review then trail else function(f: Changes.File): Node?
									return file_link(f.path)
								end,
								reveal = {
									offset = pane_offset,
									frame = function()
										return pane_frame
									end,
								},
								offset = pane_offset,
								on_frame = function(el)
									pane_frame = el
								end,
								row_class = "github-file",
							},
						},
					},
				},
				if review then keys_line() else nil,
			}
		end

		-- The verdicts so far: each reviewer's last word (a verdict over a
		-- comment), with who and when.
		local function verdicts(d: Detail): Node?
			local last: { [string]: Comment } = {}
			local order: { string } = {}
			local reviews = table.clone(d.reviews or {})
			table.sort(reviews, function(a: Comment, b: Comment): boolean
				return (a.submittedAt or a.createdAt or "") < (b.submittedAt or b.createdAt or "")
			end)
			for _, r in reviews do
				local login = (r.author and r.author.login) or T.s("people.someone")
				local s = string.upper(r.state or "")
				local held = last[login]
				if not held then
					table.insert(order, login)
				end
				-- (A comment after a verdict leaves the verdict standing.)
				if not held or s ~= "COMMENTED" or string.upper(held.state or "") == "COMMENTED" then
					last[login] = r
				end
			end
			if #order == 0 then
				return nil
			end
			local rows: { Node } = {}
			for _, login in order do
				local r = last[login]
				local s = string.upper(r.state or "")
				local verdict = if s == "APPROVED" then "approved" elseif s == "CHANGES_REQUESTED" then "changes" elseif s == "PENDING" then "pending" else "commented"
				local said_as = T.s(if s == "APPROVED" then "viewer.verdict.approved" elseif s == "CHANGES_REQUESTED" then "viewer.verdict.changes" elseif s == "DISMISSED" then "viewer.verdict.dismissed" else "viewer.verdict.commented")
				local when = ago(epoch(r.submittedAt or r.createdAt))
				table.insert(rows, Settings.Row {
					label = login,
					description = if when ~= "" then T.s("viewer.verdict.when", { verdict = said_as, when = when }) else said_as,
					lead = people.face(who({ login = login }), 32),
					badge = Badge.Review { state = verdict :: any, size = "sm" },
				})
			end
			return Settings.Group(rows :: any)
		end

		-- Whether you may change the pull request: merge it, close it (its
		-- author may close and reopen their own too).
		local function may_write(d: Detail): boolean
			local p = d.repo and d.repo.permission
			return p == "ADMIN" or p == "MAINTAIN" or p == "WRITE"
		end

		-- What stands between the pull request and its base, as GitHub says
		-- it (`mergeStateStatus`): ready, or what's in the way and what clears
		-- it. Its row, and whether a merge can go now.
		local function standing(d: Detail): (Node, boolean)
			local base = d.baseRefName or "main"
			local m = string.upper(d.mergeStateStatus or "")
			local review = string.upper(d.reviewDecision or "")
			local function row(label: string, description: string, icon: string, tone: string?, control: Node?): Node
				return Settings.Row { label = label, description = description, lead = git.glyph(icon, tone), control = control }
			end
			-- A button beside the row's words, while it's on its way saying so.
			local function act_button(what: string, label: string, busy_label: string, task: () -> any): Node
				return Button {
					function(): string
						return if acting:get() == what then busy_label else label
					end,
					tone = "secondary",
					size = "sm",
					disabled = function(): boolean
						return acting:get() ~= nil
					end,
					on_click = function()
						act(what, task())
					end,
				}
			end
			if d.isDraft or m == "DRAFT" then
				local control = if may_write(d) or d.viewerDidAuthor
					then act_button("ready", T.s("viewer.merge.ready"), T.s("viewer.merge.marking_ready"), function(): any
						return gh.ready(d.id or "", true)
					end)
					else nil
				return row(T.s("viewer.merge.draft_title"), T.s("viewer.merge.draft_body"), "pen", nil, control), false
			elseif string.upper(d.mergeable or "") == "CONFLICTING" or m == "DIRTY" then
				return row(T.s("viewer.merge.conflicts_title", { base = base }), T.s("viewer.merge.conflicts_body", { base = base }), "danger-triangle", "danger"), false
			elseif m == "BEHIND" then
				local control = if may_write(d)
					then act_button("update", T.s("viewer.merge.update"), T.s("viewer.merge.updating"), function(): any
						return gh.update_branch(d.id or "")
					end)
					else nil
				return row(T.s("viewer.merge.behind_title", { base = base }), T.s("viewer.merge.behind_body", { base = base }), "clock-circle", "warning", control), false
			elseif m == "BLOCKED" then
				local why: { string } = {}
				if review == "CHANGES_REQUESTED" then
					table.insert(why, T.s("viewer.merge.why.changes"))
				elseif review == "REVIEW_REQUIRED" then
					table.insert(why, T.s("viewer.merge.why.review"))
				end
				local ci = (d.ci and d.ci.state) or ""
				if ci == "failed" then
					table.insert(why, T.s("viewer.merge.why.check_failed"))
				elseif ci == "pending" then
					table.insert(why, T.s("viewer.merge.why.checks_running"))
				end
				local said = if #why > 0 then table.concat(why, T.s("viewer.merge.why.join")) else T.s("viewer.merge.why.rules")
				return row(T.s("viewer.merge.not_yet_title"), T.s("viewer.merge.not_yet_body", { said = said }), "clock-circle", "warning"), false
			elseif m == "UNKNOWN" or m == "" then
				return row(T.s("viewer.merge.checking_title"), T.s("viewer.merge.checking_body"), "clock-circle", nil), false
			elseif m == "UNSTABLE" then
				return row(T.s("viewer.merge.ready_title"), T.s("viewer.merge.unstable_body"), "check-circle", "warning"), true
			end
			-- Ready: who approved it, and that nothing's in the way.
			local approvers: { string } = {}
			local seen: { [string]: boolean } = {}
			for _, r in d.reviews or {} do
				local login = r.author and r.author.login
				if login and string.upper(r.state or "") == "APPROVED" and not seen[login] then
					seen[login] = true
					table.insert(approvers, login)
				end
			end
			local parts: { string } = {}
			if #approvers > 0 then
				local names = if #approvers == 1 then approvers[1] else table.concat(approvers, T.s("viewer.merge.names_join"), 1, #approvers - 1) .. T.s("viewer.merge.names_last") .. approvers[#approvers]
				table.insert(parts, T.s("viewer.merge.approved_by", { names = names }))
			end
			if ((d.ci and d.ci.state) or "") == "passed" then
				table.insert(parts, T.s("viewer.merge.every_check"))
			end
			table.insert(parts, T.s("viewer.merge.no_conflicts", { base = base }))
			local text = table.concat(parts, T.s("viewer.merge.parts_join"))
			-- (Its first letter raised: the first part starts the sentence.)
			local first = utf8.char(utf8.codepoint(text, 1))
			return row(T.s("viewer.merge.ready_title"), string.upper(first) .. string.sub(text, #first + 1) .. T.s("viewer.merge.ready_end"), "check-circle", "success"), true
		end

		-- The merge section: where it stands, how it goes in, what becomes of
		-- its branch, and the button (the gallery's merge page); closing, and
		-- back to a draft, beside it. Merged or closed, what happened (and,
		-- closed, reopening).
		local function merge_section(d: Detail, narrow: boolean): Node
			local base = d.baseRefName or "main"
			local state = string.upper(d.state or "OPEN")
			-- What GitHub said no to, beside where it was asked.
			local function failure(ml: number?): Node
				return Notice {
					id = "pr-review-merge-problem",
					ml = ml,
					items = function(): { Notice.Item }
						return refused(false)
					end,
					eager = true,
				}
			end
			-- Merged or closed: said as a pull request that's ready is.
			local function stands(o: { icon: string, tone: string?, label: string, body: string, action: Node? }): Node
				return Settings.Section {
					title = T.s("viewer.merge.title"),
					Settings.Group { Settings.Row {
						label = o.label,
						description = o.body,
						lead = git.glyph(o.icon, o.tone),
						control = ui.row { items = "center", gap = "$space.2", failure(), o.action },
					} },
				}
			end
			if d.merged or state == "MERGED" then
				local by = d.mergedBy and d.mergedBy.login
				local when = ago(epoch(d.mergedAt))
				local body = if by and when ~= "" then T.s("viewer.merge.merged_by_when", { by = by, when = when }) elseif by then T.s("viewer.merge.merged_by", { by = by }) elseif when ~= "" then T.s("viewer.merge.merged_when", { when = when }) else T.s("viewer.merge.merged_plain")
				-- (PR Review: undone by a pull request GitHub opens, asked
				-- twice; then that one, here.)
				local revert = if may_write(d) and type(d.id) == "string" and review
					then ui.presence(function(): string
						return if acting:get() == "revert" then "busy" elseif reverting:get() then "sure" else "ask"
					end, function(k: string): Node
						if k == "ask" then
							return ui.row {
								Button {
									T.t("viewer.merge.revert"),
									tone = "ghost",
									size = "sm",
									ml = ui.raw(-10, "a small button's padding"),
									on_click = function()
										reverting:set(true)
									end,
									Icon { name = "restart", size = 14 },
								},
							}
						end
						return ui.row {
							w_full = true,
							gap = "$space.2",
							items = "center",
							ui.text { T.s("viewer.merge.revert_ask", { number = d.number }), literal = true, wrap = true, grow = 1, min_w = 0, text_size = "$font.size.sm", color = "$text.secondary" },
							Button {
								T.t("viewer.cancel"),
								tone = "ghost",
								size = "sm",
								disabled = k == "busy",
								on_click = function()
									reverting:set(false)
								end,
							},
							Button {
								T.t(if k == "busy" then "viewer.merge.reverting" else "viewer.merge.revert_open"),
								size = "sm",
								disabled = k == "busy",
								on_click = function()
									act("revert", gh.revert(d.id or ""), function(pr: any)
										reverting:set(false)
										after_note:set(T.s("viewer.merge.reverted", { number = pr.number }))
										if review.open then
											review.open(pr.url)
										end
									end)
								end,
							},
						}
					end, { w_full = true })
					else nil
				return ui.column {
					id = "github-pr-merge",
					w_full = true,
					gap = "$space.3",
					stands { icon = "git-merge", tone = "success", label = T.s("viewer.merge.merged_title", { number = d.number, base = base }), body = body },
					revert,
					ui.show(function(): boolean
						return after_note:get() ~= nil
					end, ui.text {
						function(): string
							return after_note:get() or ""
						end,
						text_size = "$font.size.sm",
						color = "$text.tertiary",
						wrap = true,
					}),
				}
			elseif state == "CLOSED" then
				local when = ago(epoch(d.closedAt))
				local may = may_write(d) or d.viewerDidAuthor == true
				return ui.column {
					id = "github-pr-merge",
					w_full = true,
					gap = "$space.3",
					stands {
						icon = "close-circle",
						label = T.s("viewer.merge.closed_title"),
						body = if when ~= "" then T.s("viewer.merge.closed_when", { when = when }) else T.s("viewer.merge.closed_plain"),
						action = if may
							then Button {
								T.s("viewer.merge.reopen"),
								tone = "secondary",
								size = "sm",
								disabled = function(): boolean
									return acting:get() ~= nil
								end,
								on_click = function()
									act("reopen", gh.reopen(d.id or ""))
								end,
							}
							else nil,
					},
				}
			end
			local row, can = standing(d)
			local writer = may_write(d)
			-- Under its own title (the Summary's third): where it stands…
			local parts: { Node } = { Settings.Section { title = T.s("viewer.merge.title"), Settings.Group { row } } }
			if writer then
				-- The ways this repository allows, the first chosen unless one
				-- already is.
				local n = d.commitCount or 0
				local options: { any } = {}
				local repo = d.repo or {}
				if repo.squash ~= false then
					table.insert(options, { value = "squash", label = T.s("viewer.merge.squash"), description = T.s("viewer.merge.squash_body", { n = n, base = base }) })
				end
				if repo.merge ~= false then
					table.insert(options, { value = "merge", label = T.s("viewer.merge.merge_commit"), description = T.s("viewer.merge.merge_commit_body") })
				end
				if repo.rebase ~= false then
					table.insert(options, { value = "rebase", label = T.s("viewer.merge.rebase"), description = T.s("viewer.merge.rebase_body", { base = base }) })
				end
				local allowed = false
				for _, o in options do
					allowed = allowed or o.value == method:peek()
				end
				if not allowed and options[1] then
					method:set(options[1].value)
				end
				local how: { any } = {
					ui.column {
						w_full = true,
						px = "$space.4",
						py = "$space.4",
						-- (Chosen ahead, while it can't go in yet: the button alone waits.)
						RadioGroup { value = method, label = T.s("viewer.merge.how"), options = options },
					},
				}
				-- (A fork's branch is the fork's to delete.)
				if not d.isCrossRepository and d.headRefName then
					table.insert(how, Settings.Row {
						label = T.s("viewer.merge.delete_branch"),
						description = T.s("viewer.merge.delete_branch_body", { branch = d.headRefName }),
						control = Switch { value = delete_after, label = T.s("viewer.merge.delete_branch") },
					})
				end
				table.insert(parts, Settings.Section { title = T.s("viewer.merge.how"), Settings.Group(how :: any) })
				-- (PR Review: GitHub merges it once checks and reviews allow,
				-- where the repository lets it; on now, it says by whom.)
				if not d.isDraft and ((d.repo and (d.repo :: any).autoMerge) or (d :: any).autoMerge) and (not can or (d :: any).autoMerge) then
					local auto = (d :: any).autoMerge
					local auto_on = ui.use_state(auto ~= nil)
					table.insert(parts, Settings.Group {
						Settings.Row {
							label = T.s("viewer.merge.auto"),
							description = if auto
								then T.s("viewer.merge.auto_on", { by = auto.by or "?", how = string.lower(auto.method or "squash") })
								else T.s("viewer.merge.auto_body"),
							control = Switch {
								value = auto_on,
								label = T.s("viewer.merge.auto"),
								on_change = function(on: boolean)
									-- (GitHub saying no puts the switch back.)
									if acting:peek() then
										auto_on:set(not on)
										return
									end
									acting:set("auto")
									act_failed:set(nil)
									gh.auto_merge(d.id or "", on, method:peek()):after(function()
										acting:set(nil)
										load(true)
									end, function(why: any)
										acting:set(nil)
										auto_on:set(not on)
										act_failed:set({ what = "auto", why = reason(why) })
									end)
								end,
							},
						},
					})
				end
			end
			-- The button, and closing (and back to a draft) beside it.
			local merge = if writer
				then Button {
					function(): string
						if acting:get() == "merge" then
							return T.s("viewer.merge.merging")
						end
						local m = method:get()
						return T.s(if m == "squash" then "viewer.merge.squash" elseif m == "rebase" then "viewer.merge.rebase" else "viewer.merge.merge_pr")
					end,
					disabled = function(): boolean
						return not can or acting:get() ~= nil
					end,
					w_full = narrow,
					on_click = function()
						local deleting = delete_after:peek() and not d.isCrossRepository
						act("merge", gh.merge(d.url or url, d, method:peek(), deleting), function(result: any)
							if deleting and type(result) == "table" and result.deleted == false then
								after_note:set(T.s("viewer.merge.branch_kept", { branch = d.headRefName, why = result.why or T.s("gh.said_no") }))
							end
						end)
					end,
					Icon { name = "git-merge", size = 16 },
				}
				else nil
			-- The button (the gallery's: alone at the end of the line, full
			-- width at a pane's), what's on its way beside it.
			if merge then
				local busy = ui.show(function(): boolean
					return acting:get() ~= nil
				end, ProgressRing { size = 16, tone = "neutral", label = T.s("viewer.merge.working") })
				if narrow then
					table.insert(parts, ui.row { w_full = true, items = "center", ui.div { grow = 1, min_w = 0, merge }, failure(8), ui.div { ml = "$space.2", busy } })
				else
					table.insert(parts, ui.row { w_full = true, justify = "end", gap = "$space.2", items = "center", failure(), busy, merge })
				end
			end
			return ui.column { id = "github-pr-merge", w_full = true, gap = "$space.4", table.unpack(parts) }
		end

		-- (PR Review) The checks that failed, each with what saying why
		-- takes: its check run, and an Actions job's run and job (its address
		-- names them).
		local function failed_checks(d: Detail): { any }
			local out: { any } = {}
			for _, c in d.statusCheckRollup or {} do
				local _, kind = style(check_status(c))
				if kind == "failing" then
					local link = if c.detailsUrl and c.detailsUrl ~= "" then c.detailsUrl else c.targetUrl
					local run, job = string.match(link or "", "/actions/runs/(%d+)/job/(%d+)")
					local id = (c :: any).id
					local name = if c.name and c.name ~= "" then c.name elseif c.context and c.context ~= "" then c.context else T.s("checks.check")
					table.insert(out, { key = tostring(id or name), id = id, name = name, url = link, run = tonumber(run), job = tonumber(job) })
				end
			end
			return out
		end
		local function set_note(key: string, patch: { [string]: any })
			local all = table.clone(check_notes:peek())
			local n = table.clone(all[key] or {})
			for k, v in patch do
				n[k] = v
			end
			all[key] = n
			check_notes:set(all)
		end
		-- Each failed check's first failure, as its annotations say it (not
		-- "exit code 1" where there's better).
		ui.effect(function()
			local d = detail:get()
			for _, c in (if d then failed_checks(d) else {}) do
				if c.id and not check_notes:peek()[c.key] then
					set_note(c.key, { asked = true })
					pulls.annotations(url, c.id):after(function(list: any)
						local pick: any = nil
						for _, a in (if type(list) == "table" then list else {}) do
							if type(a) == "table" and a.annotation_level == "failure" and type(a.message) == "string" then
								if not pick or (string.match(pick.message, "^Process completed with exit code") and not string.match(a.message, "^Process completed with exit code")) then
									pick = a
								end
							end
						end
						if pick then
							local first = string.match(pick.message, "^%s*([^\n]+)") or pick.message
							if #first > 220 then
								first = string.sub(first, 1, 220) .. "…"
							end
							local at = if type(pick.path) == "string" and pick.path ~= "" and pick.path ~= ".github" then `{pick.path}:{pick.start_line or "?"} · ` else ""
							set_note(c.key, { line = at .. first })
						end
					end, function() end)
				end
			end
		end)
		-- A failed job's log, as far as it says why: asked once, each asking
		-- told when it's here (nil if it couldn't be read).
		local function load_log(c: any, done: ((lines: { string }?) -> ())?)
			if not c.job then
				if done then
					done(nil)
				end
				return
			end
			local n = check_notes:peek()[c.key] or {}
			if n.log then
				if done then
					done(n.log)
				end
				return
			end
			if done then
				log_waiters[c.key] = log_waiters[c.key] or {}
				table.insert(log_waiters[c.key], done)
			end
			if n.log_loading then
				return
			end
			set_note(c.key, { log_loading = true, log_failed = false })
			local function tell(lines: { string }?)
				local waiting = log_waiters[c.key] or {}
				log_waiters[c.key] = nil
				for _, w in waiting do
					w(lines)
				end
			end
			pulls.job_log(url, c.job):after(function(text: string)
				local lines = log_excerpt(text)
				set_note(c.key, { log = lines, log_loading = false })
				tell(lines)
			end, function(why: string)
				set_note(c.key, { log_failed = why, log_loading = false })
				tell(nil)
			end)
		end
		-- Failed checks to the chat, each with what its log said.
		local checks_busy = ui.use_state(false)
		local function fix_checks(list: { any })
			if not review or not review.fix_checks or #list == 0 or checks_busy:peek() then
				return
			end
			checks_busy:set(true)
			local out: { any } = {}
			local left = #list
			for i, c in list do
				local n = check_notes:peek()[c.key] or {}
				out[i] = { name = c.name, url = c.url, line = n.line }
				load_log(c, function(lines: { string }?)
					if lines then
						out[i].log = table.concat(lines, "\n")
					end
					left -= 1
					if left == 0 then
						checks_busy:set(false)
						review.fix_checks(out)
					end
				end)
			end
		end
		local rerunning = ui.use_state({} :: { [string]: string })

		-- (PR Review) The checks that failed and why: each one's first
		-- failure, its log's end, running it again, the chat asked to fix it.
		local function failing_card(d: Detail): Node?
			local list = failed_checks(d)
			if #list == 0 then
				return nil
			end
			local writer = may_write(d)
			local items: { any } = {}
			for _, c in list do
				local key = c.key
				local controls: { any } = { gap = "$space.1", items = "center", shrink = 0 }
				if c.job then
					table.insert(controls, Button {
						function(): string
							return T.s(if logs_open:get()[key] then "checks.hide_log" else "checks.log")
						end,
						tone = "ghost",
						size = "sm",
						on_click = function()
							local now = table.clone(logs_open:peek())
							now[key] = if now[key] then nil else true
							logs_open:set(now)
							if now[key] then
								load_log(c)
							end
						end,
					})
				elseif c.url then
					table.insert(controls, Button {
						T.t("checks.details"),
						tone = "ghost",
						size = "sm",
						on_click = function()
							zeron.open_url(c.url)
						end,
					})
				end
				if c.run and writer then
					table.insert(controls, Button {
						function(): string
							local r = rerunning:get()[key]
							return T.s(if r == "busy" then "checks.rerunning" elseif r == "done" then "checks.rerun_started" else "checks.rerun")
						end,
						tone = "ghost",
						size = "sm",
						disabled = function(): boolean
							return rerunning:get()[key] ~= nil
						end,
						on_click = function()
							local now = table.clone(rerunning:peek())
							now[key] = "busy"
							rerunning:set(now)
							pulls.rerun(url, c.run):after(function()
								local done = table.clone(rerunning:peek())
								done[key] = "done"
								rerunning:set(done)
								ui.after(4000, refresh)
							end, function(why: string)
								local back = table.clone(rerunning:peek())
								back[key] = nil
								rerunning:set(back)
								set_note(key, { why = T.s("checks.rerun_failed", { why = why }) })
							end)
						end,
					})
				end
				if review and review.fix_checks then
					table.insert(controls, Button {
						T.t("review.fix"),
						tone = "secondary",
						size = "sm",
						disabled = function(): boolean
							return checks_busy:get()
						end,
						on_click = function()
							fix_checks({ c })
						end,
						Icon { name = "magic-stick", size = 14 },
					})
				end
				table.insert(items, ui.column {
					w_full = true,
					Settings.Row {
						label = c.name,
						description = function(): string
							local n = check_notes:get()[key] or {}
							return n.why or n.line or T.s("checks.failed_plain")
						end,
						lead = git.glyph("close-circle", "danger"),
						control = ui.row(controls),
					},
					ui.show(function(): boolean
						return logs_open:get()[key] == true
					end, ui.column {
						w_full = true,
						px = "$space.4",
						pb = "$space.4",
						ui.presence(function(): string
							local n = check_notes:get()[key] or {}
							return if n.log then "log" elseif n.log_failed then "failed" else "loading"
						end, function(k: string): Node
							local n = check_notes:peek()[key] or {}
							if k == "log" then
								return git.log(n.log)
							elseif k == "failed" then
								return ui.text { T.s("checks.log_failed", { why = tostring(n.log_failed) }), literal = true, wrap = true, text_size = "$font.size.sm", color = "$danger" }
							end
							return ui.row {
								gap = "$space.2",
								items = "center",
								ProgressRing { size = 14, tone = "neutral", label = T.s("checks.log_loading") },
								ui.text { T.t("checks.log_loading"), text_size = "$font.size.sm", color = "$text.tertiary" },
							}
						end, { w_full = true }),
					}),
				})
			end
			return Settings.Section { title = T.s("checks.failing_title", { n = #list }), Settings.Group(items :: any) }
		end

		-- (PR Review) The stack it stands in: the pull requests under it and
		-- over it, each one press away.
		local function stack_strip(): Node
			return ui.show(function(): boolean
				return #stack:get() > 1
			end, ui.presence(function(): string
				local parts: { string } = {}
				for _, s in stack:get() do
					table.insert(parts, s.url or "")
				end
				return table.concat(parts, ",")
			end, function(): Node
				local row: { any } = { id = "pr-review-stack", w_full = true, flex_wrap = true, gap = "$space.1", items = "center" }
				table.insert(row, ui.text { T.t("review.stack"), text_size = "$font.size.sm", weight = "$font.weight.medium", color = "$text.secondary", pr = "$space.1" })
				for i, s in stack:peek() do
					if i > 1 then
						table.insert(row, ui.text { "→", text_size = "$font.size.sm", color = "$text.tertiary" })
					end
					local here = s.current == true
					local state = if s.isDraft then "draft" else string.lower(s.state or "open")
					table.insert(row, ui.row {
						role = if here then nil else "link",
						focusable = not here,
						cursor = if here then nil else "pointer",
						label = T.s("review.stack_pr", { number = s.number, title = s.title or "" }),
						gap = "$space.1",
						items = "center",
						h = 28,
						px = "$space.2",
						rounded = "$radius.md",
						border = 1,
						border_color = if here then "$accent" else "$border.subtle",
						hover = if here then nil else { bg = "$hover" },
						on_click = if here or not (review and review.open)
							then nil
							else function()
								review.open(s.url)
							end,
						ui.div { shrink = 0, color = `$zeron.pr.{state}`, Icon { name = "pull-request", size = 14 } },
						ui.text { `#{s.number} {s.title or ""}`, literal = true, truncate = true, max_w = 240, text_size = "$font.size.sm", color = if here then "$text.primary" else "$text.secondary" },
					})
				end
				return ui.row(row)
			end, { w_full = true }))
		end

		-- (PR Review) What to do next, first on the page: what's failing and
		-- what's still open (and the chat asked to fix them), else what it
		-- waits for, or that it can go in.
		local function next_step(d: Detail, narrow: boolean): Node?
			if d.merged or string.upper(d.state or "OPEN") ~= "OPEN" then
				return nil
			end
			local failing = failed_checks(d)
			local open_n = unresolved_count(d)
			local parts: { string } = {}
			local buttons: { any } = {}
			local icon, tone = "info-circle", nil :: string?
			local title, body = "", ""
			if #failing > 0 then
				table.insert(parts, T.s("next.failing", { n = #failing }))
				if review and review.fix_checks then
					table.insert(buttons, Button {
						function(): string
							return T.s(if checks_busy:get() then "next.reading_logs" else "next.fix_checks")
						end,
						size = "sm",
						disabled = function(): boolean
							return checks_busy:get()
						end,
						on_click = function()
							fix_checks(failed_checks(d))
						end,
						Icon { name = "magic-stick", size = 14 },
					})
				end
			end
			if open_n > 0 then
				table.insert(parts, T.s("next.threads", { n = open_n }))
				if #open_threads(d) > 0 then
					table.insert(buttons, Button {
						T.t("next.go_threads"),
						tone = "secondary",
						size = "sm",
						on_click = function()
							thread_at:set(0)
							go_thread(1)
						end,
					})
				end
				if review and review.fix_all then
					table.insert(buttons, Button { T.t("review.fix_all"), tone = if #failing > 0 then "secondary" else "primary", size = "sm", on_click = fix_all, Icon { name = "magic-stick", size = 14 } })
				end
			end
			local ci = (d.ci and d.ci.state) or ""
			if #parts > 0 then
				icon, tone = if #failing > 0 then "close-circle" else "danger-triangle", if #failing > 0 then "danger" else "warning"
				title = table.concat(parts, " · ")
				body = T.s(if d.isDraft then "next.then_ready" else "next.then_review")
			elseif d.isDraft then
				icon = "pen"
				title, body = T.s("next.draft_title"), T.s("next.draft_body")
				if may_write(d) or d.viewerDidAuthor then
					table.insert(buttons, Button {
						function(): string
							return if acting:get() == "ready" then T.s("viewer.merge.marking_ready") else T.s("viewer.merge.ready")
						end,
						size = "sm",
						disabled = function(): boolean
							return acting:get() ~= nil
						end,
						on_click = function()
							act("ready", gh.ready(d.id or "", true), nil, true)
						end,
					})
				end
			elseif review_of(d) == "changes" then
				icon, tone = "danger-triangle", "warning"
				title, body = T.s("next.changes_title"), T.s("next.changes_body")
			elseif ci == "pending" then
				icon = "clock-circle"
				title, body = T.s("next.running_title"), T.s("next.running_body")
			elseif review_of(d) == "approved" then
				icon, tone = "check-circle", "success"
				title, body = T.s("next.ready_title"), T.s("next.ready_body")
			else
				icon = "clock-circle"
				title, body = T.s("next.waiting_title"), T.s(if d.viewerDidAuthor then "next.waiting_body_yours" else "next.waiting_body")
				if review and review.review_code and d.viewerDidAuthor then
					table.insert(buttons, Button {
						T.t("review.review_agent"),
						tone = "secondary",
						size = "sm",
						on_click = function()
							tab:set("code")
							review.review_code()
						end,
						Icon { name = "magic-stick", size = 14 },
					})
				end
			end
			local words = ui.column {
				grow = 1,
				min_w = 0,
				gap = "$zeron.space.hair",
				ui.text { title, literal = true, wrap = true, text_size = "$font.size.md", weight = "$font.weight.medium", color = "$text.primary" },
				ui.text { body, literal = true, wrap = true, text_size = "$font.size.sm", color = "$text.secondary" },
			}
			local actions = if #buttons > 0 then ui.row { gap = "$space.2", items = "center", shrink = 0, flex_wrap = narrow, table.unpack(buttons) } else nil
			return ui.column {
				id = "pr-review-next",
				w_full = true,
				gap = "$space.3",
				px = "$space.4",
				py = "$space.3",
				rounded = git.RADIUS,
				-- (Tinted by where it stands: failing, asked of you, ready; plain
				-- while there's only waiting.)
				bg = if tone then `$zeron.tone.{tone}.wash` else material.pick("$zeron.settings.tint", "$zeron.settings.card"),
				border = git.EDGE,
				border_color = if tone then `$zeron.tone.{tone}.edge` else "$zeron.settings.edge",
				if narrow
					then ui.column { w_full = true, gap = "$space.3", ui.row { w_full = true, gap = "$space.3", items = "center", git.glyph(icon, tone), words }, actions }
					else ui.row { w_full = true, gap = "$space.3", items = "center", git.glyph(icon, tone), words, actions },
			}
		end

		-- Summary: where it stands, and the way to say so. A failure is said
		-- once, by the checks block, which then comes first: it is what a
		-- reviewer needs before the description.
		local function summary(d: Detail, narrow: boolean): Node
			local list = checks_of(zeron, d)
			local any_failed = false
			for _, c in list do
				any_failed = any_failed or c.state == "failing"
			end
			local ci = (d.ci and d.ci.state) or ""
			local block = ui.column {
				id = "github-pr-checks",
				w_full = true,
				git.checks_block {
					list = list,
					open = checks_open,
					summary = if #list == 0 then T.s(if ci == "noChecks" then "checks.none" else "checks.unavailable") else nil,
					empty = T.s(if ci == "noChecks" then "checks.none_body" else "checks.unavailable_body"),
				},
			}
			local body = d.body or ""
			local description = Settings.Section {
				title = T.s("viewer.description"),
				git.frame {
					id = "github-pr-description",
					padded = true,
					if string.match(body, "%S") then prose(body, nil, { key = `pr:{url}:body`, view = page_ref, offset = scroll }) else ui.text { T.t("viewer.no_description"), text_size = "$font.size.md", color = "$text.tertiary" },
				},
			}
			-- (PR Review: its stack, what to do next, the checks that failed
			-- and why, the chat's overview, before the description.)
			local first: { any } = { w_full = true, gap = "$space.5" }
			if review then
				if #stack:peek() > 1 then
					table.insert(first, stack_strip())
				end
				local now = next_step(d, narrow)
				if now then
					table.insert(first, now)
				end
				local failing = failing_card(d)
				if failing then
					table.insert(first, failing)
				end
				if review.overview then
					table.insert(first, review.overview())
				end
				if review.ai_review then
					table.insert(first, review.ai_review(function()
						load(true)
					end))
				end
			end
			return ui.column {
				w_full = true,
				gap = "$space.5",
				if #first > 0 then ui.column(first) else nil,
				if any_failed and not review then block else description,
				if any_failed and not review then description else block,
				(function(): Node
					-- (The verdicts, when there are any, over the box: no hole in
					-- the list a section's children are read from.)
					local review: { any } = { title = T.s("viewer.review") }
					local said_so = verdicts(d)
					if said_so then
						table.insert(review, said_so)
					end
					-- (A verdict while it's open, on someone else's: GitHub
					-- takes none on your own.)
					local open = string.upper(d.state or "OPEN") == "OPEN"
					table.insert(review, CommentBox {
						send = comment_on_pr,
						anchor = "github-pr-review",
						narrow = narrow,
						verdict = if open and not d.viewerDidAuthor
							then function(event: string, body: string, failed_with: (why: string) -> ())
								if acting:peek() then
									failed_with(T.s("viewer.busy"))
									return
								end
								acting:set(event)
								gh.review(d.id or "", event, body):after(function()
									acting:set(nil)
									load(true)
								end, function(why: any)
									acting:set(nil)
									failed_with(reason(why))
								end)
							end
							else nil,
						busy = function(): string?
							return acting:get()
						end,
					})
					return Settings.Section(review :: any)
				end)(),
				merge_section(d, narrow),
			}
		end

		-- What a review did, as Zeron's viewer says it.
		local VERB: { [string]: string } = {
			APPROVED = "viewer.activity.verbs.approved",
			CHANGES_REQUESTED = "viewer.activity.verbs.changes",
			COMMENTED = "viewer.activity.verbs.reviewed",
			DISMISSED = "viewer.activity.verbs.dismissed",
		}
		local VERDICT: { [string]: string } = { APPROVED = "approved", CHANGES_REQUESTED = "changes" }

		local function events_of(d: Detail): { git.Event }
			local events: { git.Event } = {}
			-- Review threads' comments: where each sits (a link to it on
			-- GitHub), resolved or not, outdated, a reply (pull_request_detail.rs).
			for _, t in d.reviewThreads or {} do
				for _, c in t.comments or {} do
					local where = { `{t.path}:{t.line or t.originalLine or "?"}`, T.s(if t.isResolved then "viewer.activity.resolved" else "viewer.activity.unresolved") }
					if t.isOutdated then
						table.insert(where, T.s("viewer.activity.outdated"))
					end
					if c.replyTo then
						table.insert(where, T.s("viewer.activity.reply"))
					end
					local at = table.concat(where, T.s("viewer.activity.where_join"))
					local link = c.url
					table.insert(events, {
						kind = "comment",
						at = epoch(c.createdAt) or os.time(),
						who = who(c.author),
						body = c.body or "",
						content = prose(c.body or "", "sm"),
						where = at,
						where_label = T.s("viewer.activity.open_where", { at = at }),
						on_where = if link and link ~= ""
							then function()
								zeron.open_url(link)
							end
							else nil,
					})
				end
			end
			for _, c in d.comments or {} do
				local words = if c.body and c.body ~= "" then prose(c.body, "sm") else nil
				-- (PR Review: its reactions, each to add yours to or take back.)
				local id = c.id
				local groups = (c :: any).reactionGroups
				local reacted = false
				for _, g in groups or {} do
					reacted = reacted or ((g.reactors and tonumber(g.reactors.totalCount)) or 0) > 0
				end
				if review and id and reacted then
					words = ui.column {
						w_full = true,
						gap = "$space.2",
						words,
						Reactions {
							groups = groups,
							picking = function(): boolean
								return false
							end,
							react = function(content: string, on: boolean): any
								return pulls.react(id, content, on)
							end,
							done = function() end,
						},
					}
				end
				table.insert(events, { kind = "comment", at = epoch(c.createdAt) or os.time(), who = who(c.author), body = c.body or "", content = words })
			end
			for _, r in d.reviews or {} do
				local s = string.upper(r.state or "")
				table.insert(events, {
					kind = "review",
					at = epoch(r.submittedAt or r.createdAt) or os.time(),
					who = who(r.author),
					verdict = VERDICT[s] or "commented",
					verb = T.s(VERB[s] or "viewer.activity.verbs.reviewed"),
					body = r.body or "",
					content = if r.body and r.body ~= "" then prose(r.body, "sm") else nil,
				})
			end
			table.sort(events, function(a: git.Event, b: git.Event): boolean
				return a.at < b.at
			end)
			return events
		end

		-- Activity: what was said and decided, in order, and the box to add
		-- to it (production's dock under the list).
		local function activity(d: Detail): Node
			-- What was said, and what you've said that's on its way, at its end.
			local said_now = ui.presence(function(): string
				local n = 0
				for _, e in pending:get() do
					n += if e.kind == "comment" then 1 else 0
				end
				return tostring(n)
			end, function(): Node
				local events = events_of(d)
				for _, e in pending:peek() do
					if e.kind == "comment" then
						table.insert(events, { kind = "comment", at = e.at, who = me(), body = e.body, content = prose(e.body, "sm") })
					end
				end
				if #events == 0 then
					return EmptyState {
						icon = "chat-round-line",
						title = T.s("viewer.activity.empty_title"),
						body = T.s("viewer.activity.empty_body"),
						size = "sm",
					}
				end
				return git.activity(events, { branch = d.headRefName, base = d.baseRefName })
			end, { w_full = true })
			return ui.column {
				id = "github-pr-activity",
				w_full = true,
				gap = "$space.6",
				said_now,
				CommentBox { send = comment_on_pr },
			}
		end

		-- The header's end: ask again, and the pull request on GitHub.
		-- The header's actions: refresh, GitHub, and (yours to change) a
		-- menu of what else can be done to it: a draft marked ready or the
		-- reverse, closing, reopening.
		local function more_menu(d: Detail): Node?
			local p = d.repo and d.repo.permission
			local writer = p == "ADMIN" or p == "MAINTAIN" or p == "WRITE"
			if not (writer or d.viewerDidAuthor) then
				return nil
			end
			local state = string.upper(d.state or "OPEN")
			if d.merged or state == "MERGED" then
				return nil
			end
			local open = ui.use_state(false)
			local trigger = IconButton {
				icon = "more-horizontal",
				label = T.s("viewer.more"),
				size = "sm",
				tone = "quiet",
				lit = open,
				on_click = function()
					open:set(true)
				end,
			}
			local function item(icon: string, label: string, what: string, task: () -> any, danger: boolean?): Node
				-- (Built as the menu opens: whether something's on its way is
				-- read then.)
				return Menu.Row {
					icon = icon :: any,
					label = label,
					danger = danger,
					role = "menuitem",
					disabled = acting:peek() ~= nil,
					on_click = function()
						open:set(false)
						act(what, task(), nil, true)
					end,
				}
			end
			return ui.popover(Glass.style({
				open = open,
				anchor = trigger,
				label = T.s("viewer.more"),
				placement = { side = "bottom", align = "end", offset = 4 },
				w = ui.theme.get("zeron.menu.width") :: number?,
				p = 0,
				gap = 0,
				rounded = "$radius.lg",
				build = function(): Node
					local rows: { Node } = {}
					if state == "CLOSED" then
						table.insert(rows, item("restart", T.s("viewer.menu.reopen"), "reopen", function(): any
							return gh.reopen(d.id or "")
						end))
					else
						if d.isDraft then
							table.insert(rows, item("check-circle", T.s("viewer.menu.ready"), "ready", function(): any
								return gh.ready(d.id or "", true)
							end))
						else
							table.insert(rows, item("pen", T.s("viewer.menu.draft"), "draft", function(): any
								return gh.ready(d.id or "", false)
							end))
						end
						table.insert(rows, item("close-circle", T.s("viewer.menu.close"), "close", function(): any
							return gh.close(d.id or "")
						end, true))
					end
					return Menu.Group(rows :: any)
				end,
			}, "menu"))
		end

		local function actions(d: Detail): Node
			local more = more_menu(d)
			return ui.row {
				gap = "$space.1",
				items = "center",
				shrink = 0,
				-- (PR Review: the page's or the panel's own.)
				if review and review.actions then review.actions(d) else nil,
				IconButton {
					icon = "refresh",
					label = T.s("viewer.refresh"),
					size = "sm",
					tone = "quiet",
					disabled = function(): boolean
						return loading:get()
					end,
					on_click = press,
				},
				IconButton {
					icon = "arrow-up-right",
					label = T.s("viewer.open_github"),
					role = "link",
					size = "sm",
					tone = "quiet",
					on_click = function()
						zeron.open_url(d.url or url)
					end,
				},
				more,
			}
		end

		-- Wide, the page's own bars: one of the pull request, one of its tabs.
		local function bar(p: { [any]: any }): Node
			p.w_full, p.h, p.shrink = true, "$zeron.size.bar", 0
			p.pr, p.gap, p.items = "$space.2", "$space.2", "center"
			p.border_sides, p.border_color = { 0, 0, 1, 0 }, "$border"
			return ui.row(p :: any)
		end
		local function back_button(): Node
			return IconButton { icon = "arrow-left", label = T.s("review.back"), size = "sm", tone = "quiet", on_click = props.back }
		end

		-- Summary and Activity come and go under the tabs.
		local function tab_content(d: Detail, narrow: boolean): Node
			return ui.presence(function(): string
				return tab:get()
			end, function(t: string): Node
				return if t == "activity" then activity(d) else summary(d, narrow)
			end, { w_full = true, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 }, mode = "wait" })
		end

		-- The page for its width (`narrow`, `split`) and its tab: the header,
		-- the tabs and what the tab shows. Code keeps to the panel's height
		-- and scrolls in its parts; the others scroll as one.
		local function page(d: Detail, narrow: boolean, split: boolean, fixed: boolean): Node
			local list = checks_of(zeron, d)
			local passed, n_failed, running = 0, 0, false
			for _, c in list do
				passed += if c.state == "passing" then 1 else 0
				n_failed += if c.state == "failing" then 1 else 0
				running = running or c.state == "running"
			end
			local events = events_of(d)
			local badges: { Node } = {}
			if n_failed > 0 then
				table.insert(badges, Badge.Badge { T.s("home.checks.n_failed", { n = n_failed }), color = "$zeron.checks.failing", icon = "close-circle", size = "md", tooltip = T.s("home.checks.tip", { state = T.s("home.checks.failed"), passed = passed, total = #list }) })
			elseif #list > 0 then
				table.insert(badges, Badge.Checks { state = (if running then "running" else "passing") :: any, passed = passed, total = #list, size = "md" })
			end
			-- (Where its review stands, while there's one to give: merged or
			-- closed, a decision still to come means nothing. A draft says so
			-- in words; the title's badge carries only its number.)
			if state_of(d) == "draft" then
				table.insert(badges, Badge.PullRequest { state = "draft", size = "md" })
			elseif state_of(d) == "open" or review_of(d) ~= "pending" then
				table.insert(badges, Badge.Review { state = review_of(d) :: any, size = "md" })
			end
			-- (PR Review: what's wrong with the page as it stands, among its
			-- badges, on the side with room: read again and GitHub didn't
			-- answer, so it's from before; or GitHub's no to something sent.)
			table.insert(badges, if narrow then #badges + 1 else 1, Notice {
				id = "pr-review-problem",
				h = 20,
				align = if narrow then "start" else "end",
				items = function(): { Notice.Item }
					local list = refused(true)
					local why = said:get()
					if why then
						table.insert(list, {
							title = T.s("viewer.code.send_failed"),
							body = why,
							dismiss = function()
								said:set(nil)
							end,
						})
					end
					local stale = failed:get()
					if stale then
						table.insert(list, {
							tone = "warning",
							title = T.s("review.stale"),
							body = stale,
							action = { label = T.s("viewer.try_again"), on_click = press },
							dismiss = function()
								failed:set(nil)
							end,
						})
					end
					return list
				end,
				eager = function(): boolean
					local stale = failed:get() ~= nil and pressed
					pressed = pressed and not stale
					return stale or said:get() ~= nil or #refused(true) > 0
				end,
			})
			local created = epoch(d.createdAt)
			local head = git.header({
				state = state_of(d),
				number = d.number,
				title = d.title,
				author = who(d.author),
				opened = if created then ago(created) else nil,
				branch = d.headRefName,
				base = d.baseRefName,
				added = d.additions or 0,
				removed = d.deletions or 0,
				actions = actions(d),
			}, narrow)
			-- Its words on the cards' words (the sections' text edge), the
			-- cards hanging past: the header, the first tab's label, the
			-- badges' words.
			local space1 = (ui.theme.get("space.1") :: number?) or 4
			local badge_pad = (ui.theme.get("zeron.space.tight") :: number?) or 6
			if narrow then
				head = ui.div { id = "github-pr-head", w_full = true, px = Settings.inset(), head }
			else
				-- (Cut to one line: their tooltips say them whole.)
				local branches = `{d.headRefName or ""} → {d.baseRefName or ""}`
				head = bar({
					id = "github-pr-head",
					pl = if props.back then "$space.2" else "$space.4",
					if props.back then back_button() else nil,
					FadeText { d.title or "", literal = true, tooltip = Tooltip.of(d.title or ""), min_w = 80, shrink = 1, text_size = "$font.size.lg", weight = "$font.weight.semibold", color = "$text.primary" },
					ui.text { `#{d.number}`, literal = true, shrink = 0, font = "$font.mono", text_size = "$font.size.sm", color = "$text.tertiary" },
					Badge.PullRequest { state = state_of(d) :: any, size = "md" },
					ui.row {
						shrink = 3,
						-- (Under a long title some of the branch stays, and its
						-- base isn't drawn over what follows.)
						min_w = 120,
						gap = "$space.1",
						items = "center",
						font = "$font.mono",
						text_size = "$font.size.sm",
						color = "$text.secondary",
						ui.div { shrink = 0, color = "$text.tertiary", Icon { name = "git-branch", size = 14 } },
						FadeText { d.headRefName or "", literal = true, shrink = 1, tooltip = Tooltip.of(branches) },
						ui.text { `→ {d.baseRefName or ""}`, literal = true, shrink = 0, tooltip = Tooltip.of(branches) },
					},
					Badge.DiffStat { added = d.additions or 0, removed = d.deletions or 0 },
					ui.div { grow = 1 },
					ui.text { `{who(d.author).name} · {if created then ago(created) else ""}`, literal = true, truncate = true, min_w = 0, shrink = 4, text_size = "$font.size.sm", color = "$text.tertiary" },
					actions(d),
				})
			end
			local tabs = ui.div {
				id = "github-pr-tabs",
				w_full = true,
				git.tabs {
					value = tab,
					narrow = narrow,
					inset = Settings.inset(space1),
					trail_inset = Settings.inset(badge_pad),
					options = {
						{ value = "summary", label = T.s("viewer.tabs.summary") },
						{ value = "code", label = T.s("viewer.tabs.code"), count = #(d.files or {}) },
						{ value = "activity", label = T.s("viewer.tabs.activity"), count = #events },
					},
					badges = badges,
				},
			}
			-- The gallery's gutters: a side pane's (4) tighter than the window's (6).
			if not narrow then
				local top = ui.column { w_full = true, shrink = 0, head, ui.div { w_full = true, px = "$space.2", tabs } }
				if fixed then
					return ui.column {
						w_full = true,
						h_full = true,
						top,
						ui.column { w_full = true, grow = 1, min_h = 0, px = "$space.4", pt = "$space.2", pb = "$space.2", gap = "$space.2", code(d, split) },
						if review then review_bar(d, false) else nil,
					}
				end
				return ui.column {
					w_full = true,
					h_full = true,
					top,
					ui.scroll {
						ref = page_ref,
						w_full = true,
						grow = 1,
						min_h = 0,
						offset = scroll,
						ui.column { w_full = true, items = "center", px = "$space.6", pt = "$space.4", pb = "$space.6", ui.column { w_full = true, max_w = 1040, tab_content(d, false) } },
					},
				}
			end
			if fixed then
				return ui.column {
					w_full = true,
					h_full = true,
					ui.column {
						w_full = true,
						grow = 1,
						min_h = 0,
						px = "$space.4",
						pt = "$space.4",
						pb = "$space.4",
						gap = "$space.5",
						head,
						tabs,
						code(d, split),
					},
					if review then review_bar(d, true) else nil,
				}
			end
			return ui.scroll {
				ref = page_ref,
				w_full = true,
				h_full = true,
				offset = scroll,
				fade = { 16, 16 },
				fade_overflow = true,
				-- (The pane's whole width, as the Code tab takes it and the
				-- gallery's pages do: the header and the tabs stand still as
				-- the tabs change.)
				ui.column {
					w_full = true,
					px = "$space.4",
					pt = "$space.4",
					pb = "$space.6",
					gap = "$space.5",
					head,
					tabs,
					tab_content(d, true),
				},
			}
		end

		-- What the tab shows: the pull request as it's being asked for, what
		-- went wrong (and a way to ask again), or its page.
		local PAGES: { [string]: () -> Node } = {
			loading = function(): Node
				return ui.column {
					w_full = true,
					h_full = true,
					items = "center",
					justify = "center",
					gap = "$space.3",
					progress.ProgressRing { size = 20, tone = "neutral", label = T.s("viewer.loading") },
					ui.text { T.t("viewer.loading_pr"), text_size = "$font.size.sm", color = "$text.tertiary" },
				}
			end,
			failed = function(): Node
				return EmptyState {
					icon = "pull-request",
					title = T.s("viewer.failed_title"),
					body = function(): string
						return failed:get() or ""
					end,
					size = "sm",
					action = {
						label = T.s("viewer.try_again"),
						on_click = function()
							load(true)
						end,
					},
					fill = true,
				}
			end,
			-- The page for the width it has and the tab it shows, drawn again
			-- for each version of the pull request.
			ready = function(): Node
				return ui.presence(function(): string
					local w = width:get()
					local narrow = w > 0 and w < NARROW
					local split = w >= SPLIT
					-- (And once the diff is here: the files' statuses are its.)
					-- (The Code tab follows a version in place: its threads read the
					-- pull request as it changes, so a comment lands where it was
					-- written and nothing scrolls.)
					local code = tab:get() == "code"
					-- (And the language shown: its words are built in.)
					local l = locale:get()
					-- (PR Review: and the Summary once its stack is known.)
					local stacked = not code and #stack:get() > 1
					-- (PR Review: a push is another page: its header, checks and
					-- counts are the new head's.)
					local d = detail:get()
					return `{if code then `code:{d and d.headRefOid or ""}` else version:get()}|{narrow}|{split}|{diffs:get() ~= nil}|{if type(l) == "string" then l else "en"}|{stacked}`
				end, function(): Node
					local d = detail:peek()
					if not d then
						return ui.div {}
					end
					local w = width:peek()
					return page(d, w > 0 and w < NARROW, w >= SPLIT, tab:peek() == "code")
				end, { w_full = true, h_full = true })
			end,
		}

		-- (PR Review) Its keys, while focus is in it and not in a box you
		-- type in: 1 2 3 the tabs; j k the files; n p the threads still
		-- open; v a file viewed (and on to the next); ? the keys' line.
		local function on_key(e: any): boolean?
			if e.editing or e.cmd or e.ctrl or e.alt or e.meta or not review then
				return nil
			end
			local k = e.key
			if k == "?" then
				keys_shown:set(not keys_shown:peek())
				return true
			elseif k == "1" or k == "2" or k == "3" then
				tab:set(if k == "1" then "summary" elseif k == "2" then "code" else "activity")
				return true
			elseif k == "n" or k == "p" then
				go_thread(if k == "n" then 1 else -1)
				return true
			end
			if tab:peek() ~= "code" then
				return nil
			end
			if k == "j" or k == "k" then
				step_file(if k == "j" then 1 else -1)
				return true
			elseif k == "v" then
				local path = chosen:peek()
				if path ~= "" then
					local on = not viewed_map:peek()[path]
					set_viewed(path, on)
					if on then
						step_file(1)
					end
				end
				return true
			end
			return nil
		end

		return ui.column {
			class = "github-pr",
			w_full = true,
			h_full = true,
			-- (Its words can be selected and copied, as a chat's can.)
			selectable = true,
			-- (PR Review: a press anywhere in it puts focus here, so its keys
			-- work.)
			focusable = review ~= nil,
			focus = { border = 0 },
			on_key = on_key,
			on_resize = function(size)
				-- (Whole points: a sub-point wobble is no new width. And no
				-- width at all is no width: the panel closing lays its content
				-- out at 0, and the page, built for the last width it had,
				-- stays as it is. Resized on and on, as an edge is dragged,
				-- the width the page is built for (narrow, split: a different
				-- layout, built again whole) is taken once the resizing rests
				-- for a moment, never mid-drag: the text reflows live, the
				-- layout changes once.)
				local w = math.floor(size.w)
				if w <= 0 then
					return
				end
				resized_to = w
				if width:peek() == 0 then
					width:set(w)
					return
				end
				if settle_stop then
					settle_stop()
				end
				settle_stop = ui.after(220, function()
					settle_stop = nil
					if resized_to ~= width:peek() then
						width:set(resized_to)
					end
				end)
			end,
			-- (Nothing to head yet: still a way back.)
			if props.back
				then ui.show(function(): boolean
					return detail:get() == nil or (width:get() > 0 and width:get() < NARROW)
				end, function(): Node
					return bar({ pl = "$space.2", back_button(), ui.text { T.t("review.back"), text_size = "$font.size.md", color = "$text.secondary" } })
				end)
				else nil,
			ui.presence(function(): string
				if detail:get() then
					return "ready"
				end
				return if failed:get() then "failed" else "loading"
			end, function(key: string): Node
				return PAGES[key]()
			end, { w_full = true, grow = 1, min_h = 0 }),
			-- The design system's lightbox, for a picture clicked in what was
			-- said (each plugin's own: it draws over the window).
			Lightbox.Host(),
			-- A link's context menu in what was said (ds/menu_at: the
			-- design system's, this VM's own host).
			MenuAt.Host {},
		}
	end)
end
