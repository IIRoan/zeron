local glass_tint = require("@self/glass_tint")

local M = {}

M.frosted = ui.persist("frosted", true)

M.blur = ui.shared("window.blur", nil :: number?)

function M.glass_theme(): { [string]: any }?
	local keep = glass_tint.clarity(M.blur:get())
	if keep >= 1 then
		return nil
	end
	local tint = ui.theme.get("glass.tint")
	local thicker = if tint == nil then nil else glass_tint.thicker(tostring(tint), keep)
	return if thicker then { background = thicker } else nil
end

function M.solid_theme(): { [string]: any }?
	if M.see_through() then
		return nil
	end
	local out: { [string]: any } = {
		["zeron.island.tint"] = "$zeron.menu.solid",
		["zeron.island.blur"] = 0,
	}
	return out
end

-- Graphite is opaque everywhere: while any blur is on screen zgx redraws the
-- whole window every frame, a streamed reply's included.
function M.see_through(): boolean
	return false
end

function M.menus_see_through(): boolean
	return M.see_through()
end

function M.pick(tint: string, solid: string): () -> string
	return function(): string
		return if M.see_through() then tint else solid
	end
end

return M
