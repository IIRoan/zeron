-- One glyph per meaning, in a 16 box, everywhere a state shows: a chat, a
-- service, a toast, an empty pane. Nothing for idle.
local Icon = require("@self/icon")
local motion = require("@self/motion")

export type Kind = "working" | "waiting" | "done" | "failed" | "running" | "idle"
-- `size`: its box, 16 unless asked otherwise; what is in it keeps its share.
export type Props = { kind: Kind | () -> Kind, label: Label?, size: number? }

local BOX, DOT, HALO = 16, 6, 12
local PULSE = 1600

local function circle(side: number, share: number, ink: string, extra: { [string]: any }?): Node
	local size = math.max(4, math.floor(side * share / BOX + 0.5))
	local p: { [any]: any } = {
		absolute = true,
		left = (side - size) / 2,
		top = (side - size) / 2,
		w = size,
		h = size,
		rounded = "$radius.full",
		bg = ink,
	}
	for k, v in extra or {} do
		p[k] = v
	end
	return ui.div(p)
end

-- The one loop on screen, and only while it can be seen.
local function pulse(side: number, ink: string): Node
	local playing = false
	return circle(side, DOT, ink, {
		opacity = 0,
		on_visible = function(visible: boolean, el: Element)
			if visible and not playing and not motion.reduced_now() then
				playing = true
				local run: any = anime.animate(el, {
					scale = { 1, 2.4 },
					opacity = { 0.45, 0 },
					duration = PULSE,
					ease = "out(2)",
					loop = true,
					frameRate = 15,
				})
				run.currentTime = ui.now() % PULSE
			elseif not visible and playing then
				playing = false
				anime.utils.remove(el)
			end
		end,
	})
end

local function box(kind: Kind, side: number): Node
	if kind == "working" then
		return ui.div { w = side, h = side, relative = true, pulse(side, "$zeron.status.working"), circle(side, DOT, "$zeron.status.working") }
	elseif kind == "waiting" then
		return ui.div { w = side, h = side, relative = true, circle(side, HALO, "$zeron.status.approval", { opacity = 0.25 }), circle(side, DOT, "$zeron.status.approval") }
	elseif kind == "running" then
		return ui.div { w = side, h = side, relative = true, circle(side, DOT, "$success") }
	elseif kind == "done" then
		return ui.div { color = "$success", Icon { name = "check", size = side } }
	elseif kind == "failed" then
		return ui.div { color = "$danger", Icon { name = "close", size = side } }
	end
	return ui.div { w = side, h = side }
end

return function(props: Props): Node
	local kind, side = props.kind, props.size or BOX
	return ui.div {
		w = side,
		h = side,
		shrink = 0,
		role = if props.label then "img" else nil,
		label = props.label,
		aria_hidden = if props.label then nil else true,
		if type(kind) == "function"
			then ui.switch(kind, {
				working = box("working", side),
				waiting = box("waiting", side),
				running = box("running", side),
				done = box("done", side),
				failed = box("failed", side),
				idle = box("idle", side),
			})
			else box(kind :: Kind, side),
	}
end
