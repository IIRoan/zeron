local motion = require("@self/motion")
local Icon = require("@self/icon")
local StatusGlyph = require("@self/status_glyph")
local IconButton = require("@self/icon_button").IconButton
local Button = require("@self/button")
local glass = require("@self/glass")
local control = require("@self/control")
local locale = require("@self/locale")

local M = {}

export type Tone = "neutral" | "info" | "success" | "warning" | "danger"
export type Toast = {
	title: string | Message,
	body: (string | Message)?,
	tone: Tone?,
	action: { label: string | Message, run: string | (any) -> (), value: any?, keep: boolean? }?,
	duration: number?,
	key: string?,
	-- Never pushed out of sight by later ones (a chat that needs you).
	stays: boolean?,
}

local MAX = 3
local DURATION: { [Tone]: number } = { neutral = 6000, info = 6000, success = 6000, warning = 7000, danger = 0 }
local function glyph(tone: Tone): Node
	if tone == "success" or tone == "warning" or tone == "danger" then
		return StatusGlyph { kind = if tone == "success" then "done" elseif tone == "warning" then "waiting" else "failed" }
	end
	return ui.div { color = if tone == "info" then "$zeron.tone.info.ink" else "$text.secondary", Icon { name = "info-circle", size = 16 } }
end

local toasts = ui.state("ds_toasts", {} :: { any })
local hovered = ui.state("ds_toasts_hovered", false)
local next_id = ui.state("ds_toasts_next", 0)
local fronts = ui.state("ds_toasts_fronts", 0)
local floor_ok, floor = pcall(ui.shared, "toast_floor", 16)
local function foot(): number
	local at = if floor_ok and floor then floor:get() else nil
	return if type(at) == "number" then at else 16
end
local actions: { [string]: (any) -> () } = {}
local declared = ui.state("ds_toasts_declared", 0)
local FN = "fn:"

M.put_away = ui.state("ds_toasts_put_away", {} :: { [string]: boolean })

