local M = {}

export type Size = "sm" | "md" | "lg"

M.H = { sm = 24, md = 30, lg = 34 } :: { [Size]: number }
M.RADIUS = { sm = "$radius.md", md = "$radius.md", lg = "$radius.md" } :: { [Size]: string }
M.TEXT = { sm = "$font.size.sm", md = "$font.size.md", lg = "$font.size.md" } :: { [Size]: string }
M.PAD = { sm = "$space.2", md = "$space.2", lg = "$zeron.space.snug" } :: { [Size]: string }
M.PAD_PT = { sm = 8, md = 8, lg = 10 } :: { [Size]: number }
M.ICON = { sm = 16, md = 16, lg = 16 } :: { [Size]: number }

local PILL = 9999

local function points(v: any): number
	if type(v) == "number" then
		return v
	elseif v == "$radius.full" then
		return PILL
	end
	return (ui.theme.get(string.sub(v, 2)) :: number?) or 0
end

function M.nest(outer: any, ...: any): number
	local r = points(outer)
	if r >= PILL then
		return PILL
	end
	for _, inset in { ... } do
		r -= points(inset)
	end
	return math.max(0, r)
end

function M.contain(props: { [any]: any }, box: { radius: any, inset: any, border: number? }): { [any]: any }
	local inner = M.nest(box.radius, box.border or 0, box.inset)
	props.rounded = box.radius
	props.p = box.inset
	props.theme = {
		radius = { sm = inner, md = inner, lg = inner, xl = inner },
		zeron = { icon_button = { radius = inner } },
	}
	return props
end

M.ring = {
	outline = "$zeron.focus.width",
	outline_color = "$zeron.focus.ring",
	outline_offset = "$zeron.focus.offset",
	border = 0,
} :: Styles

function M.ring_when(on: () -> boolean, invalid: (() -> boolean)?): { [string]: any }
	return {
		outline = function()
			return if on() then "$zeron.focus.width" else 0
		end,
		outline_offset = "$zeron.focus.offset",
		outline_color = function()
			return if invalid and invalid() then "$zeron.focus.halo_error" else "$zeron.focus.halo"
		end,
	}
end

type Getter<T> = { get: (self: unknown) -> T }

export type Live<T> = T | Readable<T> | (() -> T)

local function is_state(v: unknown): boolean
	if type(v) == "userdata" then
		local ok, getter = pcall(function()
			return (v :: any).get
		end)
		return ok and type(getter) == "function"
	end
	return type(v) == "table" and getmetatable(v :: any) ~= nil and type((v :: any).get) == "function"
end

M.is_readable = is_state

function M.value(v: unknown): unknown
	if type(v) == "function" then
		v = (v :: () -> unknown)()
	end
	if is_state(v) then
		return (v :: Getter<unknown>):get()
	end
	return v
end

function M.dim(disabled: unknown): boolean | () -> boolean
	if disabled == nil or disabled == false then
		return false
	elseif disabled == true then
		return true
	end
	return function(): boolean
		return M.value(disabled) == true
	end
end

function M.is_message(v: unknown): boolean
	return typeof(v) == "MessageUd"
end

function M.text(v: unknown): string?
	if v == nil then
		return nil
	end
	local now = M.value(v)
	return if now == nil then nil else tostring(now)
end

function M.read(v: Props_error): string?
	return M.text(v)
end

function M.follow<T>(v: T | Readable<T> | (() -> T)): T | (() -> T)
	if type(v) == "function" then
		return v :: () -> T
	elseif is_state(v) then
		local state = v :: Getter<T>
		return function()
			return state:get()
		end
	end
	return v :: T
end

return M
