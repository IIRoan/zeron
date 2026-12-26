-- One glyph per meaning, in a 16 box, everywhere a state shows: a chat, a
-- service, a toast, an empty pane. Nothing for idle.
local Icon = require("@self/icon")
local motion = require("@self/motion")

export type Kind = "working" | "waiting" | "done" | "failed" | "running" | "idle"
export type Props = { kind: Kind | () -> Kind, label: Label? }

local BOX, DOT, HALO = 16, 6, 12
local PULSE = 1600

local function circle(size: number, ink: string, extra: { [string]: any }?): Node
	local p: { [any]: any } = {
		absolute = true,
		left = (BOX - size) / 2,
		top = (BOX - size) / 2,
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
local function pulse(ink: string): Node
	local playing = false
	return circle(DOT, ink, {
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

local function box(kind: Kind): Node
	if kind == "working" then
		return ui.div { w = BOX, h = BOX, relative = true, pulse("$zeron.status.working"), circle(DOT, "$zeron.status.working") }
	elseif kind == "waiting" then
		return ui.div { w = BOX, h = BOX, relative = true, circle(HALO, "$warning", { opacity = 0.25 }), circle(DOT, "$warning") }
	elseif kind == "running" then
		return ui.div { w = BOX, h = BOX, relative = true, circle(DOT, "$success") }
	elseif kind == "done" then
		return ui.div { color = "$success", Icon { name = "check", size = BOX } }
	elseif kind == "failed" then
		return ui.div { color = "$danger", Icon { name = "close", size = BOX } }
	end
	return ui.div { w = BOX, h = BOX }
end

return function(props: Props): Node
	local kind = props.kind
	return ui.div {
		w = BOX,
		h = BOX,
		shrink = 0,
		role = if props.label then "img" else nil,
		label = props.label,
		aria_hidden = if props.label then nil else true,
		if type(kind) == "function"
			then ui.switch(kind, {
				working = box("working"),
				waiting = box("waiting"),
				running = box("running"),
				done = box("done"),
				failed = box("failed"),
				idle = box("idle"),
			})
			else box(kind :: Kind),
	}
end
