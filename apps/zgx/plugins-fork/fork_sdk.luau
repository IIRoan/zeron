--!strict
-- The Linux fork's addition to the plugin SDK. plugins-sdk/zeron.luau stays
-- upstream's own. The bundler adds this module to plugins using project tools.
--
--   local zeron = require("./fork_sdk")(require("./zeron")("my-plugin"), "my-plugin")
--
-- zeron.workbench(method, context, params?) calls one of the fork's project
-- tools (apps/zgx/src/plugins/workbench.rs), implemented by the same engine
-- as the original desktop UI. The host derives the device, folder and
-- project from the context's ids, permits only named operations and checks
-- the plugin's grants on every call. Capture `scope` when opening a form or
-- menu so a later checkout switch refuses its stale actions.
--
--   Git                      commands("git"), sessions.read, files.read
--   Services, project sandbox,
--   project Windows VM       commands("sh"),  sessions.read, files.read
--
-- A tab's badge: `panel.open_tab { …, badge = { count = 4 } }`, or, without opening anything as what it says changes,
-- zeron.badge(session, kind, { count = 4 }). A count, or one status dot (`{ dot = "failed" | "running" | "waiting" }`); nil takes it
-- away. Zeron draws it, on the tabs of that kind in that chat's panel.
--
-- zeron.ports.parse(text) and zeron.ports.format(list) read and write port
-- lists as the engine does (zeron_proto::sandbox): numbers or `a-b` ranges,
-- separated by commas, spaces or new lines. zeron.words(text) splits such a
-- list of names.

-- The pieces of a list written with commas, spaces or new lines.
local function words(text: string): { string }
	local out = {}
	for piece in string.gmatch(text, "[^,%s]+") do
		table.insert(out, piece)
	end
	return out
end

-- Ports, or what's wrong with the first that isn't one.
local function parse(text: string): ({ number }?, string?)
	local out = {}
	for _, part in words(text) do
		local function number(p: string): number?
			local n = tonumber(p)
			return if n and n == math.floor(n) and n > 0 and n <= 65535 and string.match(p, "^%d+$") then n else nil
		end
		local a, b = string.match(part, "^(%d+)%-(%d+)$")
		if a and b then
			local from, to = number(a), number(b)
			if not from or not to then
				return nil, `{part} isn't a port or a range of ports`
			end
			if from > to then
				return nil, `{part} isn't a port range`
			end
			for port = from, to do
				table.insert(out, port)
			end
		else
			local port = number(part)
			if not port then
				return nil, `{part} isn't a port or a range of ports`
			end
			table.insert(out, port)
		end
	end
	return out, nil
end

-- Ports as the person writes them: sorted, runs folded into `a-b`.
local function format(ports: { number }?): string
	local sorted = table.clone(ports or {})
	table.sort(sorted)
	local out, from, last = {}, nil :: number?, nil :: number?
	local function close()
		if from and last then
			table.insert(out, if from == last then tostring(from) else `{from}-{last}`)
		end
	end
	for _, port in sorted do
		if last and port == last then
			continue
		elseif last and port == last + 1 then
			last = port
		else
			close()
			from, last = port, port
		end
	end
	close()
	return table.concat(out, ", ")
end

return function(zeron: any, id: string): any
	function zeron.workbench(method: string, context: any, params: any?): any
		return ui.call(`plugin.{id}.workbench`, {
			method = method,
			session = context.session or ui.null,
			project = context.project or ui.null,
			scope = context.scope or ui.null,
			params = params or {},
		})
	end
	local context = zeron.context
	function zeron.context(name: string): any
		local value = context(name)
		if name == "panel" and type(value) == "table" and value.open_tab then
			local open_tab = value.open_tab
			value.open_tab = function(tab: any)
				if tab.badge ~= nil then
					tab = table.clone(tab)
					tab.data = table.clone(tab.data or {})
					tab.data.badge = tab.badge
				end
				open_tab(tab)
			end
		end
		return value
	end
	local said: { [string]: string } = {}
	function zeron.badge(session: string, kind: string, badge: { count: number?, dot: string? }?)
		local now = if badge then `{badge.count or ""}/{badge.dot or ""}` else ""
		local at = `{session}/{kind}`
		if (said[at] or "") ~= now then
			said[at] = now
			ui.invoke(`plugin.{id}.open_tab`, { session = session, kind = kind, title = kind, data = { badge_only = true, badge = badge or false } })
		end
	end
	zeron.ports = { parse = parse, format = format }
	zeron.words = words
	return zeron
end
