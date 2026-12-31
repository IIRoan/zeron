-- Find in Files' replace: what each match becomes, written file by file, and
-- the one undo for the lot. A match is what the search answered: its line, the
-- line's text past its indentation, and where in that text it matched (0-based
-- bytes). A file is written only if those lines are still as they were found,
-- and were seen whole: the engine cuts a long line short, and a match in the
-- indentation has lost its start.
local M = {}

export type Hit = { path: string, line: number, column: number?, text: string, ranges: { { from: number, to: number } } }
export type Written = { path: string, before: any, hash: string }

-- `with`, its case taken from what it replaces: ALL CAPS, Capitalised, or as
-- typed.
function M.cased(was: string, with: string, keep: boolean): string
	if not keep or with == "" or not string.find(was, "%a") then
		return with
	end
	if was == string.upper(was) and #was > 1 then
		return string.upper(with)
	elseif string.find(was, "^%u") then
		return string.upper(string.sub(with, 1, 1)) .. string.sub(with, 2)
	end
	return with
end

-- The text with every hit replaced; nil when a line isn't as it was found.
-- (`column`: the first match's in the whole line, a byte from 1.)
function M.apply(text: string, hits: { Hit }, with: string, keep: boolean): (string?, number)
	local by: { [number]: Hit } = {}
	for _, hit in hits do
		by[hit.line] = hit
	end
	local out, count, line, at = {}, 0, 1, 1
	while true do
		local nl = string.find(text, "\n", at, true)
		local whole = string.sub(text, at, if nl then nl - 1 else #text)
		local hit = by[line]
		if hit then
			by[line] = nil
			local indent = #(string.match(whole, "^%s*") :: string)
			local body = string.sub(whole, indent + 1)
			local first = hit.ranges[1]
			if not first or (hit.column and hit.column - 1 ~= indent + first.from) then
				return nil, 0
			end
			if string.gsub(body, "\r$", "") ~= string.gsub(hit.text, "\r$", "") then
				return nil, 0
			end
			local parts, from = { string.sub(whole, 1, indent) }, 1
			for _, r in hit.ranges do
				if r.from + 1 < from or r.to <= r.from or r.to > #body then
					return nil, 0
				end
				table.insert(parts, string.sub(body, from, r.from))
				table.insert(parts, M.cased(string.sub(body, r.from + 1, r.to), with, keep))
				from = r.to + 1
				count += 1
			end
			table.insert(parts, string.sub(body, from))
			whole = table.concat(parts)
		end
		table.insert(out, whole)
		if not nl then
			break
		end
		at = nl + 1
		line += 1
	end
	return if next(by) == nil then table.concat(out, "\n") else nil, count
end

type Api = { read: (any, string) -> any, write: (any, any) -> any }
type Done = { written: { Written }, matches: number, skipped: { string } }

local function put(api: Api, target: any, path: string, file: any, text: string, hash: string): any
	return api.write(target, {
		path = path,
		text = text,
		hash = hash,
		checkout = file.checkout or "",
		encoding = file.encoding,
		line_ending = file.line_ending,
	}):await()
end

-- A batch and its Undo still target the original folder after switching chats.
-- Save clears the editor's dot before the write has finished.
function M.edited_in(w: any): (string) -> boolean
	return function(path: string): boolean
		return w ~= nil and (w.dirty[path] == true or w.saving[path] == true or w.drafts:peek()[path] ~= nil)
	end
end

-- Replaces every hit, one file after another (call it in a task). `edited`
-- says which files are open with unsaved edits: those are left alone.
function M.run(api: Api, target: any, hits: { Hit }, with: string, keep: boolean, edited: (string) -> boolean): Done
	local by, order = {}, {}
	for _, hit in hits do
		if not by[hit.path] then
			by[hit.path] = {}
			table.insert(order, hit.path)
		end
		table.insert(by[hit.path], hit)
	end
	local done: Done = { written = {}, matches = 0, skipped = {} }
	for _, path in order do
		local ok = false
		if not edited(path) then
			pcall(function()
				local file = api.read(target, path):await()
				-- The editor may have changed while the read was in flight.
				if edited(path) or type(file.text) ~= "string" or file.readonly or file.truncated or not file.hash then
					return
				end
				local text, n = M.apply(file.text, by[path], with, keep)
				if not text then
					return
				end
				local r = put(api, target, path, file, text, file.hash)
				if r.status == "written" then
					table.insert(done.written, { path = path, before = file, hash = r.hash })
					done.matches += n
					ok = true
				end
			end)
		end
		if not ok then
			table.insert(done.skipped, path)
		end
	end
	return done
end

-- Puts every file of a batch back; answers those changed since, left as they are.
function M.undo(api: Api, target: any, batch: { Written }, edited: (string) -> boolean): { string }
	local left = {}
	for _, w in batch do
		local ok = false
		if not edited(w.path) then
			pcall(function()
				ok = put(api, target, w.path, w.before, w.before.text, w.hash).status == "written"
			end)
		end
		if not ok then
			table.insert(left, w.path)
		end
	end
	return left
end

return M
