-- Zeron's own themes wear Zeron 1's colours: its accent, its main button and its states.
local WORN: { [string]: { [string]: string } } = {
	dark = {
		accent = "#9277b0ff",
		["accent.hover"] = "#9e85bbff",
		["accent.text"] = "#ffffffff",
		["zeron.accent.active"] = "#83699fff",
		["zeron.accent.fill"] = "#9277b0ff",
		["zeron.accents.default"] = "#9277b0ff",
		["focus.ring"] = "#9277b099",
		["zeron.switch.on"] = "#9277b0c7",
		["zeron.primary.bg"] = "#ececeeff",
		["zeron.primary.hover"] = "#ffffffff",
		["zeron.primary.active"] = "#d2d2d7ff",
		["zeron.primary.text"] = "#0b0b0cff",
		danger = "#f87171ff",
		warning = "#facc15ff",
		success = "#34d399ff",
		info = "#60a5faff",
		["zeron.status.input"] = "#93a3feff",
		["zeron.status.approval"] = "#e9a64bff",
		["zeron.status.done"] = "#5dc496ff",
		["zeron.status.failed"] = "#f9837bff",
		["zeron.git.modified"] = "#e9a64bff",
		["zeron.diff.added"] = "#5dc496ff",
	},
	light = {
		accent = "#7a55c4ff",
		["accent.hover"] = "#6d48b8ff",
		["accent.text"] = "#ffffffff",
		["zeron.accent.active"] = "#603da8ff",
		["zeron.accent.fill"] = "#7a55c4ff",
		["zeron.accents.default"] = "#7a55c4ff",
		["focus.ring"] = "#7a55c499",
		selection = "#7a55c433",
		["zeron.switch.on"] = "#7a55c4d1",
		["zeron.primary.bg"] = "#1b1b1dff",
		["zeron.primary.hover"] = "#2d2d31ff",
		["zeron.primary.active"] = "#000000ff",
		["zeron.primary.text"] = "#ffffffff",
		danger = "#d92d20ff",
		warning = "#b25e09ff",
		success = "#12805cff",
		info = "#0b6bcbff",
		["zeron.status.input"] = "#5e6ad5ff",
		["zeron.status.approval"] = "#b47501ff",
		["zeron.status.done"] = "#039062ff",
		["zeron.status.failed"] = "#c54744ff",
		["zeron.git.modified"] = "#b47501ff",
		["zeron.diff.added"] = "#03754fff",
	},
}

local function wearing(kind: string, slots: any, keys: { string }): { [string]: string }
	local app = mount("theme_check_fixture.luau")
	app:frames(4)
	app:set_state("theme_check.kind", kind)
	app:set_state("theme_check.slots", slots)
	app:set_state("theme_check.keys", keys)
	app:command("wear")
	app:frames(4)
	app:command("read")
	app:frames(4)
	return (app:state("theme_check.report") :: any).asked
end

for _, kind in { "dark", "light" } do
	test(`Zeron's own {kind} theme wears Zeron 1's accent, main button and states`, function()
		local keys = {}
		for k in WORN[kind] do
			table.insert(keys, k)
		end
		local asked = wearing(kind, {}, keys)
		for _, k in keys do
			expect(`{k} {asked[k]}`).to_be(`{k} {WORN[kind][k]}`)
		end
	end)
end

test("another theme keeps its own, and takes none of Zeron's", function()
	local p = {
		id = "other",
		name = "Other",
		background = "#1a1b26",
		raised = "#24283b",
		text = "#c0caf5",
		muted = "#a9b1d6",
		faint = "#737aa2",
		accent = "#7aa2f7",
		danger = "#f7768e",
		warning = "#e0af68",
		success = "#9ece6a",
		syntax = table.create(12, "#c0caf5"),
	}
	local asked = wearing("dark", { dark = p }, { "accent", "zeron.switch.on", "zeron.status.woke", "zeron.status.dot.woke", "zeron.primary.bg" })
	expect(asked.accent).to_be("#7aa2f7ff")
	expect(asked["zeron.switch.on"]).to_be("#7aa2f7ff")
	expect(asked["zeron.status.woke"]).to_be("#e0af68ff")
	expect(asked["zeron.status.dot.woke"]).to_be("#e0af68ff")
	expect(asked["zeron.primary.bg"]).to_be("#c0caf5ff")
end)
