--!strict
-- (Fork) What went wrong on a surface, said by one small control in its
-- toolbar or footer instead of a box in its content, which stays where it
-- is. Pressing it opens the words, a retry and Dismiss. Screen readers
-- hear it as it comes. (The same file in each fork plugin: only `@ds`.)
local Button = require("@ds/button")
local Glass = require("@ds/glass")
local Icon = require("@ds/icon")
local IconButton = require("@ds/icon_button").IconButton
local locale = require("@ds/locale")

export type Item = {
	title: string,
	body: string?,
	tone: ("danger" | "warning" | "neutral")?,
	action: { label: string | Message, on_click: () -> () }?,
	dismiss: (() -> ())?,
}
-- How long after a press its answer still opens by itself, in seconds.
local PROMPT = 10

export type Props = {
	id: string?,
	-- What there is to say now, the worst first; nothing while empty.
	items: () -> { Item },
	-- Opens by itself as something new is said: for what the person just
	-- pressed, never for a read in the background (it takes the focus).
	eager: (boolean | () -> boolean)?,
	-- When (os.time) what's running was pressed. An answer much later (a
	-- build, a commit's hooks) doesn't open: the person has moved on, and
	-- may be typing.
	since: (() -> number?)?,
	-- Keeps its room while there's nothing to say, where text beside it
	-- would wrap again as it comes.
	reserve: boolean?,
	-- Its height, among badges smaller than a button.
	h: number?,
	-- Room before it, while it's there.
	ml: number?,
	-- Which of its edges the panel lines up with, "end" unless given.
	align: ("start" | "end")?,
}

local function ink(tone: string?): string
	return if tone == "neutral" then "$text.secondary" else `$zeron.tone.{tone or "danger"}.ink`
end

local function words(item: Item): string
	return if item.body and item.body ~= "" then `{item.title}. {item.body}` else item.title
end

return function(p: Props): Node
	local open = ui.use_state(false)
	local place = ui.ref()
	-- When its own button (a retry) was pressed last.
	local tried: number? = nil
	local said = ui.computed(function(): string
		local out = {}
		for _, item in p.items() do
			table.insert(out, words(item))
		end
		return table.concat(out, "\n")
	end)
	-- (Kept while the panel fades.)
	local last: { Item } = {}
	local function items(): { Item }
		local list = p.items()
		if #list > 0 then
			last = list
		end
		return last
	end
	local function first(): Item?
		return items()[1]
	end

	local function recent(at: number?): boolean
		return at ~= nil and os.time() - at <= PROMPT
	end
	local function prompt(): boolean
		if recent(tried) then
			return true
		end
		local pressed = p.since and p.since()
		local eager = if type(p.eager) == "function" then p.eager() else p.eager
		return eager == true and (pressed == nil or recent(pressed))
	end

	-- (What's there as the view is built was said before.)
	local heard = said:peek()
	ui.effect(function()
		local text = said:get()
		local new = text ~= "" and text ~= heard
		heard = text
		if text == "" then
			open:set(false)
		elseif new and prompt() then
			tried = nil
			-- A frame later, once there's a button to open from; not over
			-- another page or a closed panel.
			ui.after(0, function()
				if said:peek() == text and ((place :: any).width or 0) > 0 then
					open:set(true)
				end
			end)
		end
	end)

	local function detail(item: Item): Node
		local acts: { Node } = {}
		local body_h = ui.use_state(0)
		local function act(label: any, tone: any, run: () -> ())
			table.insert(acts, Button {
				label,
				tone = tone,
				size = "sm",
				on_click = function()
					open:set(false)
					tried = os.time()
					run()
				end,
			})
		end
		if item.action then
			act(item.action.label, "secondary", item.action.on_click)
		end
		if item.dismiss then
			act(locale.t("common.dismiss"), if item.action then "ghost" else "secondary", item.dismiss)
		end
		return ui.row {
			w_full = true,
			gap = "$space.2",
			items = "start",
			ui.div { pt = "$zeron.space.hair", shrink = 0, color = ink(item.tone), Icon { name = if item.tone == "neutral" then "info-circle" else "danger-triangle", size = 14 } },
			ui.column {
				grow = 1,
				min_w = 0,
				gap = "$space.1",
				ui.text { item.title, literal = true, wrap = true, weight = "$font.weight.medium", text_size = "$font.size.sm", line_height = "$font.line.sm" },
				if item.body and item.body ~= ""
					then ui.scroll {
						w_full = true,
						-- (As tall as its words, up to a build's last lines.)
						h = function(): number?
							return if body_h:get() > 0 then math.min(body_h:get(), 200) else nil
						end,
						max_h = 200,
						ui.div {
							w_full = true,
							on_resize = function(size: any)
								body_h:set(math.ceil(size.h))
							end,
							ui.text {
								item.body,
								literal = true,
								wrap = true,
								selectable = true,
								color = "$text.secondary",
								text_size = "$font.size.sm",
								line_height = "$font.line.sm",
							},
						},
					}
					else nil,
				if #acts > 0 then ui.row { gap = "$space.1", pt = "$space.1", items = "center", table.unpack(acts) } else nil,
			},
		}
	end

	local function tone(): string
		local item = first()
		return ink(item and item.tone)
	end
	local button = IconButton {
		id = p.id,
		label = function(): string
			items()
			return if #last > 0 then words(last[1]) else ""
		end,
		-- (Its panel says it all, in the tooltip's place.)
		tooltip = false,
		size = "sm",
		h = p.h,
		w = p.h,
		lit = open,
		expanded = open,
		on_click = function()
			open:set(true)
		end,
		-- (Its colour is its own, hovered or not.)
		ui.div {
			color = tone,
			Icon {
				name = function(): any
					local item = first()
					return if item and item.tone == "neutral" then "info-circle" else "danger-triangle"
				end,
				size = 14,
			},
		},
	}

	return ui.div {
		relative = true,
		shrink = 0,
		ml = if p.ml
			then function(): any
				return if said:get() == "" then 0 else ui.raw(p.ml :: number, "between it and what it follows")
			end
			else nil,
		w = if p.reserve then "$zeron.icon_button.sm" else nil,
		h = if p.reserve then "$zeron.icon_button.sm" else nil,
		-- Always here, so its change is announced.
		ui.div {
			ref = place,
			absolute = true,
			top = 0,
			left = 0,
			w = 1,
			h = 1,
			overflow = "hidden",
			opacity = 0,
			ui.text { said, literal = true, live = "assertive", text_size = ui.raw(1, "heard, not seen") },
		},
		ui.show(
			function(): boolean
				return said:get() ~= ""
			end,
			ui.popover(Glass.style({
				open = open,
				anchor = button,
				label = function(): string
					local item = first()
					return if item then item.title else ""
				end,
				placement = { side = "bottom", align = p.align or "end", offset = 4 },
				w = 320,
				p = "$space.3",
				gap = "$space.3",
				rounded = "$radius.lg",
				build = function(): Node
					return ui.presence(function(): string
						local out = {}
						for _, item in items() do
							table.insert(out, words(item))
						end
						return table.concat(out, "\n")
					end, function(): Node
						local rows: { [any]: any } = { w_full = true, gap = "$space.3" }
						for i, item in last do
							if i > 1 then
								table.insert(rows, ui.div { w_full = true, h = 1, bg = "$border.subtle" })
							end
							table.insert(rows, detail(item))
						end
						return ui.column(rows)
					end, { w_full = true })
				end,
			}, "menu"))
		),
	}
end
