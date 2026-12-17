--!strict
-- Build Home's rows once per update. A chat owns its PRs, and recent
-- links fill only the gaps left by chats, review requests and authored PRs.
local function category(pr: any): string
	if pr.isDraft then return "drafts" end
	local ci = pr.ci and pr.ci.state
	if ci == "failed" then return "failing" end
	if pr.reviewDecision == "changesRequested" then return "changes" end
	if pr.reviewDecision == "approved" and ci ~= "pending" then return "ready" end
	return "waiting"
end

return function(data: any, visible: (any) -> boolean, state_of: (any) -> string)
	local groups: any = { open = {}, done = {}, review = {}, recent = {},
		failing = {}, changes = {}, ready = {}, waiting = {}, drafts = {} }
	local seen: { [string]: boolean } = {}
	for _, chat in data.chats do
		local list, urls, live = {}, {}, false
		for _, pr in data.prs[chat.key] or {} do
			seen[pr.url] = true
			if visible(pr) then
				table.insert(list, pr)
				table.insert(urls, `{pr.url}:{state_of(pr)}`)
				live = live or (pr.state ~= "CLOSED" and pr.state ~= "MERGED")
			end
		end
		if #list > 0 then
			table.insert(if live then groups.open else groups.done, {
				id = chat.id, key = `{chat.key}|{table.concat(urls, ",")}`, title = chat.s.title or "", prs = list,
			})
		end
	end
	for _, pr in data.asked do
		if not seen[pr.url] and visible(pr) then table.insert(groups.review, pr) end
	end
	local authored = {}
	for _, repo in data.repos do
		for _, pr in data.open[repo] or {} do
			if not seen[pr.url] then
				seen[pr.url] = true
				table.insert(authored, pr)
			end
		end
	end
	table.sort(authored, function(a, b) return (a.updatedAt or "") > (b.updatedAt or "") end)
	for _, pr in authored do table.insert(groups[category(pr)], pr) end
	for _, pr in groups.review do seen[pr.url] = true end
	for _, pr in data.recent do
		if #groups.recent == 5 then break end
		if not seen[pr.url] and visible(pr) then table.insert(groups.recent, pr) end
	end
	groups.empty = #groups.open + #groups.done + #groups.review + #authored + #groups.recent == 0
	return groups
end
