local Button = require("@self/button")
local Icon = require("@self/icon")
local control = require("@self/control")
local FadeText = require("@self/fade_text")
local Dropdown = require("@self/dropdown")
local ModelPicker = require("@self/model_picker")
local Switch = require("@self/switch")
local Where = require("@self/where")
local Menu = require("@self/menu")
local IconButton = require("@self/icon_button").IconButton
local status = require("@self/status")
local markdown = require("@self/markdown_edit")
local DropOverlay = require("@self/drop_overlay")
local cargo = require("@self/composer_cargo")
local Lightbox = require("@self/lightbox")
local dock = require("@self/composer_dock")
local ask = require("@self/composer_ask")
local mentions = require("@self/composer_mentions")
local locale = require("@self/locale")
local Tooltip = require("@self/tooltip")
local VoiceWave = require("@self/voice_wave").VoiceWave
local context_usage = require("@self/context_usage")
local TextMetrics = require("@self/composer_metrics")
local Draft = require("@self/draft_text")
local Layout = require("@self/composer_layout")
local ComposerMotion = require("@self/composer_motion")
local EditorMenu = require("@self/editor_menu")
local ComposerAtoms = require("@self/composer_atoms")

export type Usage = context_usage.Usage

export type Device = Where.Device
export type Project = Where.Project
export type Notice = {
	tone: ("neutral" | "info" | "success" | "warning" | "danger")?,
	text: string,
	spinner: boolean?,
	action: string?,
	dismissable: boolean?,
	quiet: boolean?,
	-- Waits with the alerts over the box, not in it.
	deck: boolean?,
}
export type Answer = { values: { string }, text: string }
export type Fixed = Where.Fixed
export type Sizes = { rest: number, target: number, presented: number, active: boolean, ready: boolean, settling: boolean, context: number, foot: number }
export type Props = {
	on_sizes: ((sizes: Sizes) -> ())?,
	value: State<string>,
	placeholder: (string | Message)?,
	send_with: (() -> string)?,
	keep: string?,
	expanded: (boolean | () -> boolean)?,
	snap: State<number>?,
	running: State<boolean>?,
	access: State<string?>?,
	access_auto: (() -> boolean)?,
	plan: State<boolean>?,
	model: State<string?>,
	effort: State<string?>,
	fast: State<boolean>?,
	options: State<{ [string]: string }>?,
	harnesses: { ModelPicker.Harness } | State<{ ModelPicker.Harness }> | () -> { ModelPicker.Harness },
	models: { ModelPicker.Model } | State<{ ModelPicker.Model }> | () -> { ModelPicker.Model },
	models_loading: (() -> boolean)?,
	model_label: (() -> string?)?,
	default_model: (() -> string?)?,
	accounts: ((harness: string, model: string, provider: string?) -> { ModelPicker.Account }?)?,
	account_group: ((harness: string, provider: string?) -> ModelPicker.AccountGroup?)?,
	on_account: ((harness: string, id: string) -> ())?,
	on_accounts_open: (() -> ())?,
	context: (number | () -> number)?,
	usage: (() -> Usage?)?,
	over_art: (() -> boolean)?,
	device: State<string?>?,
	devices: ({ Device } | State<{ Device }> | () -> { Device })?,
	checkout: State<string?>?,
	branch: State<string?>?,
	branches: ({ Dropdown.Item } | State<{ Dropdown.Item }> | () -> { Dropdown.Item })?,
	branches_empty: ((query: string) -> Dropdown.Empty)?,
	branch_fixed: (() -> Fixed?)?,
	on_reach: ((reach: string) -> ())?,
	reach: State<string?>?,
	reach_default: (() -> string?)?,
	work: Where.Work?,
	-- Said elsewhere already (the page's header): no line under the box.
	place_said: (() -> boolean)?,
	on_send: ((text: string) -> ...boolean?)?,
	on_stop: (() -> ())?,
	-- Whether the box has the keyboard, for what says its keys elsewhere.
	has_keys: State<boolean>?,
	on_escape: (() -> boolean)?,
	on_attach: (() -> ())?,
	menus_below: (boolean | () -> boolean)?,
	project: State<string?>?,
	projects: ({ Project } | State<{ Project }> | () -> { Project })?,
	on_new_project: (() -> ())?,

	cargo: State<{ cargo.Item }>?,
	on_remove_cargo: ((id: string) -> ())?,
	on_retry_cargo: ((id: string) -> ())?,
	on_open_cargo: ((id: string) -> ())?,
	atoms: State<{ ComposerAtoms.AtomEntry }>?,
	cargo_chip: ((item: cargo.Item) -> ComposerAtoms.ChipSpec?)?,
	on_paste_text: ((text: string) -> boolean)?,
	on_paste_image: (() -> boolean)?,
	on_files: ((files: { any }) -> ())?,
	dropping: State<boolean>?,

	queue: State<{ dock.Queued }>?,
	can_steer: (boolean | () -> boolean)?,
	turn_running: (() -> boolean)?,
	on_queue_send: ((id: string) -> ())?,
	on_queue_edit: ((id: string) -> ())?,
	on_queue_remove: ((id: string) -> ())?,
	on_queue_reorder: ((from: number, to: number) -> ())?,
	on_queue_save: ((id: string) -> ())?,
	on_queue_cancel: ((id: string) -> ())?,
	todos: State<{ dock.Todo }>?,
	on_dismiss_todos: (() -> ())?,
	tasks: State<{ dock.Task }>?,
	on_stop_task: ((id: string) -> ())?,
	on_stop_all: (() -> ())?,
	on_open_task: ((id: string) -> ())?,
	on_answer_task: ((task: string, answer: string) -> ())?,
	tray: State<dock.Tray?>?,
	alerts: State<{ dock.Alert }>?,
	on_alert_action: ((id: string) -> ())?,
	on_dismiss_alert: ((id: string) -> ())?,

	question: State<ask.Question?>?,
	chosen: State<{ [string]: boolean }>?,
	on_pick: ((value: string) -> ())?,
	on_answer: ((answer: Answer) -> ())?,
	on_back: (() -> ())?,
	on_close_question: (() -> ())?,
	approval: State<ask.Approval?>?,
	on_approve: ((scope: "once" | "always") -> ())?,
	on_deny: (() -> ())?,
	on_instead: ((text: string) -> ...boolean?)?,
	can_always: (boolean | () -> boolean)?,

	notice: State<Notice?>?,
	on_notice_action: (() -> ())?,
	on_dismiss_notice: (() -> ())?,
	dictating: State<boolean>?,
	on_dictate: (() -> ())?,
	on_cancel_dictation: (() -> ())?,
	dictation: any?,
	disabled: (boolean | () -> boolean)?,
	-- What the chat runs as isn't known yet: its controls hold their shape and nothing is sent.
	unknown: State<boolean>?,
	-- Why nothing can be sent as it stands, nil when it can: Send is off, and says so.
	blocked: State<string?>?,
	mentions: any?,
	narrow: (() -> boolean)?,
	focus: State<number>?,
	toolbar_id: string?,
	drop_overlay: boolean?,
	open_model: State<number>?,
	model_open: State<boolean>?,
	mention_enabled: ((trigger: string) -> boolean)?,
	on_mention: ((item: any, trigger: string, token: string) -> ())?,
	mention_empty: { [string]: string }?,
	draft_key: (() -> any)?,
	mention_sections: { [string]: { { id: string, label: any } } }?,
}

local BRANCH_MIN = 156
local BRANCH_KEEP, PLACE_CHROME = 72, 50
local PROJECT_MIN, PROJECT_MAX, BRANCH_FLOOR = 44, 140, 36
local DEVICE_KEEP, DEVICE_MIN = 72, 36
local PLACE_CHEVRON = 14
local CHIP_H, CHIP_RADIUS = 24, "$radius.md"
type Folded = { level: number, access_at: { [string]: number }, model_at: { [string]: number }? }
local BAR_GAP = 4
local FOCUS_RING = 3
local FOOT_SIDES = 8
local CONTROL = 28
local function head_gap(): number
	local v = ui.theme.get("zeron.composer.chip.below")
	return if type(v) == "number" then v else 8
end
local NARROW = 480
local NAME_ROLLS = 500
local ENTER_SETTLES = require("@self/composer_ask").ENTER_SETTLES
local VOICE_LIMIT, VOICE_WARN = 60, 10

local function read<T>(v: T | () -> T): T
	return if type(v) == "function" then (v :: () -> T)() else v :: T
end

local function worded(t: { [string]: any }, words: { [string]: string }): any
	local out = table.clone(t)
	for field, key in words do
		out[field] = locale.s(key)
	end
	return out
end

local function ACCESS(auto: boolean, chosen: string?): { Dropdown.Item }
	local items = {
		worded({ value = "supervised", icon = "access-supervised" }, { label = "ds.composer.access.supervised" }),
		worded({ value = "edits", icon = "access-edits" }, { label = "ds.composer.access.edits" }),
	}
	if auto or chosen == "auto" then
		table.insert(items, worded({ value = "auto", icon = "shield-check", disabled = not auto }, {
			label = if auto then "ds.composer.access.auto" else "ds.composer.access.auto_unavailable",
		}))
	end
	table.insert(items, worded({ value = "full", icon = "access-full" }, { label = "ds.composer.access.full" }))
	return items
end

local function access_hint(mode: string?, auto: boolean): string
	if mode == "auto" and not auto then
		return locale.s("ds.composer.access.auto_unavailable_hint")
	end
	return if mode == "supervised" or mode == "edits" or mode == "auto" or mode == "full"
		then locale.s(`ds.composer.access.{mode}_hint`)
		else ""
end

local function plan_row(plan: State<boolean>, over: State<string?>): Node
	local row: ContainerProps = {
		on_click = function()
			plan:toggle()
		end,
		on_hover = function(inside: boolean)
			if inside then
				over:set("plan")
			elseif over:peek() == "plan" then
				over:set(nil)
			end
		end,
		Menu.glyph("map-arrow-right"),
		FadeText { locale.t("ds.composer.plan.mode"), text_size = "$font.size.md", color = "$text.primary", grow = 1 },
		Switch { value = plan, label = locale.t("ds.composer.plan.mode") :: any },
	}
	Menu.look(row)
	return ui.row(row)
end

local function ring(used: number | () -> number, usage: (() -> Usage?)?, side: () -> string): Node
	local function fraction(): number
		if usage then
			return context_usage.fraction(usage()) or 0
		end
		return math.clamp(if type(used) == "function" then used() else used, 0, 1)
	end
	local function build(at: string?): Node
		return ui.row {
			id = "composer-context",
			h = CHIP_H,
			px = "$zeron.space.tight",
			gap = "$space.1",
			items = "center",
			rounded = CHIP_RADIUS,
			hover = { bg = "$hover" },
			focusable = usage ~= nil,
			focus = control.ring,
			label = locale.t("ds.composer.context_used"),
			tooltip = if usage then context_usage.Card { usage = usage } else nil,
			tooltip_placement = if at then { side = at, align = "end", offset = 8 } else nil,
			tooltip_delay = 150,
			context_usage.Ring { fraction = fraction, size = 16 },
			ui.text {
				function(): string
					return locale.s("ds.composer.context.percent", { n = math.floor(fraction() * 100 + 0.5) })
				end,
				tabular = true,
				text_size = "$font.size.sm",
				color = function(): string
					local f = fraction()
					return if f >= 0.75 then context_usage.ink(f) else "$text.tertiary"
				end,
			},
		}
	end
	if not usage then
		return build(nil)
	end
	return ui.presence(side, build)
end

local VOICE = ui.shader([[
fn fill(input: FillInput) -> vec4<f32> {
 let ink = input.params[0];
 let n = floor(input.size.x / 4.0);
 let x = input.p.x / input.size.x * n;
 let i = floor(x);
 let fx = fract(x);
 if (fx < 0.2 || fx > 0.8) { return vec4(0.0); }
 let t = input.time;
 let a1 = 0.5 + 0.5 * sin(i * 1.71 + t * 7.3);
 let a2 = 0.5 + 0.5 * sin(i * 0.37 - t * 2.9 + 1.3);
 let env = 0.55 + 0.45 * sin(t * 1.9 + i * 0.11);
 let h = 0.12 + 0.88 * a1 * a2 * env;
 let y = abs(input.p.y / input.size.y - 0.5) * 2.0;
 let a = clamp((h - y) * input.size.y * 0.5 * input.scale, 0.0, 1.0);
 return vec4(ink.rgb, ink.a * a);
}
]], { fps = 30 })

local lightboxes = 0

return ui.component(function(props: Props): Node
	local TRAY_GAP, TRAY_TUCK = "zeron.space.tight", 24
	local function tray_gap(): number
		local _ = ui.theme.current:get()
		return (ui.theme.get(TRAY_GAP) :: number?) or 6
	end
	local function tray_h(): number
		return CHIP_H + tray_gap() * 2 + TRAY_TUCK
	end
	local value = props.value
	local running = props.running
	local spoken = props.dictation
	if spoken then
		props.dictating, props.on_cancel_dictation = spoken.dictating, spoken.cancel
	end
	local field = if spoken then spoken.editor else ui.ref()
	local pill = ui.ref()

	local function kept<T>(key: string, initial: T): State<T>
		return if props.keep then ui.state(`composer:{props.keep}:{key}`, initial) else ui.use_state(initial)
	end
	local pill_w = kept("pill_w", 0)
	local metrics = TextMetrics.use {
		value = value,
		keep = props.keep,
		editor = field,
		width = function(peek: boolean?): number
			return Layout.measurement(if peek then pill_w:peek() else pill_w:get()).width
		end,
		estimate = function(line_height: number): Layout.Sample?
			local line = ui.theme.get("zeron.composer.line")
			if type(line) == "number" and math.abs(line - line_height) > 0.01 then
				return nil
			end
			local capped = Layout.capped_lines(line_height)
			return Layout.estimate_lines(1 + #value:find("\n", { limit = capped - 1 }), line_height)
		end,
	}
	local head_h_seen = kept("head_h", 0)
	local footer_w = kept("footer_w", 0)
	local bar_w = kept("bar_w", 0)
	local right_w = kept("right_w", 0)
	local controls_w = kept("controls_w", 0)
	local model_w = kept("model_w", 0)
	local access_w = kept("access_w", 0)
	local name_w = kept("name_w", 0)
	local branch_w = kept("branch_w", 0)
	local device_w = kept("device_w", 0)
	local place_known = kept("place_known", false)
	local folded = kept("fold", { level = 0, access_at = {} } :: Folded)
	local function measure(into: State<number>, axis: "w" | "h"): (size: Size, _el: Element) -> ()
		return function(size: Size, _el: Element)
			local v = if axis == "w" then size.w else size.h
			if math.abs(into:peek() - v) >= 0.5 then
				into:set(v)
			end
		end
	end

	local function place_measures(name: number, branch: number, device: number)
		if math.abs(name_w:peek() - name) >= 0.5 then
			name_w:set(name)
		end
		if math.abs(device_w:peek() - device) >= 0.5 then
			device_w:set(device)
		end
		if math.abs(branch_w:peek() - branch) >= 0.5 then
			branch_w:set(branch)
		end
		if not place_known:peek() then
			place_known:set(true)
		end
	end

	local function has_text(): boolean
		return Draft.has_text(value)
	end
	local function disabled(): boolean
		return read(props.disabled) == true
	end
	local function unknown(): boolean
		return props.unknown ~= nil and props.unknown:get()
	end
	local function access_blocked(): boolean
		return props.access ~= nil
			and props.access_auto ~= nil
			and props.access:get() == "auto"
			and not props.access_auto()
	end
	-- What Send says when it's off for a reason.
	local function send_blocked(): string?
		if access_blocked() then
			return locale.s("ds.composer.send_auto_unavailable")
		end
		return if props.blocked then props.blocked:get() else nil
	end
	local function dictating(): boolean
		return props.dictating ~= nil and props.dictating:get()
	end
	local function question(): ask.Question?
		return if props.question then props.question:get() else nil
	end
	local function approval(): ask.Approval?
		return if props.approval then props.approval:get() else nil
	end
	local function asking(): boolean
		return question() ~= nil or approval() ~= nil
	end
	local function has_cargo(): boolean
		return props.cargo ~= nil and #props.cargo:get() > 0
	end
	local function picked(): number
		local n = 0
		if props.chosen then
			for _, on in props.chosen:get() do
				if on then
					n += 1
				end
			end
		end
		return n
	end
	local function can_answer(): boolean
		return picked() > 0 or has_text()
	end
	local function answer()
		local q = question()
		if not q or not can_answer() then
			return
		end
		local values: { string } = {}
		if props.chosen then
			for _, o in q.options do
				if props.chosen:peek()[o.value] then
					table.insert(values, o.value)
				end
			end
		end
		if props.on_answer then
			props.on_answer({ values = values, text = value:peek() })
		end
		value:set("")
	end
	local function editing_at(): number?
		if props.queue then
			for i, q in props.queue:get() do
				if q.editing then
					return i
				end
			end
		end
		return nil
	end
	-- What is asked, by its request: a page turned isn't another ask.
	local asked = ui.computed(function(): string?
		local a: any = question() or approval()
		return if a then a.request or "" else nil
	end)
	-- A key already on its way when the ask came was meant for something else: a message to queue,
	-- a run to stop. It isn't an answer.
	local fresh_until = 0
	ui.effect(function()
		fresh_until = if asked:get() then ui.now() + ENTER_SETTLES else 0
	end)
	local function just_asked(): boolean
		return ui.now() < fresh_until
	end
	local function send()
		if props.unknown and props.unknown:peek() then
			return
		end
		if spoken and spoken.before_send() then
			return
		end
		local text = value:peek()
		-- A queued message being edited is saved, whatever is asked meanwhile. (Saving puts the
		-- draft it stood in for back.)
		local at = editing_at()
		if at and props.queue and props.on_queue_save then
			props.on_queue_save(props.queue:peek()[at].id)
			return
		elseif asking() and just_asked() then
			return
		end
		if question() then
			answer()
			return
		elseif approval() then
			-- Words said over an approval turn it down and go to the agent
			-- instead: they're never the approval itself.
			if string.find(text, "%S") and props.on_instead and props.on_instead(text) ~= true then
				value:set("")
			end
			return
		end
		if not string.find(text, "%S") and not has_cargo() then
			return
		end
		if access_blocked() then
			return
		end
		-- (True: the draft was dealt with there.)
		if not props.on_send or props.on_send(text) ~= true then
			value:set("")
		end
	end
	if spoken then
		spoken.send = send
	end
	local function stopping(): boolean
		return running ~= nil and running:get() and not has_text() and not has_cargo() and not asking() and not dictating()
	end

	-- An approval taken by Enter: only from an empty draft, and not by an
	-- Enter already on its way when it was asked, or that ends some typing.
	local quiet_from = 0
	local function busy_typing()
		quiet_from = ui.now() + ENTER_SETTLES
	end
	ui.effect(function()
		local _ = approval(), value:get()
		busy_typing()
	end)
	local function approve_by_key(): boolean
		if has_text() or has_cargo() or editing_at() or not props.on_approve or just_asked() or ui.now() < quiet_from then
			return false
		end
		props.on_approve("once")
		return true
	end

	local focused = props.has_keys or ui.use_state(false)
	local function note(): Notice?
		local n = if props.notice then props.notice:get() else nil
		return if n and not n.deck then n else nil
	end
	local function headed(): boolean
		return asking() or has_cargo() or note() ~= nil or editing_at() ~= nil
	end

	local m = mentions.use {
		field = field,
		value = value,
		atoms = props.atoms,
		sources = props.mentions or {},
		enabled = props.mention_enabled,
		empty = props.mention_empty,
		on_choose = props.on_mention,
		key = props.draft_key,
		sections = props.mention_sections,
		in_view = function(): boolean
			return (pill_w:get() or 0) > 0
		end,
	}
	if props.atoms then
		local atoms_state = props.atoms
		ComposerAtoms.bind_editor(atoms_state, field)
		ui.effect(function()
			local _ = ui.theme.current:get()
			local cur = ComposerAtoms.live(atoms_state)
			if #cur > 0 then
				atoms_state:set(ComposerAtoms.restyle(cur))
			end
		end)
	end
	if props.focus then
		local focus = props.focus
		ui.effect(function()
			if focus:get() <= 0 then
				return
			end
			local el = field:peek()
			if el then
				el:focus()
				local n = #value:peek()
				el:set_selection_bytes(n, n)
			end
		end)
	end

	local narrow = props.narrow or function(): boolean
		local w = pill_w:get()
		return (if w > 0 then w else 1000) < NARROW
	end

	local function layout_input(): Layout.Input
		local _ = ui.theme.current:get()
		return {
			width = pill_w:get(),
			sample = metrics.sample:get(),
			header_height = head_h_seen:get(),
			header_gap = head_gap(),
			open = read(props.expanded) == true,
			headed = headed(),
		}
	end
	local target_geometry = ui.use_state(Layout.calculate(layout_input()))
	ui.effect(function()
		local next = Layout.calculate(layout_input())
		if not Layout.same_target(target_geometry:peek(), next) then
			target_geometry:set(next)
		end
	end)
	ui.effect(function()
		local w = pill.width
		if w ~= nil and math.abs(pill_w:peek() - w) >= 0.5 then
			pill_w:set(w)
		end
	end)
	local settlement = ui.computed(function()
		local metrics_now = metrics.result:get()
		local actual = pill.height
		return { revision = metrics_now.revision,
			status = if metrics_now.status == "ready" and actual ~= nil
				and math.abs(actual - target_geometry:get().height) < 0.5 then "ready" else "pending" }
	end)
	local transition = ComposerMotion.use(target_geometry, props.snap, settlement)
	local frame_geometry = transition.frame
	local editor_height = ui.computed(function(): number
		return ComposerMotion.editor_height(frame_geometry:get(), transition.destination:get(), metrics.pending:get())
	end)

	local function presented(select: (Layout.Geometry) -> number): () -> number
		return function(): number
			return select(frame_geometry:get())
		end
	end

	local attach = ui.show(dictating, IconButton {
		icon = "close",
		size = "lg",
		label = locale.t("ds.composer.cancel_dictation"),
		on_click = props.on_cancel_dictation,
	}, IconButton {
		icon = "plus",
		size = "lg",
		label = locale.t("ds.composer.attach"),
		disabled = disabled,
		on_click = props.on_attach,
	})
	local function side(): string
		local below = props.menus_below
		local on = if type(below) == "function" then below() else below == true
		return if on then "bottom" else "top"
	end
	-- Said elsewhere, there's no line under the box, and the context ring stands in its bar.
	local function place_said(): boolean
		return props.place_said ~= nil and props.place_said()
	end
	local function usage_known(): boolean
		local u = if props.usage then props.usage() else nil
		return u ~= nil and u.window ~= nil and u.window > 0
	end
	local function left_fold(lv: number): number
		return math.clamp(lv - 1, 0, 3)
	end
	local function model_fold(lv: number): number
		return if lv == 0 then 0 elseif lv >= 5 then 2 else 1
	end
	local function where_min(lv: number): number
		if not place_known:get() then
			return BRANCH_MIN
		end
		local n, b, d = name_w:get(), branch_w:get(), device_w:get()
		if lv >= 2 then
			return PLACE_CHROME + math.min(n, PROJECT_MIN) + math.min(b, BRANCH_FLOOR) + math.min(d, DEVICE_MIN + PLACE_CHEVRON)
		end
		return PLACE_CHROME + math.min(n, PROJECT_MAX) + math.min(b, BRANCH_KEEP) + math.min(d, DEVICE_KEEP + PLACE_CHEVRON)
	end
	local function where_folded(): boolean
		local f, r = footer_w:get(), right_w:get()
		return f > 0 and place_known:get() and f - r - FOOT_SIDES < where_min(2)
	end
	local was = folded:peek()
	local access_at: { [number]: number } = {}
	for k, v in was.access_at do
		access_at[tonumber(k) :: number] = v
	end
	local model_at: { [number]: number } = {}
	for k, v in was.model_at or {} do
		model_at[tonumber(k) :: number] = v
	end
	local model_says: string? = nil
	local access_mode: string? = nil
	local rolled = false
	local level = was.level
	local tried = ui.use_state(0)
	local retry = false
	local burst_steps = 0
	local burst_f = 0
	local reset_pending = false
	local fold = ui.computed(function(): number
		tried:get()
		local f, c, m = bar_w:get(), controls_w:get(), model_w:get()
		if f <= 0 or m <= 0 then
			return level
		end
		local a = if props.access then access_w:get() else 0
		if props.access and a <= 0 then
			return level
		end
		local says = `{props.model:get()}/{props.effort:get()}`
		if says ~= model_says then
			if model_says ~= nil then
				table.clear(model_at)
			end
			model_says = says
		end
		-- A mode's name has its own width, so another mode's says nothing of it.
		local mode = `{if props.access then props.access:get() else ""}/{props.plan ~= nil and props.plan:get() == true}`
		if mode ~= access_mode then
			if access_mode ~= nil then
				table.clear(access_at)
				rolled = true
			end
			access_mode = mode
		end
		access_at[math.min(left_fold(level), 2)] = a
		model_at[model_fold(level)] = m
		local room = f - CONTROL - c - BAR_GAP * (if props.access then 3 else 2)
		local function needs(lv: number): number?
			local left = left_fold(lv)
			local access_w = access_at[math.min(left, 2)]
			local chip_w = model_at[model_fold(lv)]
			if (props.access and access_w == nil) or chip_w == nil then
				return nil
			end
			return (access_w or 0) + chip_w
		end
		local next = 5
		for lv = 0, 4 do
			local need = needs(lv)
			if need == nil or need + (if lv < level then 8 else 0) <= room then
				next = lv
				break
			end
		end
		if math.abs(f - burst_f) > 1 then
			burst_steps = 0
			burst_f = f
		end
		if next ~= level then
			burst_steps += 1
			if burst_steps >= 4 and next < level then
				next = level
			end
		end
		if next ~= level and needs(next) == nil then
			retry = true
		end
		level = next
		return level
	end)
	-- Names roll over as they change, so what was measured then is looked at once more when they
	-- rest. (What this follows never comes from the fold itself: it can't go round.)
	local settling: (() -> ())? = nil
	ui.effect(function()
		local _ = bar_w:get(), controls_w:get(), props.model:get(), props.effort:get(), if props.access then props.access:get() else nil, if props.plan then props.plan:get() else nil
		if settling then
			settling()
		end
		settling = ui.after(NAME_ROLLS, function()
			settling = nil
			if rolled then
				rolled = false
				table.clear(access_at)
			end
			burst_steps = 0
			tried:set(tried:peek() + 1)
		end)
	end)
	ui.on_cleanup(function()
		if settling then
			settling()
		end
	end)
	ui.effect(function()
		local now = fold:get()
		if burst_steps > 0 and not reset_pending then
			reset_pending = true
			ui.after(0, function()
				burst_steps = 0
				reset_pending = false
			end)
		end
		if retry then
			retry = false
			ui.after(16, function()
				tried:set(tried:peek() + 1)
			end)
		end
		local prev = folded:peek()
		local same = prev.level == now
		if same then
			for k, v in access_at do
				if prev.access_at[tostring(k)] ~= v then
					same = false
					break
				end
			end
		end
		if same then
			for k in prev.access_at do
				if access_at[tonumber(k) :: number] == nil then
					same = false
					break
				end
			end
		end
		if same then
			local pm = prev.model_at or {}
			for k, v in model_at do
				if pm[tostring(k)] ~= v then
					same = false
					break
				end
			end
			if same then
				for k in pm do
					if model_at[tonumber(k) :: number] == nil then
						same = false
						break
					end
				end
			end
		end
		if same then
			return
		end
		local at: { [string]: number } = {}
		for k, v in access_at do
			at[tostring(k)] = v
		end
		local chip_at: { [string]: number } = {}
		for k, v in model_at do
			chip_at[tostring(k)] = v
		end
		folded:set { level = now, access_at = at, model_at = chip_at }
	end)

	local model = ui.presence(side, function(at: string): Node
		return ModelPicker {
			model = props.model,
			effort = props.effort,
			fast = props.fast,
			options = props.options,
			harnesses = props.harnesses :: any,
			models = props.models :: any,
			loading = function(): boolean
				return unknown() or (props.models_loading ~= nil and props.models_loading())
			end,
			model_label = props.model_label,
			default_model = props.default_model,
			accounts = props.accounts,
			account_group = props.account_group,
			on_account = props.on_account,
			on_accounts_open = props.on_accounts_open,
			placement = { side = at, align = "end", offset = 6 },
			open_with = props.open_model,
			showing = props.model_open,
			fold = function(): number
				return model_fold(fold:get())
			end,
		}
	end)

	local access: Node? = nil
	if props.access then
		local mode = props.access
		local plan = props.plan
		local lit = ui.use_state(nil :: string?)
		local over = ui.use_state(nil :: string?)
		local function offers_auto(): boolean
			return props.access_auto ~= nil and props.access_auto()
		end
		access = ui.presence(side, function(at: string): Node
			return Dropdown {
				fold = function()
					return math.min(left_fold(fold:get()), 2)
				end,
				accent = if plan
					then function()
						return plan:get()
					end
					else nil,
				value = mode,
				loading = if props.unknown then unknown else nil,
				-- (Another chat's mode is there at once, it doesn't roll in.)
				roll_in_panel = true,
				items = function(): { Dropdown.Item }
					local chosen = mode:get()
					return ACCESS(offers_auto(), chosen)
				end,
				trailing_item = function(item: Dropdown.Item, is_lit: () -> boolean): Node
					ui.effect(function()
						if is_lit() then
							lit:set(item.value)
						end
					end)
					return Menu.check(function(): boolean
						return mode:get() == item.value
					end)
				end,
				tone = "chip",
				label = locale.t("ds.composer.access.label") :: any,
				search = false,
				width = 300,
				detail = if plan
					then function()
						return if plan:get() then locale.s("ds.composer.plan.short") else ""
					end
					else nil,
				trail = Icon { name = "alt-arrow-down", size = 12 },
				extra = ui.column {
					w_full = true,
					gap = "$space.1",
					if plan then plan_row(plan, over) else nil,
					if plan then Menu.Rule() else nil,
					ui.text {
						function(): string
							if over:get() == "plan" then
								return locale.s("ds.composer.plan.hint")
							end
							return access_hint(lit:get() or mode:get(), offers_auto())
						end,
						id = "composer-access-hint",
						px = "$space.2",
						py = "$space.1",
						min_h = 40,
						wrap = true,
						text_size = "$font.size.sm",
						line_height = "$font.line.sm",
						color = "$text.secondary",
					},
				},
				placement = { side = at, align = "start", offset = 6 },
			}
		end)
	end
	local mic = ui.show(dictating, IconButton {
		size = "lg",
		lit = true,
		label = locale.t("ds.composer.stop_dictating"),
		on_click = props.on_dictate,
		Icon { name = "stop", size = 14 },
	}, IconButton {
		icon = "microphone",
		size = "lg",
		label = locale.t("ds.composer.dictate"),
		disabled = disabled,
		on_click = props.on_dictate,
	})
	local function queues(): boolean
		return running ~= nil and running:get() and not asking()
	end
	local function send_says(): string
		if approval() then
			return locale.s("ds.composer.deny_and_send")
		elseif question() then
			return locale.s("ds.composer.submit")
		end
		return locale.s(if queues() then "ds.composer.queue_message" else "ds.composer.send_message")
	end
	local function send_off(): boolean
		if disabled() or unknown() or send_blocked() ~= nil then
			return true
		elseif question() then
			return not can_answer()
		elseif approval() then
			return not has_text()
		end
		return not (has_text() or has_cargo() or dictating())
	end
	local function send_control(): Node
		return ui.button {
			w = CONTROL,
			h = CONTROL,
			p = 0,
			shrink = 0,
			items = "center",
			justify = "center",
			rounded = "$radius.md",
			cursor = "pointer",
			label = send_says,
			tooltip = Tooltip {
				function(): string
					return if queues() and not send_off() then locale.s("ds.composer.queue_hint") else send_says()
				end,
				keys = "enter",
			},
			bg = function(): string
				return if send_off() then "$zeron.selected.flat.bg" else "$zeron.primary.bg"
			end,
			color = function(): string
				return if send_off() then "$text.tertiary" else "$zeron.primary.text"
			end,
			hover = { bg = "$zeron.primary.hover", color = "$zeron.primary.text" },
			active = { bg = "$zeron.primary.active" },
			focus = control.ring,
			disabled = send_off,
			on_press = if spoken then spoken.on_send_press else nil,
			on_click = send,
			Icon { name = "arrow-up", size = 16 },
		}
	end
	local send_button = ui.show(
		function(): boolean
			return send_blocked() ~= nil
		end,
		ui.div {
			relative = true,
			send_control(),
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				tooltip = Tooltip {
					function(): string
						return send_blocked() or ""
					end,
				},
			},
		},
		send_control()
	)
	local stop_button = IconButton {
		size = "lg",
		bg = "$zeron.selected.flat.bg",
		color = "$text.primary",
		label = locale.t("ds.composer.stop"),
		on_click = props.on_stop,
		ui.div { w = 10, h = 10, rounded = ui.raw(2, "the stop glyph's corner"), bg = "$text.primary" },
	}

	local voice_seconds = ui.use_state(0)
	if props.dictating then
		local since = 0
		local stop: (() -> ())? = nil
		ui.effect(function()
			if props.dictating:get() then
				since = os.time()
				voice_seconds:set(0)
				if stop then
					stop()
				end
				stop = ui.every(500, function()
					voice_seconds:set(os.time() - since)
				end)
			elseif stop then
				stop()
				stop = nil
			end
		end)
	end
	local function clock(): string
		local s = voice_seconds:get()
		return `{s // 60}:{string.format("%02d", s % 60)}`
	end
	local function voice_track(): Node
		return ui.presence(function(): string?
			return if dictating() then `on:{ui.theme.current:get()}` else nil
		end, function(_k: string): Node
			return ui.row {
				w_full = true,
				h = "$zeron.composer.voice.h",
				px = "$space.2",
				gap = "$space.2",
				items = "center",
				overflow = "hidden",
				rounded = "$radius.md",
				border = 1,
				border_color = "$border",
				bg = "$surface.sunken",
				ui.div {
					w = 8,
					h = 8,
					shrink = 0,
					rounded = "$radius.full",
					bg = "$danger",
				},
				if spoken and spoken.levels and spoken.phase then VoiceWave { levels = spoken.levels, phase = spoken.phase } else ui.div {
					grow = 1,
					h = 16,
					min_w = 24,
					bg_shader = VOICE,
					shader_clock = true,
					shader_params = { ui.theme.get("zeron.composer.voice.ink"), { 0, 0, 0, 0 }, { 0, 0, 0, 0 }, { 0, 0, 0, 0 } },
				},
				ui.text {
					clock,
					shrink = 0,
					tabular = true,
					font = "$font.mono",
					text_size = "$font.size.sm",
					color = function()
						return if VOICE_LIMIT - voice_seconds:get() <= VOICE_WARN then "$warning" else "$text.secondary"
					end,
				},
			}
		end, {
			grow = 1,
			min_w = 0,
			enter = { opacity = { 0, 1 }, duration = 160, ease = "out(3)" },
			exit = { opacity = 0, duration = 90 },
		})
	end

	local dropping = props.dropping or ui.use_state(false)

	local cargo_lightbox = props.cargo ~= nil and not props.on_open_cargo
	local cargo_strip: Node? = nil
	if props.cargo then
		local items = props.cargo :: State<{ cargo.Item }>
		local group: string? = nil
		local open_image: ((string) -> ())? = nil
		if cargo_lightbox then
			lightboxes += 1
			local g = `composer{lightboxes}`
			group = g
			open_image = function(id: string)
				local images: { Lightbox.Item } = {}
				local at = nil
				for _, c in items:peek() do
					if (c.kind == "image" or c.kind == "appshot") and c.src and c.src ~= "" then
						table.insert(images, { src = c.src, name = c.name, path = (c :: any).path, key = c.id })
						if c.id == id then
							at = #images
						end
					end
				end
				if at then
					Lightbox.open(images, at, g)
				end
			end
		end
		cargo_strip = ui.show(
			function(): boolean
				return not asking()
			end,
			cargo.Strip {
				items = items,
				on_remove = props.on_remove_cargo,
				on_retry = props.on_retry_cargo,
				on_open = props.on_open_cargo or open_image,
				drag_item = if props.atoms and props.cargo_chip
					then function(item: cargo.Item): any?
						local spec = (props.cargo_chip :: (cargo.Item) -> ComposerAtoms.ChipSpec?)(item)
						if not spec then
							return nil
						end
						return { kind = "cargo_chip", spec = spec }
					end
					else nil,
				drag_preview = if props.atoms and props.cargo_chip
					then function(payload: any): Node
						return ComposerAtoms.chip_preview(if type(payload) == "table" and payload.spec then payload.spec.data else nil)
					end
					else nil,
				source = if group
					then function(item: cargo.Item): { [string]: any }?
						local radius = ui.theme.get("zeron.composer.chip.radius")
						return Lightbox.source(group, item.id, if type(radius) == "number" then radius else 0)
					end
					else nil,
			}
		)
	end

	local function note_row(): Node
		local function tone(): string
			local n = note()
			return if n then n.tone or "neutral" else "neutral"
		end
		return ui.row {
			w_full = true,
			mb = "$space.1",
			min_h = CONTROL,
			pl = "$space.2",
			pr = "$space.1",
			gap = "$space.2",
			items = "center",
			rounded = "$radius.md",
			role = "status",
			bg = function(): string
				return `$zeron.tone.{tone()}.wash`
			end,
			ui.div {
				shrink = 0,
				color = function(): string
					return `$zeron.tone.{tone()}.ink`
				end,
				ui.show(function(): boolean
					local n = note()
					return n ~= nil and n.spinner == true
				end, status.StatusIcon { kind = "working", size = 14 }, Icon {
					name = function(): Icon.Name
						local t = tone()
						return if t == "danger" or t == "warning" then "danger-triangle" else "info-circle"
					end,
					size = 14,
				}),
			},
			ui.text {
				function(): string
					local n = note()
					return if n then n.text else ""
				end,
				literal = true,
				wrap = true,
				grow = 1,
				min_w = 0,
				py = "$zeron.space.tight",
				text_size = "$font.size.sm",
				line_height = "$font.line.sm",
				color = "$text.primary",
			},
			ui.show(function(): boolean
				local n = note()
				return n ~= nil and n.action ~= nil
			end, Button {
				size = "xs",
				tone = "secondary",
				on_click = function()
					if props.on_notice_action then
						props.on_notice_action()
					end
				end,
				ui.text { function(): string
					local n = note()
					return if n then n.action or "" else ""
				end },
			}),
			ui.show(function(): boolean
				local n = note()
				return n ~= nil and n.dismissable == true
			end, IconButton {
				icon = "close",
				size = "sm",
				tone = "quiet",
				label = locale.t("ds.composer.dismiss"),
				on_click = function()
					if props.on_dismiss_notice then
						props.on_dismiss_notice()
					end
				end,
			}),
		}
	end

	local function edit_row(): Node
		return ui.row {
			w_full = true,
			mb = "$space.1",
			h = CONTROL,
			pl = "$space.2",
			pr = "$space.1",
			gap = "$space.2",
			items = "center",
			rounded = "$radius.md",
			bg = "$zeron.tone.accent.wash",
			ui.div { shrink = 0, color = "$accent", Icon { name = "pen", size = 14 } },
			ui.text {
				function(): string
					return locale.s("ds.composer.editing_queued", { n = editing_at() or 0 })
				end,
				grow = 1,
				min_w = 0,
				truncate = true,
				text_size = "$font.size.sm",
				weight = "$font.weight.medium",
				color = "$text.primary",
			},
			ask.KeyButton {
				keys = "enter",
				label = locale.t("ds.composer.save_queued"),
				on_click = send,
			},
			ask.KeyButton {
				keys = "escape",
				label = locale.t("ds.composer_dock.cancel"),
				on_click = function()
					local at = editing_at()
					local q = if at and props.queue then props.queue:peek()[at] else nil
					if q and props.on_queue_cancel then
						props.on_queue_cancel(q.id)
					end
				end,
			},
		}
	end

	local head: Node = ui.column {
		on_resize = function(size: Size)
			local v = if headed() then size.h else 0
			if math.abs(head_h_seen:peek() - v) >= 0.5 then
				head_h_seen:set(v)
			end
		end,
		absolute = true,
		left = 0,
		right = 0,
		top = 0,
		w_full = true,
		pt = ui.raw(Layout.INSET, "the box's inset"),
		px = ui.raw(Layout.INSET, "the box's inset"),
		ui.show(function(): boolean
			return note() ~= nil
		end, note_row),
		ui.show(function(): boolean
			return editing_at() ~= nil
		end, edit_row),
		ui.presence(function(): string?
			local q = question()
			if q then
				return `question:{q.text}:{q.page or 1}`
			end
			local a = approval()
			return if a then `approval:{a.title}:{a.command or ""}` else nil
		end, function(_key: string): Node
			return ask.Strip {
				keys = function(): boolean
					return focused:get()
				end,
				allows = function(): boolean
					return focused:get() and not has_text()
				end,
				question = question(),
				approval = approval(),
				picked = picked,
				can_answer = can_answer,
				on_answer = answer,
				on_back = props.on_back,
				on_close = props.on_close_question,
				on_approve = props.on_approve,
				on_deny = props.on_deny,
			}
		end, {
			w_full = true,
			enter = { opacity = { 0, 1 }, duration = 160, ease = "outCubic" },
		}),
		cargo_strip,
	}

	local function placeholder(): string
		if editing_at() then
			return ""
		elseif question() then
			return locale.s(if picked() > 0 then "ds.composer.placeholder.answer_picked" else "ds.composer.placeholder.answer")
		elseif approval() then
			return locale.s("ds.composer.placeholder.instead")
		end
		local own = props.placeholder :: any
		if own == nil then
			return locale.s("ds.composer.placeholder.default")
		end
		return if type(own) == "string" then own else own:get()
	end

	local function to_draft()
		local el = field:peek()
		if el then
			el:focus()
			local n = #value:peek()
			el:set_selection_bytes(n, n)
		end
	end

	local hovered_atom: any = nil
	local drag_restore_sel: { number }? = nil
	local drop_restore_sel: { number }? = nil
	local function accepts_chip_drop(payload: any): boolean
		return props.atoms ~= nil
			and type(payload) == "table"
			and (payload.kind == "composer_atom" or payload.kind == "cargo_chip")
	end
	local function on_chip_drag_over(_payload: any, p: any)
		local el = field:peek()
		if not el then
			return
		end
		if drop_restore_sel == nil then
			local a, b = el:selection_bytes()
			if a ~= nil and b ~= nil then
				drop_restore_sel = { a, b }
			end
		end
		local at = ui.editor.offset_at(el, p.x, p.y)
		if at ~= nil then
			local atoms_state = props.atoms
			if atoms_state then
				at = ComposerAtoms.snap_byte(value:peek(), atoms_state:peek(), at)
			end
			el:focus()
			el:set_selection_bytes(at, at)
		end
	end
	local function on_chip_drag_leave()
		local sel = drop_restore_sel
		drop_restore_sel = nil
		local el = field:peek()
		if sel and el then
			el:set_selection_bytes(sel[1], sel[2])
		end
	end
	local function on_chip_drop(payload: any, p: any)
		drop_restore_sel = nil
		drag_restore_sel = nil
		local atoms_state = props.atoms
		if not atoms_state or type(payload) ~= "table" then
			return
		end
		local el = field:peek()
		local at = if el and p then ui.editor.offset_at(el, p.x, p.y) else nil
		if at == nil then
			at = #value:peek()
		end
		if payload.kind == "composer_atom" and type(payload.id) == "string" then
			ComposerAtoms.move_atom(el, value, atoms_state, payload.id, at)
		elseif payload.kind == "cargo_chip" and type(payload.spec) == "table" then
			local after = ComposerAtoms.insert_at(el, value, atoms_state, at, at, payload.spec, true)
			if el then
				el:focus()
				el:set_selection_bytes(after, after)
			end
		end
	end

	local surface = ui.div {
		ref = pill,
		on_resize = measure(pill_w, "w"),
		relative = true,
		w_full = true,
		h = presented(function(g) return g.height end),
		overflow = "hidden",
		rounded = "$zeron.composer.radius",
		border = Layout.BORDER,
		border_color = "#00000000",
		on_file_hover = if props.on_files or props.drop_overlay ~= false
			then function(inside: boolean)
				dropping:set(inside)
			end
			else nil,
		on_file_drop = if props.on_files or props.drop_overlay ~= false
			then function(files: { any })
				dropping:set(false)
				if props.on_files then
					props.on_files(files)
				end
			end
			else nil,
		drop_when = if props.atoms then accepts_chip_drop else nil,
		on_drag_over = if props.atoms then on_chip_drag_over else nil,
		on_drag_leave = if props.atoms then on_chip_drag_leave else nil,
		on_drop = if props.atoms then on_chip_drop else nil,
		ui.div {
			absolute = true,
			left = 0,
			right = 0,
			top = 0,
			bottom = 0,
			cursor = "text",
			focus_on_press = false,
			on_press = to_draft,
		},
		ui.div {
			absolute = true, left = 0, right = 0, top = 0,
			h = presented(function(g) return g.header_height end),
			hidden = function(): boolean
				return not headed()
			end,
			overflow = "hidden",
			head,
		},
		ui.div {
			absolute = true,
			left = ui.raw(Layout.TEXT_SIDE, "the words' edge, twelve from the box's"),
			right = ui.raw(Layout.TEXT_SIDE, "the words' edge, twelve from the box's"),
			top = presented(function(g) return g.text.top end),
			h = presented(function(g) return g.text.height end),
			overflow = "hidden",
			ui.textarea(EditorMenu.on({
				ref = field,
				value = value,
				atoms = props.atoms,
				atom_style = if props.atoms
					then { bg = "$zeron.chip.bg", color = "$text.primary", padding = { 2, 7, 2.4 }, radius = 5 }
					else nil,
				on_atom_hover = if props.atoms
					then function(atom: any)
						hovered_atom = atom
					end
					else nil,
				on_atom_press = if props.atoms
					then function(atom: any)
						if atom then
							hovered_atom = atom
						end
						return true
					end
					else nil,
				on_drag = if props.atoms
					then function()
						if not hovered_atom then
							return nil
						end
						local el = field:peek()
						if el then
							local a, b = el:selection_bytes()
							if a ~= nil and b ~= nil then
								drag_restore_sel = { a, b }
							end
						end
						return {
							kind = "composer_atom",
							id = hovered_atom.id,
							data = hovered_atom.data,
							style = hovered_atom.style,
						}
					end
					else nil,
				drag_preview = if props.atoms
					then function(payload: any): Node
						return ComposerAtoms.chip_preview(if type(payload) == "table" then payload.data else nil)
					end
					else nil,
				drag_preview_anchor = if props.atoms then { 0.5, 0.5 } else nil,
				drag_preview_offset = if props.atoms then { 0, -4 } else nil,
				on_drag_end = if props.atoms
					then function(_payload: any, accepted: boolean?)
						local sel = drag_restore_sel
						drag_restore_sel = nil
						if not accepted and sel then
							local el = field:peek()
							if el then
								el:set_selection_bytes(sel[1], sel[2])
							end
						end
					end
					else nil,
				drop_when = if props.atoms then accepts_chip_drop else nil,
				on_drag_over = if props.atoms then on_chip_drag_over else nil,
				on_drag_leave = if props.atoms then on_chip_drag_leave else nil,
				on_drop = if props.atoms then on_chip_drop else nil,
				label = locale.t("ds.composer.message"),
				placeholder = placeholder,
				placeholder_color = "$text.tertiary",
				read_only = disabled,
				absolute = true,
				left = 0,
				top = 0,
				w = "100%",
				h = function(): number
					return editor_height:get()
				end,
				px = 0,
				py = 0,
				border = 0,
				rounded = 0,
				bg = "#00000000",
				focus = { border = 0, outline = 0 },
				wrap = true,
				text_size = "$zeron.composer.text",
				line_height = "$zeron.composer.line",
				color = "$text.primary",
				caret_color = "$zeron.composer.caret",
				caret_width = ui.theme.get("zeron.composer.caret_width"),
				highlight = mentions.highlight,
				active_descendant = m.descendant,
				on_caret = if spoken
					then function(line, column, anchor, focus)
						m.on_caret(line, column, anchor, focus)
						spoken.on_caret()
					end
					else m.on_caret,
				on_change = if spoken then spoken.on_change else nil,
				on_focus = function()
					m.on_focus(true)
					focused:set(true)
					if spoken and spoken.on_focus then
						spoken.on_focus()
					end
				end,
				on_blur = function()
					m.on_focus(false)
					focused:set(false)
					if spoken and spoken.on_blur then
						spoken.on_blur()
					end
				end,
				on_key_up = if spoken then spoken.on_key_up else nil,
				on_paste = function(e)
					if e.files and #e.files > 0 and props.on_files then
						props.on_files(e.files)
						return true
					end
					if e.text and props.on_paste_text then
						return props.on_paste_text(e.text)
					end
					if e.text == nil and props.on_paste_image then
						return props.on_paste_image()
					end
					return false
				end,
				on_key = function(e)
					if spoken and spoken.on_key and spoken.on_key(e) then
						return true
					end
					if dictating() and e.key == "Escape" then
						if props.on_cancel_dictation then
							props.on_cancel_dictation()
						end
						return true
					end
					-- A key held down answers once at most, and never what comes after.
					if e["repeat"] and e.key == "Escape" then
						return true
					end
					if m.keys(e) then
						return true
					end
					local editing = editing_at()
					local queued = if editing and props.queue then props.queue:peek()[editing] else nil
					local q = question()
					if q then
						local d = string.match(e.key, "^(%d)$")
						if d and not has_text() and not e.cmd and not e.ctrl and not e.alt then
							local o = q.options[tonumber(d) :: number]
							if o and props.on_pick then
								props.on_pick(o.value)
							end
							return true
						end
						if e.key == "Escape" and not queued then
							if just_asked() then
								return true
							elseif (q.page or 1) > 1 and props.on_back then
								props.on_back()
							elseif not can_answer() and props.on_close_question then
								props.on_close_question()
							end
							return true
						end
					end
					if e.key == "Escape" and not e.shift and not e.cmd and not e.alt then
						if queued and props.on_queue_cancel then
							props.on_queue_cancel(queued.id)
							return true
						end
						if approval() and not has_text() and props.on_deny then
							if not just_asked() then
								props.on_deny()
							end
							return true
						end
						if props.on_escape and props.on_escape() then
							return true
						end
						local el = field:peek()
						if el then
							el:blur()
							return true
						end
						return false
					end
					local enter_breaks = props.send_with ~= nil and props.send_with() == "mod_enter" and not e.cmd
					if e.key == "Enter" and not e.shift and not enter_breaks then
						if e["repeat"] then
							return true
						end
						if e.cmd and not has_text() and not has_cargo() and props.queue and props.on_queue_send then
							local list = props.queue:peek()
							local newest = list[#list]
							if newest then
								props.on_queue_send(newest.id)
								return true
							end
						end
						if approval() and not has_text() and not queued then
							approve_by_key()
							return true
						end
						if stopping() then
							return true
						end
						send()
						return true
					end
					if e.key == "Enter" and (e.shift or enter_breaks) then
						local el = field:peek()
						if el then
							local a, b = el:selection_bytes()
							local from, to, text = nil, nil, nil
							if a and b then
								from, to, text = markdown.newline(value:peek(), a, b)
							end
							if from and to and text then
								el:set_selection_bytes(from, to)
								el:replace_selection(text)
								return true
							end
						end
					end
					return false
				end,
			}, { takes_paste = props.on_paste_image ~= nil or props.on_files ~= nil })),
		},
		ui.row {
			on_resize = measure(bar_w, "w"),
			absolute = true,
			left = ui.raw(Layout.INSET, "the box's inset"),
			right = ui.raw(Layout.INSET, "the box's inset"),
			bottom = ui.raw(Layout.INSET, "the box's inset"),
			h = CONTROL,
			items = "center",
			gap = "$space.1",
			ui.show(function()
				return not asking()
			end, attach),
			ui.show(function(): boolean
				return access ~= nil and not dictating()
			end, ui.div { on_resize = measure(access_w, "w"), shrink = 0, access }),
			-- Blank room to press for the draft, or the voice track.
			ui.row {
				grow = 1,
				min_w = 0,
				h_full = true,
				items = "center",
				cursor = "text",
				focus_on_press = false,
				on_press = to_draft,
				voice_track(),
			},
			ui.show(function(): boolean
				return not dictating() and not asking()
			end, ui.div { on_resize = measure(model_w, "w"), shrink = 0, model }),
			ui.show(function(): boolean
				return asking() and not narrow()
			end, ui.text {
				locale.t("ds.composer.after_answer"),
				shrink = 1,
				min_w = 0,
				truncate = true,
				px = "$space.1",
				text_size = "$font.size.sm",
				color = "$text.tertiary",
			}),
			ui.row {
				on_resize = measure(controls_w, "w"),
				shrink = 0,
				items = "center",
				gap = "$space.1",
				ui.show(function(): boolean
					return place_said() and usage_known() and not asking() and not dictating()
				end, function(): Node
					return ring(0, props.usage, side)
				end),
				ui.show(function()
					return not asking()
				end, if spoken then spoken.mic() else mic),
				ui.show(stopping, stop_button, send_button),
			},
		},
		if props.drop_overlay ~= false
			then DropOverlay {
				shown = function(): boolean
					return dropping:get()
				end,
			}
			else nil,
	}

	local footer: Node? = nil
	local footer_on_tray: (() -> boolean)? = nil
	do
		local left: { Child } = {}
		local over_art = props.over_art
		local function on_tray(): boolean
			return over_art ~= nil and over_art()
		end
		footer_on_tray = on_tray
		if props.branch then
			local function folded(): boolean
				return where_folded()
			end
			local picker = Where.Picker {
				project = props.project,
				projects = props.projects,
				on_new_project = props.on_new_project,
				checkout = props.checkout,
				device = props.device,
				devices = props.devices,
				reach = props.reach,
				reach_default = props.reach_default,
				branch = props.branch :: State<string?>,
				branches = props.branches or {},
				branches_empty = props.branches_empty,
				work = props.work,
				folded = folded,
				on_measures = place_measures,
			}
			local fixed = props.branch_fixed
			local static: Node? = if fixed
				then Where.Fixed { fixed = fixed, on_reach = props.on_reach, folded = folded, on_measures = place_measures }
				else nil
			table.insert(
				left,
				ui.row {
					min_w = 0,
					hidden = unknown,
					if static
						then ui.show(function(): boolean
							return (fixed :: any)() ~= nil
						end, static, picker)
						else picker,
				}
			)
		end
		footer = ui.row {
			id = props.toolbar_id,
			hidden = place_said,
			on_resize = measure(footer_w, "w"),
			relative = true,
			h = 24,
			mt = "$space.1",
			mb = function(): any
				return if on_tray() then `${TRAY_GAP}` else 0
			end :: any,
			px = "$space.1",
			items = "center",
			gap = "$space.1",
			ui.div {
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				focus_on_press = false,
				on_press = to_draft,
			},
			ui.row {
				hook = "chat.composer.toolbar.start",
				pointer_events = "none",
				gap = "$space.1",
				items = "center",
				min_w = 0,
				grow = 1,
				overflow = "hidden",
				table.unpack(left),
			},
			ui.row {
				hook = "chat.composer.toolbar.end",
				pointer_events = "none",
				on_resize = measure(right_w, "w"),
				items = "center",
				shrink = 0,
				if props.usage
					then ui.show(usage_known, function(): Node
					return ring(0, props.usage, side)
				end)
					elseif props.context then ring(props.context, nil, side)
					else nil,
			},
		}
	end

	local trays: Node? = nil
	local NOTICE = "\0notice"
	local alerts: any = props.alerts
	if alerts and props.notice then
		local notice = props.notice
		alerts = ui.computed(function(): { dock.Alert }
			local out: { dock.Alert } = {}
			local n = notice:get()
			if n and n.deck then
				table.insert(out, {
					id = NOTICE,
					tone = if n.tone == "danger" then "danger" elseif n.tone == "warning" then "warning" else "info",
					title = n.text,
					action = n.action,
					spinner = n.spinner,
					quiet = n.quiet == true,
				})
			end
			table.move(props.alerts:get(), 1, #props.alerts:get(), #out + 1, out)
			return out
		end)
	end
	if props.queue or props.todos or props.tasks or alerts then
		trays = dock.Dock {
			queue = props.queue,
			can_steer = props.can_steer,
			turn_running = props.turn_running,
			on_queue_send = props.on_queue_send,
			on_queue_edit = props.on_queue_edit,
			on_queue_remove = props.on_queue_remove,
			on_queue_reorder = props.on_queue_reorder,
			on_queue_save = props.on_queue_save,
			on_queue_cancel = props.on_queue_cancel,
			todos = props.todos,
			live = function()
				return running ~= nil and running:get()
			end,
			on_dismiss_todos = props.on_dismiss_todos,
			tasks = props.tasks,
			on_stop_task = props.on_stop_task,
			on_stop_all = props.on_stop_all,
			on_open_task = props.on_open_task,
			on_answer_task = props.on_answer_task,
			open = props.tray,
			narrow = narrow,
			alerts = alerts,
			on_alert_action = function(id: string)
				local act: any = if id == NOTICE then props.on_notice_action else props.on_alert_action
				if act then
					act(id)
				end
			end,
			on_dismiss_alert = props.on_dismiss_alert,
		}
	end

	local footer_size, deck_size, outer_size = ui.ref(), ui.ref(), ui.ref()
	local body = ui.column {
		w_full = true,
		relative = true,
		opacity = function(): number
			return if disabled() then (ui.theme.get("zeron.disabled") :: number?) or 0.4 else 1
		end,
		ui.presence(function(): string?
			return if footer_on_tray and footer_on_tray() and not place_said() then "tray" else nil
		end, function(): Node
			return ui.div {
				class = "composer-tray",
				absolute = true,
				left = 0,
				right = 0,
				bottom = 0,
				h = tray_h,
				pointer_events = "none",
				rounded = "$zeron.composer.tray.radius",
				rounded_tl = 0,
				rounded_tr = 0,
				bg = "$zeron.composer.solid",
			}
		end, {
			absolute = true,
			left = 0,
			right = 0,
			bottom = 0,
			h = tray_h,
			pointer_events = "none",
			enter = { opacity = { 0, 1 }, duration = 220, ease = "out(3)" },
			exit = { opacity = 0, duration = 160 },
		}),
		ui.column { ref = deck_size, w_full = true, shrink = 0, trays },
		ui.column {
			w_full = true,
			shrink = 0,
			relative = true,
			ui.div {
				absolute = true,
				left = -FOCUS_RING,
				right = -FOCUS_RING,
				top = -FOCUS_RING,
				bottom = -FOCUS_RING,
				pointer_events = "none",
				rounded = ui.raw(10 + FOCUS_RING, "concentric with the box"),
				border = FOCUS_RING,
				border_color = "$zeron.tone.accent.wash",
				opacity = function(): number
					return if focused:get() and not asking() then 1 else 0
				end,
			},
			ui.div {
				id = "composer-box",
				absolute = true,
				left = 0,
				right = 0,
				top = 0,
				bottom = 0,
				pointer_events = "none",
				rounded = "$zeron.composer.radius",
				border = 1,
				border_color = function(): string
					return if asking()
						then "$zeron.ask.edge"
						elseif focused:get() then "$zeron.composer.edge_focus"
						else "$zeron.composer.edge"
				end,
				bg = "$zeron.composer.solid",
				shadow = "$zeron.composer.shadow",
			},
			ui.popover(m.popover(surface)),
		},
		ui.column { ref = footer_size, w_full = true, shrink = 0, footer },
	}

	if props.on_sizes then
		local on_sizes = props.on_sizes
		local rest = ui.computed(function(): number
			local _ = ui.theme.current:get()
			return Layout.calculate({
				width = pill_w:peek(), sample = nil, header_height = 0, header_gap = 0,
				open = read(props.expanded) == true, headed = false,
			}).height
		end)
		local ready = ui.computed(function(): boolean
			return settlement:get().status == "ready"
		end)
		local target_h = ui.computed(function(): number
			return target_geometry:get().height
		end)
		local last: Sizes? = nil
		ui.effect(function()
			local footer_h, deck_h, actual = footer_size.height, deck_size.height, outer_size.height
			local context = if props.snap then props.snap:get() else 0
			if footer_h == nil or deck_h == nil or not actual or actual <= 0 then
				return
			end
			local sizes: Sizes = { rest = rest:get() + footer_h + deck_h, target = target_h:get() + footer_h + deck_h,
				presented = actual, active = transition.active:get(), ready = ready:get(),
				settling = transition.settling:get(), context = context, foot = footer_h }
			local was = last
			if was and was.rest == sizes.rest and was.target == sizes.target and was.presented == sizes.presented
				and was.active == sizes.active and was.ready == sizes.ready and was.settling == sizes.settling
				and was.context == sizes.context and was.foot == sizes.foot then
				return
			end
			last = sizes
			on_sizes(sizes)
		end)
	end

	return ui.column {
		ref = outer_size,
		w_full = true,
		gap = 0,
		body,
		if cargo_lightbox then Lightbox.Host() else nil,
	}
end)
