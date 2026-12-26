local locale = require("@self/locale")

local recipe = ui.variants {
	base = {
		items = "center",
		justify = "center",
		shrink = 0,
		weight = "$font.weight.medium",
	},
	variants = {
		look = {
			cap = { px = "$space.1", rounded = "$radius.sm", border = 1, border_color = "$border.strong", bg = "$hover" },
			plain = {},
		},
		size = {
			sm = { h = 16, min_w = 16, text_size = "$zeron.kbd.sm" },
			md = { h = 20, min_w = 20, text_size = "$font.size.sm" },
		},
		tone = {
			quiet = { color = "$text.tertiary" },
			normal = { color = "$text.secondary" },
			disabled = { color = "$text.disabled" },
			-- In a button: the button's own ink, a step back from its label.
			inherit = { opacity = 0.8 },
		},
	},
	compound = {
		{ look = "plain", min_w = 0, weight = "$font.weight.regular" },
	},
	defaults = { look = "cap", size = "sm", tone = "normal" },
}

export type Look = "cap" | "plain"
export type Size = "sm" | "md"
export type Tone = "quiet" | "normal" | "disabled" | "inherit"
export type Props = {
	keys: string?,
	text: string?,
	look: Look?,
	size: Size?,
	tone: (Tone | () -> Tone)?,
}

local MODS: { { string } } = { { "ctrl", "⌃" }, { "alt", "⌥" }, { "shift", "⇧" }, { "cmd", "⌘" } }
local NAMED: { [string]: string } = {
	enter = "↵",
	["return"] = "↵",
	backspace = "⌫",
	delete = "⌦",
	escape = "⎋",
	tab = "⇥",
	space = "Space",
	up = "↑",
	arrowup = "↑",
	down = "↓",
	arrowdown = "↓",
	left = "←",
	arrowleft = "←",
	right = "→",
	arrowright = "→",
}
local ARROWS: { [string]: string } = { Up = "↑", Down = "↓", Left = "←", Right = "→" }
local mac = string.find(ui.shortcut_text("cmd+a"), "⌘", 1, true) ~= nil

local function split(spec: string): { string }
	if not mac then
		local out: { string } = {}
		for part in string.gmatch(ui.shortcut_text(spec), "[^+]+") do
			table.insert(out, ARROWS[part] or part)
		end
		return out
	end
	local held: { [string]: boolean } = {}
	local key: string? = nil
	for part in string.gmatch(string.lower(spec), "[^+]+") do
		if part == "option" then
			part = "alt"
		elseif part == "control" then
			part = "ctrl"
		end
		if part == "cmd" or part == "shift" or part == "alt" or part == "ctrl" then
			held[part] = true
		else
			key = NAMED[part] or string.upper(part)
		end
	end
	local out: { string } = {}
	for _, m in MODS do
		if held[m[1]] then
			table.insert(out, m[2])
		end
	end
	if key then
		table.insert(out, key)
	end
	return out
end

local SPOKEN: { [string]: string } = {
	["⌘"] = "ds.kbd.spoken.command",
	["⇧"] = "ds.kbd.spoken.shift",
	["⌥"] = "ds.kbd.spoken.option",
	["⌃"] = "ds.kbd.spoken.control",
	["↩"] = "ds.kbd.spoken.return",
	["⌫"] = "ds.kbd.spoken.delete",
	["⌦"] = "ds.kbd.spoken.forward_delete",
	["⎋"] = "ds.kbd.spoken.escape",
	["⇥"] = "ds.kbd.spoken.tab",
	["↑"] = "ds.kbd.spoken.up",
	["↓"] = "ds.kbd.spoken.down",
	["←"] = "ds.kbd.spoken.left",
	["→"] = "ds.kbd.spoken.right",
	Space = "ds.kbd.space",
}
local function spoken(parts: { string }): string
	local words: { string } = {}
	for _, p in parts do
		local key = SPOKEN[p]
		table.insert(words, if key then locale.s(key) else p)
	end
	return table.concat(words, " ")
end

local function shown(part: string): string
	return if part == "Space" then locale.s("ds.kbd.space") else part
end

return function(props: Props): Node
	local look = props.look or "cap"
	local parts = if props.text then { props.text } else split(props.keys or "")
	local style = { look = look, size = props.size or "sm", tone = props.tone or "normal" } :: any
	local function said(): string
		return spoken(parts)
	end
	-- A chord is one key hint: one box, however many keys.
	return ui.row {
		variants = recipe(style),
		role = "img",
		label = said,
		ui.text {
			function(): string
				local out: { string } = {}
				for _, p in parts do
					table.insert(out, shown(p))
				end
				return table.concat(out, if mac then "" else "+")
			end,
			literal = true,
			aria_hidden = true,
		},
	}
end
