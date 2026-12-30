-- Build the searchable text once per transcript change, independently of the
-- query. Reuse unchanged formatted blocks when a streaming reply grows.
local MarkdownFind = require("@ds/markdown_find")
local Detail = require("@ds/tool_detail")

type Part = { lower: string, line: string?, number: number? }
type Block = { { Part } }
type Entry = { text: string, blocks: Block, trimmed: boolean? }
type Source = { key: string, row: number, entry: Entry, message: string?, title: string? }
export type Hit = {
	key: string, block: number, k: number, row: number,
	output: { message: string, title: string, number: number, line: string, first: number, last: number }?,
}

local function prose(text: string, breaks: boolean?): Entry
	local blocks: Block = {}
	for n, b in MarkdownFind.parse(text, breaks) do
		local parts: { Part } = {}
		for _, part in MarkdownFind.parts(b) do
			table.insert(parts, { lower = string.lower(part) })
		end
		blocks[n] = parts
	end
	return { text = text, blocks = blocks }
end

local function output(text: string): Entry
	local cleaned = Detail.clean(text)
	local parts: { Part } = {}
	for n, line in cleaned.lines do
		table.insert(parts, { lower = string.lower(line), line = line, number = n })
	end
	return { text = text, blocks = { parts }, trimmed = cleaned.earlier }
end

local function bind(messages: any, shown: any, include: any)
	local cache: { [string]: Entry } = {}
	local index = ui.computed(function()
		local sources: { Source } = {}
		local next_cache: { [string]: Entry } = {}
		local partial = false
		if shown:get() then
			local tools = include:get()
			for row = 1, messages:len() do
				local m = messages:at(row)
				local function add(key: string, text: string, breaks: boolean?, title: string?)
					local entry = cache[key]
					if not entry or entry.text ~= text then
						entry = if title then output(text) else prose(text, breaks)
					end
					next_cache[key] = entry
					if entry.trimmed then
						partial = true
					end
					table.insert(sources, { key = key, row = row, entry = entry, message = if title then m.id else nil, title = title })
				end
				local function results(list: { any }?)
					if not tools then
						return
					end
					for i, t in list or {} do
						if t.output_ref or t.output_truncated then
							partial = true
						end
						if type(t.output) == "string" and t.output ~= "" then
							add(`output:{m.id}:{t.id or i}`, t.output, nil, t.target or t.verb or t.kind or "")
						end
					end
				end
				if m.role == "user" then
					add(`{m.id}:u`, m.text or "", true)
				elseif m.role == "assistant" then
					local blocks = m.blocks
					if blocks == nil and m.runs ~= nil then
						local ok, list = pcall(ui.call_sync, "chat.reply_blocks", m.id)
						blocks = if ok and type(list) == "table" then list else {}
					end
					if blocks then
						for _, b in blocks do
							if b.kind == "text" and b.text then
								add(`{m.id}:{b.id}`, b.text)
							else
								results(b.tools)
							end
						end
					else
						results(m.tools)
						add(`{m.id}:r`, m.text or "")
					end
				end
			end
		end
		cache = next_cache
		return { sources = sources, partial = partial }
	end)

	local function matches(q: string): { Hit }
		local hits: { Hit } = {}
		if q == "" then
			return hits
		end
		for _, src in index:get().sources do
			for n, parts in src.entry.blocks do
				local k = 0
				for _, part in parts do
					local at = 1
					while true do
						local first, last = string.find(part.lower, q, at, true)
						if not first or not last then
							break
						end
						k += 1
						local hit: Hit = { key = src.key, block = n, k = k, row = src.row }
						if src.message and src.title and part.line and part.number then
							hit.output = { message = src.message, title = src.title, number = part.number, line = part.line, first = first, last = last }
						end
						table.insert(hits, hit)
						at = last + 1
					end
				end
			end
		end
		return hits
	end

	return { matches = matches, partial = function() return index:get().partial end }
end

return { bind = bind }
