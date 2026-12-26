-- The composer's box: what's over the words (an ask's strip, chips), the
-- words, then the bar of controls along its foot. It only ever changes in
-- height, so nothing in it moves sideways as it grows.
local M = {}

local LINE = 20
local TEXT_PAD = 8
local CONTROL = 28
M.BORDER = 1
-- Four from the outer edge, its hairline counted.
M.INSET = 3
-- The words' own edge, twelve from the outer one.
M.TEXT_SIDE = 11
M.TEXT_REST, M.TEXT_OPEN, M.TEXT_MAX = 36, 76, 240
M.TEXT_MAX_VIEWPORT = M.TEXT_MAX - TEXT_PAD * 2

export type Sample = { unwrapped_width: number, wrapped_height: number, line_height: number }
export type Input = {
	width: number,
	sample: Sample?,
	header_height: number,
	header_gap: number,
	open: boolean,
	headed: boolean,
}
export type Geometry = {
	width: number,
	natural_height: number,
	height: number,
	header_height: number,
	line_height: number,
	text: { top: number, height: number },
}

function M.measurement(width: number): { left: number, width: number }
	return { left = M.TEXT_SIDE, width = math.max(0, width - M.BORDER * 2 - M.TEXT_SIDE * 2) }
end

function M.estimate(text: string, line_height: number): Sample?
	local need = M.capped_lines(line_height)
	local lines, at = 1, 1
	while lines < need do
		local newline = string.find(text, "\n", at, true)
		if newline == nil then
			return nil
		end
		lines += 1
		at = newline + 1
	end
	return M.estimate_lines(lines, line_height)
end

function M.capped_lines(line_height: number): number
	return math.ceil(M.TEXT_MAX_VIEWPORT / math.max(1, line_height))
end

function M.estimate_lines(lines: number, line_height: number): Sample?
	local need = M.capped_lines(line_height)
	if lines < need then
		return nil
	end
	return { unwrapped_width = 0, wrapped_height = need * line_height, line_height = line_height }
end

-- The same to look at: its width and how tall the words would be past the cap
-- draw nothing.
function M.same_target(a: Geometry, b: Geometry): boolean
	return a.height == b.height
		and a.header_height == b.header_height
		and a.line_height == b.line_height
		and a.text.top == b.text.top
		and a.text.height == b.text.height
end

function M.calculate(p: Input): Geometry
	local head = if p.headed then math.max(0, p.header_height) else 0
	local line_height = if p.sample then math.max(1, p.sample.line_height) else LINE
	local words = if p.sample then math.max(p.sample.wrapped_height, line_height) else line_height
	local natural = words + TEXT_PAD * 2
	local box = math.clamp(natural, if p.open then M.TEXT_OPEN else M.TEXT_REST, M.TEXT_MAX)
	local top = if head > 0 then head + p.header_gap else M.INSET + TEXT_PAD
	local rest = top - TEXT_PAD + CONTROL + M.INSET + M.BORDER * 2
	return {
		width = math.max(0, p.width),
		natural_height = natural + rest,
		height = box + rest,
		header_height = head,
		line_height = line_height,
		text = { top = top, height = box - TEXT_PAD * 2 },
	}
end

return M
