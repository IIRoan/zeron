local Layout = require("@ds/composer_layout")
local M = {}

local function mix(a: number, b: number, p: number): number
	return a + (b - a) * p
end

function M.frame(from: Layout.Geometry, to: Layout.Geometry, progress: number): Layout.Geometry
	local p = math.clamp(progress, 0, 1)
	if p == 1 then
		return to
	end
	local g = table.clone(to)
	g.height = mix(from.height, to.height, p)
	g.header_height = mix(from.header_height, to.header_height, p)
	g.text = { top = mix(from.text.top, to.text.top, p), height = mix(from.text.height, to.text.height, p) }
	return g
end

local function same_shape(a: Layout.Geometry, b: Layout.Geometry): boolean
	return a.height == b.height
		and a.header_height == b.header_height
		and a.text.top == b.text.top
		and a.text.height == b.text.height
end

function M.same_destination(a: Layout.Geometry, b: Layout.Geometry): boolean
	return a.width == b.width and same_shape(a, b)
end

-- The editor's own height: all the room it is on its way to, so its words are
-- laid out once while the box around them grows.
function M.editor_height(shown: Layout.Geometry, dest: Layout.Geometry, pending: Layout.Sample?): number
	local h = math.max(shown.text.height, dest.text.height)
	if pending then
		h = math.max(h, math.min(Layout.TEXT_MAX_VIEWPORT, math.max(pending.wrapped_height, pending.line_height)))
	end
	return h
end

local function is_single_line_growth(shown: Layout.Geometry, next: Layout.Geometry): boolean
	if shown.header_height ~= next.header_height then
		return false
	end
	local delta = next.text.height - shown.text.height
	return delta > 0 and delta <= math.max(1, next.line_height) * 1.5 + 0.01
end

function M.use(target: ReadOnlyState<Layout.Geometry>, snap: State<number>?, settlement: ReadOnlyState<{ revision: number, status: string }>?)
	local motion = require("@self/motion")
	local initial = target:peek()
	local origin = ui.use_state(initial)
	local destination = ui.use_state(initial)
	local progress = ui.use_state(1)
	local active = ui.use_state(false)
	local frame = ui.computed(function(): Layout.Geometry
		return M.frame(origin:get(), destination:get(), progress:get())
	end)
	local run: any = nil
	local alive, generation = true, 0
	local snap_seen = if snap then snap:peek() else nil
	local settling = ui.use_state(false)
	local cancel_ack: (() -> ())? = nil
	local function cancel()
		generation += 1
		if run then
			run:cancel()
			run = nil
		end
		active:set(false)
	end
	local function settle(next: Layout.Geometry)
		cancel()
		ui.batch(function()
			origin:set(next)
			destination:set(next)
			progress:set(1)
		end)
	end
	ui.effect(function()
		local next = target:get()
		local reduced = motion.reduced()
		if cancel_ack then cancel_ack(); cancel_ack = nil end
		if snap then
			local n = snap:get()
			if n ~= snap_seen then
				snap_seen = n
				settling:set(true)
			end
		end
		if reduced then
			settle(next)
			settling:set(false)
			return
		end
		if settling:peek() then
			local measured = if settlement then settlement:get() else { revision = 0, status = "ready" }
			settle(next)
			if measured.status == "ready" then
				local context, revision = snap_seen, measured.revision
				cancel_ack = ui.after(0, function()
					local current = if settlement then settlement:peek() else measured
					if alive and context == snap_seen and current.status == "ready"
						and current.revision == revision and M.same_destination(target:peek(), next) then
						settling:set(false)
					end
				end)
			end
			return
		end
		if M.same_destination(destination:peek(), next) then
			destination:set(next)
			return
		end
		local shown = frame:peek()
		if same_shape(shown, next) or is_single_line_growth(shown, next) then
			settle(next)
			return
		end
		cancel()
		local own = generation
		ui.batch(function()
			origin:set(shown)
			destination:set(next)
			progress:set(0)
			active:set(true)
		end)
		run = anime.animate(progress, {
			value = 1, duration = 220, ease = "out(3)",
			onComplete = function()
				if alive and generation == own then
					run = nil
					active:set(false)
				end
			end,
		})
	end)
	ui.on_cleanup(function()
		alive = false
		if cancel_ack then cancel_ack() end
		cancel()
	end)
	return { frame = frame, origin = origin, destination = destination, progress = progress, active = active, settling = settling }
end

return M
