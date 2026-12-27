-- The one file it asks to change, and its folder: from the chat's own folder on, or whole when it's outside it.
-- Nothing when the sentence says more than that (several files, what a review flagged).
return function(a: { detail: string?, command: string?, plan: string?, cwd: string? }): (string?, string?)
	local path = if a.command or a.plan then nil else string.match(a.detail or "", "^[^/\\]- wants to modify (.+)$")
	if not path or string.find(path, ", ", 1, true) or string.find(path, "Auto review flagged this: ", 1, true) then
		return nil, nil
	end
	path = string.gsub(path, "%. Allow it%?$", "")
	local home = a.cwd
	if home and home ~= "" and string.sub(path, 1, #home) == home and string.find(string.sub(path, #home + 1), "^[/\\]") then
		path = string.sub(path, #home + 2)
	end
	local folder, name = string.match(path, "^(.*)[/\\]([^/\\]+)$")
	if not name then
		return if string.find(path, "%.%w+$") then path else nil, nil
	end
	return name, if folder == "" then "/" else folder
end
