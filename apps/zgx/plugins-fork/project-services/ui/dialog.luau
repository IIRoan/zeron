local locale = require("@ds/locale")
local motion = require("@ds/motion")
local IconButton = require("@ds/icon_button").IconButton
local glass = require("@ds/glass")
local material = require("@ds/material")

-- Keep the custom sheet's draft-safe dismissal. The confirmation dialog
-- uses the same controls and keyboard behavior as the rest of the app.
local M = { Dialog = require("@ds/dialog").Dialog }

local IN = { duration = 200, ease = "out(3)" }
local OUT = { duration = 130, ease = "in(2)" }

-- The stage: the modal, kept up while the panel leaves. `phase` runs from 0
-- (gone) to 1 (here) and the caller's panel follows it; `panel` builds it,
-- and `w`, `h` and `placement` place it; `ref` is the bare panel's.
local function stage(props: { open: State<boolean>, label: Label, dismissable: boolean, w: any, h: any, placement: any, ref: any?, on_close: (() -> ())?, panel: (phase: State<number>) -> Node }): Node
	local open = props.open
	local phase = ui.use_state(if open:peek() then 1 else 0)
	local shown = ui.use_state(open:peek())
	local moving: any = nil
	ui.effect(function()
		local want = open:get()
		if moving then
			moving:cancel()
			moving = nil
		end
		if want then
			shown:set(true)
			local opening: TableParams = { value = 1, duration = IN.duration, ease = IN.ease }
			moving = anime.animate(phase, motion.params(opening))
		elseif shown:peek() then
			local closing: TableParams = {
				value = 0,
				duration = OUT.duration,
				ease = OUT.ease,
				onComplete = function()
					shown:set(false)
				end,
			}
			moving = anime.animate(phase, motion.params(closing))
		end
	end)
	return ui.modal {
		open = function()
			return shown:get()
		end,
		on_close = function()
			if props.on_close then props.on_close() else open:set(false) end
		end,
		label = props.label,
		w = props.w,
		h = props.h,
		placement = props.placement,
		p = 0,
		gap = 0,
		rounded = "$zeron.dialog.radius",
		bg = "#00000000",
		border = 0,
		shadow = "$zeron.dialog.stage",
		dismiss_on_backdrop = props.dismissable,
		build = function()
			return ui.column {
				ref = props.ref,
				w_full = true,
				h_full = props.h ~= nil,
				props.panel(phase),
			}
		end,
	}
end

local function panel(props: ContainerProps): ContainerProps
	glass.style(props, "menu")
	props.bg = function()
		return if material.menus_see_through() then "$zeron.dialog.tint" else "$zeron.dialog.solid"
	end
	props.rounded = "$zeron.dialog.radius"
	props.shadow = "$zeron.dialog.shadow"
	return props
end

export type SheetProps = {
	open: State<boolean>,
	dismissable: boolean?,
	on_close: (() -> ())?,
	title: string | Message | () -> string,
	description: (string | Message | () -> string)?,
	side: ("end" | "bottom")?,
	size: number?,
	foot: Node?,
	[number]: Child,
}

local EDGE = 8

M.Sheet = ui.component(function(props: SheetProps): Node
	local open = props.open
	local bottom = props.side == "bottom"
	local children: { any } = {}
	for _, c in ipairs(props :: any) do
		table.insert(children, c)
	end
	local width = props.size or (ui.theme.get("zeron.dialog.sheet") :: number)
	local box = ui.ref()
	local foot = ui.use_state(nil :: number?)
	if not bottom then
		ui.effect(function()
			foot:get()
			if box:get() and (box.height or 0) > 0 then
				ui.after(32, function()
					local el = box:peek()
					if el then
						local next_foot = (el.y or 0) + (box.height or 0)
						local prev = foot:peek()
						if prev == nil or math.abs(prev - next_foot) >= 0.5 then
							foot:set(next_foot)
						end
					end
				end)
			end
		end)
	end
	local function height(): number?
		if bottom then
			return props.size or 360
		end
		local at = foot:get()
		return if at then at - EDGE else nil
	end
	local function travel(): number
		return if bottom then (height() or 0) + EDGE else width + EDGE
	end
	return stage {
		open = open,
		label = props.title,
		dismissable = props.dismissable ~= false,
		on_close = props.on_close,
		w = if bottom then "$zeron.dialog.lg" else width,
		h = height,
		ref = box,
		placement = { x = if bottom then "center" else "end", y = "end", inset = EDGE },
		panel = function(phase: State<number>): Node
			return ui.column {
				w_full = true,
				h_full = true,
				x = function()
					return if bottom then 0 else travel() * (1 - phase:get())
				end,
				y = function()
					return if bottom then travel() * (1 - phase:get()) else 0
				end,
				ui.column(panel {
				w_full = true,
				h_full = true,
				p = 0,
				gap = 0,
				overflow = "hidden",
				ui.row {
					px = "$space.5",
					pt = "$space.5",
					pb = "$space.4",
					gap = "$space.3",
					items = "start",
					shrink = 0,
					ui.column {
						grow = 1,
						min_w = 0,
						gap = "$zeron.space.tight",
						ui.text { props.title, literal = true, heading = 2, text_size = "$font.size.lg", line_height = "$font.line.lg", weight = "$font.weight.semibold", color = "$text.primary" },
						if props.description
							then ui.text { props.description, literal = true, text_size = "$font.size.md", line_height = 20, color = "$text.secondary", wrap = true }
							else nil,
					},
					if props.foot
						then nil
						else ui.div {
							mt = ui.raw(-2, "centres the × on the title's line"),
							mr = ui.raw(-4, "the ×'s glyph on the sheet's padding edge"),
							IconButton {
								icon = "close",
								label = locale.t("common.close"),
								tooltip = false,
								on_click = function()
									open:set(false)
								end,
							},
						},
				},
				ui.scroll {
					grow = 1,
					min_h = 0,
					w_full = true,
					fade = { 12, 12 },
					fade_overflow = true,
					ui.column { w_full = true, px = "$space.5", pb = "$space.5", gap = "$space.4", table.unpack(children) },
				},
				if props.foot
					then ui.row {
						shrink = 0,
						px = "$space.5",
						py = "$space.4",
						gap = "$space.2",
						justify = "end",
						items = "center",
						border_sides = { 1, 0, 0, 0 },
						border_color = "$border.subtle",
						props.foot,
					}
					else nil,
				}),
			}
		end,
	}
end)

return M