do
	local kept = {}
	for _, t in toasts:peek() do
		if not (t.action and string.sub(t.action.run, 1, #FN) == FN) then
			table.insert(kept, t)
		end
	end
	if #kept ~= #toasts:peek() then
		toasts:set(kept)
	end
end

function M.action(name: string, run: (any) -> ())
	actions[name] = run
	declared:set(declared:peek() + 1)
end

function M.dismiss(id: number)
	local i = toasts:index_of("id", id)
	if i then
		toasts:remove(i)
		actions[`{FN}{id}`] = nil
	end
end

function M.put_away_key(key: string)
	for _, t in toasts:peek() do
		if t.key == key then
			M.dismiss(t.id)
			return
		end
	end
end

local function kept_action(given: any, id: number): any
	if not given then
		return nil
	end
	local run = given.run
	if type(run) == "function" then
		local name = `{FN}{id}`
		actions[name] = run
		run = name
	end
	return { label = control.text(given.label) or "", run = run, value = given.value, keep = given.keep }
end

function M.show(given: Toast): number
	local t = table.clone(given) :: any
	t.title = control.text(given.title) or ""
	t.body = control.text(given.body)
	local tone: Tone = t.tone or "neutral"
	for _, existing in toasts:peek() do
		local same = if t.key
			then existing.key == t.key
			else existing.key == nil and existing.title == t.title and existing.body == t.body and existing.tone == tone
		if same and (existing.title ~= t.title or existing.body ~= t.body) then
			-- The same matter, said anew: the new words take its place.
			M.dismiss(existing.id)
			break
		end
		if same then
			local i = toasts:index_of("id", existing.id)
			if i then
				toasts:set_key({ i, "shown" }, ui.now())
			end
			return existing.id
		end
	end
	local id = next_id:peek() + 1
	next_id:set(id)
	toasts:push({
		id = id,
		key = t.key,
		group = t.group,
		stays = t.stays == true or nil,
		title = t.title,
		body = t.body,
		tone = tone,
		action = kept_action(given.action, id),
		duration = t.duration or DURATION[tone],
		shown = ui.now(),
	})
	return id
end

function M.sync(group: string, wanted: { Toast })
	local want: { [string]: Toast } = {}
	for _, w in wanted do
		want[w.key :: string] = w
	end
	for _, t in table.clone(toasts:peek()) do
		if t.group == group then
			local w = want[t.key]
			if w and control.text(w.title) == t.title and control.text(w.body) == t.body then
				want[t.key] = nil
			else
				M.dismiss(t.id)
			end
		end
	end
	for _, w in wanted do
		if want[w.key :: string] then
			local t = table.clone(w) :: any
			t.group = group
			M.show(t)
		end
	end
end

local Card = ui.component(function(props: { toast: any }): Node
	local t = props.toast
	local tone: Tone = t.tone
	if t.duration > 0 then
		local timer: any = nil
		ui.effect(function()
			local i = toasts:index_of("id", t.id)
			local now = if i then toasts:get()[i] else nil
			if not now then
				return
			end
			if timer then
				timer:cancel()
			end
			timer = anime.createTimer {
				duration = math.max(1, t.duration - (ui.now() - now.shown)),
				onComplete = function()
					M.dismiss(t.id)
				end,
			}
			timer.paused = hovered:peek()
		end)
		ui.effect(function()
			local paused = hovered:get()
			if timer then
				timer.paused = paused
			end
		end)
		ui.on_cleanup(function()
			if timer then
				timer:cancel()
			end
		end)
	end
	local card: ContainerProps = {
		w = "$zeron.toast.width",
		min_h = 48,
		pl = "$space.3",
		pr = "$space.2",
		py = "$space.2",
		gap = "$space.2",
		items = "center",
		role = if tone == "danger" then "alert" else "status",
		live = if tone == "danger" then "assertive" else "polite",
		ui.div { shrink = 0, glyph(tone) },
		ui.column {
			grow = 1,
			min_w = 0,
			ui.text { t.title, literal = true, text_size = "$font.size.md", line_height = "$font.line.md", weight = "$font.weight.medium", color = "$text.primary", wrap = true },
			if t.body
				then ui.text { t.body, literal = true, text_size = "$font.size.sm", line_height = "$font.line.sm", color = "$text.tertiary", wrap = true }
				else nil,
		},
		if t.action
			then Button {
				t.action.label,
				size = "sm",
				tone = "secondary",
				shrink = 0,
				on_click = function()
					local run = actions[t.action.run]
					if not t.action.keep then
						M.dismiss(t.id)
					end
					if run then
						run(t.action.value)
					end
				end,
			}
			else nil,
		IconButton {
			icon = "close",
			label = locale.t("common.dismiss"),
			size = "sm",
			tone = "quiet",
			tooltip = false,
			on_click = function()
				if t.key then
					M.put_away:set_key(t.key, true)
				end
				M.dismiss(t.id)
			end,
		},
	}
	glass.style(card, "menu")
	return ui.row(card)
end)

local function Stack(up: () -> boolean, right: (() -> number)?): Node
	local visible = ui.computed(function(): { any }
		if not up() then
			return {}
		end
		declared:get()
		local list = {}
		for _, t in toasts:get() do
			if not t.action or actions[t.action.run] then
				table.insert(list, t)
			end
		end
		-- The last MAX: those that stay first, then the newest.
		local room, up_now = MAX, {} :: { [number]: boolean }
		for _, stays in { true, false } do
			for i = #list, 1, -1 do
				if (list[i].stays == true) == stays and (room > 0 or stays) then
					up_now[i] = true
					room -= 1
				end
			end
		end
		local out = {}
		for i, t in list do
			if up_now[i] then
				table.insert(out, t)
			end
		end
		return out
	end)
	return ui.each(visible, function(t: any): Node
		return Card { toast = t }
	end, {
		key = function(t: any)
			return t.id
		end,
		animate = motion.layout({ duration = 260, ease = "out(3)" }),
		enter = motion.transition({ opacity = { 0, 1 }, y = { 16, 0 }, duration = 260, ease = "out(3)" }),
		exit = motion.transition({ opacity = { 1, 0 }, scale = { 1, 0.96 }, duration = 160, ease = "in(2)" }),
		absolute = true,
		right = right or 16,
		bottom = foot,
		gap = "$space.2",
		items = "end",
		on_hover = function(inside: boolean)
			hovered:set(inside)
		end,
	})
end

local Front = ui.component(function(props: { up: () -> boolean }): Node
	local up = ui.computed(props.up)
	ui.effect(function()
		if up:get() then
			fronts:set(fronts:peek() + 1)
			ui.on_cleanup(function()
				fronts:set(math.max(0, fronts:peek() - 1))
			end)
		end
	end)
	return Stack(function(): boolean
		return up:get()
	end)
end)

-- `right`: how far off the window's right it stands, 16 unless said (a
-- column there keeps its corner).
function M.Host(props: { front: (() -> boolean)?, right: (() -> number)?, [any]: any }?): Node
	local front = if props then props.front else nil
	if front then
		return Front { up = front }
	end
	return Stack(function(): boolean
		return fronts:get() == 0
	end, if props then props.right else nil)
end

return M
