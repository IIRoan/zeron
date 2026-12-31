local motion = require("@self/motion")
local RollText = require("@self/roll_text")
local locale = require("@self/locale")

export type Level = { value: string, label: string }
export type Props = {
	value: State<string?>,
	levels: { Level } | () -> { Level },
	on_change: ((value: string) -> ())?,
	title: (string | Message)?,
	accessory: Node?,
	label: Label?,
	keys: boolean?,
}

local H, KNOB = 24, 18
-- The least between two levels' names.
local NAME_GAP = 8

return ui.component(function(props: Props): Node
	local given = props.levels
	local function levels(): { Level }
		return if type(given) == "function" then given() else given
	end
	local function count(): number
		return #levels()
	end
	local track = ui.ref()
	local hover = ui.use_state(-1)
	local pressed = ui.use_state(false)
	local live = ui.use_state(nil :: number?)

	local function index(): number
		local dragged = live:get()
		if dragged then
			return dragged
		end
		local v = props.value:get()
		for i, l in levels() do
			if l.value == v then
				return i
			end
		end
		return 1
	end
	local function inner(): number
		return math.max((track.width or 200) - 4, KNOB)
	end
	local function measured(): boolean
		return (track.width or 0) > KNOB + 4
	end
	local function frac(i: number): number
		local n = count()
		return if n > 1 then (i - 1) / (n - 1) else 0
	end
	local function nearest(f: number): number
		local n = count()
		return math.clamp(math.floor(f * (n - 1) + 0.5) + 1, 1, n)
	end
	local function spot(f: number): number
		return 2 + KNOB / 2 + math.floor(f * (inner() - KNOB) + 0.5)
	end
	local function edge(f: number): number
		return spot(f) - 2
	end
	local function at(e: any): number
		local span = inner() - KNOB
		if span <= 0 then
			return 0
		end
		return frac(nearest(math.clamp(((e.local_x or 0) - 2 - KNOB / 2) / span, 0, 1)))
	end
	local function tap()
		pcall(ui.invoke, "haptic.step")
	end
	local function set(i: number, quiet: boolean?)
		local l = levels()[i]
		if not l or l.value == props.value:peek() then
			return
		end
		if props.on_change then
			props.on_change(l.value)
		else
			props.value:set(l.value)
		end
		if not quiet then
			tap()
		end
	end
	local function grown(): boolean
		return hover:get() >= 0 or pressed:get()
	end
	local function grow(a: number, b: number): any
		return ui.tween(ui.computed(function(): number
			return if grown() then b else a
		end), { duration = 160 })
	end

	local pos = ui.use_state(0)
	local settling: any = nil
	local function put(x: number, ease: boolean)
		if settling then
			settling:cancel()
			settling = nil
		end
		if not ease or motion.reduced_now() or math.abs(pos:peek() - x) < 0.5 then
			pos:set(x)
			return
		end
		settling = anime.animate(pos, { value = x, duration = 140, ease = "out(3)" })
	end
	local placed = false
	ui.effect(function()
		if pressed:get() or not measured() then
			return
		end
		put(spot(frac(index())), placed)
		placed = true
	end)
	local function under(e: any): number
		return math.clamp(e.local_x or 0, spot(0), spot(1))
	end
	local function level_at(x: number): number
		local span = inner() - KNOB
		return nearest(if span > 0 then (x - spot(0)) / span else 0)
	end
	local function follow(e: any)
		local x = under(e)
		put(x, false)
		local i = level_at(x)
		if i ~= index() then
			live:set(i)
			tap()
		end
	end
	local function let_go()
		local i = live:peek()
		ui.batch(function()
			pressed:set(false)
			live:set(nil)
			if i then
				set(i, true)
			end
		end)
	end

	local notches = ui.each(
		ui.computed(function(): { number }
			local out: { number } = {}
			for k = 2, count() - 1 do
				table.insert(out, k)
			end
			return out
		end),
		function(k: number): Node
			return ui.div {
				absolute = true,
				top = (H - 6) / 2,
				w = 2,
				h = 6,
				rounded = "$radius.full",
				bg = "$border.strong",
				pointer_events = "none",
				left = function()
					return spot(frac(k)) - 1
				end,
			}
		end,
		{
			key = function(k: number): number
				return k
			end,
		}
	)

	local keys = props.keys ~= false
	local groove = ui.div {
		ref = track,
		w_full = true,
		h = H,
		shrink = 0,
		relative = true,
		rounded = "$radius.md",
		cursor = "pointer",
		bg = "$zeron.slider.track",
		label = props.label or props.title or locale.t("ds.effort_slider.reasoning"),
		focusable = keys,
		on_hover = function(inside: boolean)
			if not inside then
				hover:set(-1)
			end
		end,
		on_press = function(e)
			pressed:set(true)
			follow(e)
		end,
		on_pointer_move = function(e)
			hover:set(at(e))
			if pressed:peek() then
				follow(e)
			end
		end,
		on_release = let_go,
		on_key = if keys
			then function(e)
				local i = index()
				if e.key == "ArrowLeft" or e.key == "ArrowDown" then
					set(math.max(1, i - 1))
				elseif e.key == "ArrowRight" or e.key == "ArrowUp" then
					set(math.min(count(), i + 1))
				elseif e.key == "Home" then
					set(1)
				elseif e.key == "End" then
					set(count())
				else
					return false
				end
				return true
			end
			else nil,
		ui.div {
			absolute = true,
			left = 0,
			top = 0,
			right = 0,
			bottom = 0,
			rounded = "$radius.md",
			border = 1,
			border_color = "$border",
			pointer_events = "none",
		},
		ui.show(measured, ui.div {
			absolute = true,
			left = 0,
			top = 0,
			right = 0,
			bottom = 0,
			pointer_events = "none",
			ui.div {
				absolute = true,
				left = 2,
				top = 2,
				bottom = 2,
				pointer_events = "none",
				w = ui.tween(ui.computed(function(): number
					return edge(math.max(hover:get(), 0))
				end), { duration = 140 }),
				opacity = ui.tween(ui.computed(function(): number
					return if hover:get() >= 0 then 1 else 0
				end), { duration = 120 }),
				ui.div {
					w_full = true,
					h_full = true,
					rounded = "$radius.sm",
					opacity = 0.1,
					bg = "$accent",
				},
			},
			ui.div {
				absolute = true,
				left = 2,
				top = 2,
				bottom = 2,
				rounded = "$radius.sm",
				overflow = "hidden",
				pointer_events = "none",
				w = function(): number
					return pos:get() - 2
				end,
				ui.div {
					absolute = true,
					left = 0,
					top = 0,
					right = 0,
					bottom = 0,
					opacity = "$zeron.slider.tint",
					bg = "$accent",
				},
				ui.div {
					absolute = true,
					left = 0,
					top = 0,
					right = 0,
					bottom = 0,
					rounded = "$radius.sm",
					border = 1,
					opacity = "$zeron.slider.ring",
					pointer_events = "none",
					border_color = "$accent",
				},
			},
			notches,
			ui.div {
				class = "effort-thumb",
				absolute = true,
				left = grow(0, -1),
				pointer_events = "none",
				x = function(): number
					return pos:get() - KNOB / 2
				end,
				top = grow(1, 0),
				w = grow(KNOB, KNOB + 2),
				h = grow(H - 2, H),
				rounded = "$radius.md",
				bg = "$accent",
				shadow = "$shadow.sm",
				ui.div {
					absolute = true,
					left = 2,
					top = 2,
					w = grow(KNOB - 4, KNOB - 2),
					h = grow(H - 6, H - 4),
					rounded = "$radius.sm",
					bg = "$zeron.primary.bg",
					ui.div {
						absolute = true,
						w = 2,
						h = 8,
						rounded = "$radius.full",
						left = grow(6, 7),
						top = grow(5, 6),
						bg = "$zeron.primary.text",
					},
				},
			},
		}),
	}

	if not props.title then
		return groove
	end
	-- Every level by name, or its ends alone where the names have no room side by side: the stop under
	-- the pointer is named above then.
	local names = ui.ref()
	local function fits(): boolean
		return (names.width or 0) + (count() - 1) * NAME_GAP <= (track.width or 0)
	end
	local shown_names = ui.computed(function(): { Level }
		local all = levels()
		return if #all <= 2 or fits() then all else { all[1], all[#all] }
	end)
	local function named(): number
		local over = hover:get()
		return if over >= 0 and not pressed:get() and not fits() then nearest(over) else index()
	end
	return ui.column {
		w_full = true,
		relative = true,
		gap = "$space.2",
		ui.text {
			function(): string
				local out = {}
				for _, l in levels() do
					table.insert(out, l.label)
				end
				return table.concat(out)
			end,
			literal = true,
			ref = names,
			absolute = true,
			left = 0,
			top = 0,
			opacity = 0,
			pointer_events = "none",
			aria_hidden = true,
			text_size = "$font.size.xs",
		},
		ui.row {
			w_full = true,
			px = "$space.2",
			items = "center",
			gap = "$space.2",
			ui.text { props.title, grow = 1, min_w = 0, text_size = "$font.size.sm", color = "$text.tertiary" },
			RollText {
				function(): string
					local l = levels()[named()]
					return if l then l.label else ""
				end,
				text_size = "$font.size.sm",
				weight = "$font.weight.medium",
				color = function(): string
					return if named() == index() then "$text.primary" else "$text.tertiary"
				end,
			},
			props.accessory,
		},
		groove,
		ui.each(shown_names, function(l: Level): Node
			return ui.text {
				l.label,
				literal = true,
				truncate = true,
				min_w = 0,
				cursor = "pointer",
				aria_hidden = true,
				text_size = "$font.size.xs",
				color = function(): string
					local now = levels()[index()]
					return if now and now.value == l.value then "$text.primary" else "$text.tertiary"
				end,
				on_click = function()
					for i, other in levels() do
						if other.value == l.value then
							set(i)
						end
					end
				end,
			}
		end, {
			key = function(l: Level): string
				return l.value
			end,
			class = "effort-levels",
			direction = "row",
			w_full = true,
			justify = "between",
			gap = ui.raw(NAME_GAP, "as the fit counts it"),
		}),
	}
end)
