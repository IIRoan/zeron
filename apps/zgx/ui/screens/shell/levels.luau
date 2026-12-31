--!strict
-- Which level of tabs has the keys: the page (its tab is the chat's), the panel or the dock. Closing, stepping, opening and reopening tabs
-- act on that one. The panel and the dock say what they do as they show (`add`); the page is screens/shell/session_tabs.

local M = {}

export type Name = "page" | "panel" | "dock"
export type Level = {
	shown: () -> boolean,
	-- Its own content has the keys though nothing in the interface does (a terminal, a web page).
	holds: (() -> boolean)?,
	focus: () -> (),
	close: () -> (),
	step: (by: number) -> (),
	new: () -> (),
	reopen: () -> (),
}

local ORDER: { Name } = { "page", "panel", "dock" }

M.taken = ui.state("shell_level", "page" :: Name)
local levels: { [string]: Level } = {}
local known = ui.state("shell_levels", 0)

-- A level that was asked for before it was there (a dock shown again, under load half a second later), and the presses until then.
local late: { name: Name, presses: number }? = nil
local presses = 0

function M.add(name: Name, level: Level): () -> ()
	levels[name] = level
	known:set(known:peek() + 1)
	local asked = late
	if asked and asked.name == name then
		late = nil
		if asked.presses == presses then
			M.take(name)
		end
	end
	return function()
		if levels[name] == level then
			levels[name] = nil
			known:set(known:peek() + 1)
		end
	end
end

local function shown(name: Name): boolean
	local level = levels[name]
	return level ~= nil and level.shown()
end

M.now = ui.computed(function(): Name
	known:get()
	for _, name in { "panel", "dock" } :: { Name } do
		local level = levels[name]
		if level and level.holds and level.shown() and level.holds() then
			return name
		end
	end
	local taken = M.taken:get()
	return if shown(taken) then taken else "page"
end)
function M.on(name: Name): () -> boolean
	return function(): boolean
		return M.now:get() == name
	end
end

-- Focus and presses are heard inside first: a level claims one, then the window's own handler lets go of any not claimed.
local claimed = false
function M.claim(name: Name)
	claimed = true
	if M.taken:peek() ~= name then
		M.taken:set(name)
	end
end
function M.moved(e: any)
	if type(e) == "table" and e.x then
		presses += 1
	end
	if not claimed and M.taken:peek() ~= "page" then
		M.taken:set("page")
	end
	claimed = false
end

-- Its content has the focus already (a tab clicked in its strip).
function M.set(name: Name)
	M.taken:set(name)
end
function M.take(name: Name)
	M.taken:set(name)
	local then_ = presses
	late = nil
	-- (A level just shown has its content by the next frame.)
	ui.after(0, function()
		local level = levels[name]
		if level and M.taken:peek() == name and level.shown() then
			level.focus()
		elseif not level and M.taken:peek() == name then
			late = { name = name, presses = then_ }
		end
	end)
end
-- (A level that goes gives the keys back to the page.)
ui.effect(function()
	known:get()
	local name = M.taken:get()
	local level = levels[name]
	if name ~= "page" and level and not level.shown() then
		ui.after(0, function()
			if M.taken:peek() == name and not shown(name) then
				M.take("page")
			end
		end)
	end
end)

function M.cycle(by: number)
	local open: { Name } = {}
	for _, name in ORDER do
		if shown(name) then
			table.insert(open, name)
		end
	end
	if #open == 0 then
		return
	end
	local at = table.find(open, M.now:peek()) or 1
	M.take(open[(at - 1 + by) % #open + 1])
end

local function act(what: string, by: number?)
	local level: any = levels[M.now:peek()]
	if level then
		level[what](by)
	end
end
function M.close()
	act("close")
end
function M.step(by: number)
	act("step", by)
end
function M.new()
	act("new")
end
function M.reopen()
	act("reopen")
end

return M
