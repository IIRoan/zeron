-- What GitHub and this computer say in the PR Review tests. A test changes
-- it (`require("./world")`) before or while the page runs.
local W: any = {
	asked = {}, log = {}, fail = {}, hold = {}, held = {},
	contents = "", branches = {}, sessions = {}, projects = {}, remotes = {}, heads = {},
	toasts = {}, now = os.time(),
}

local function iso(ago: number): string
	return os.date("!%Y-%m-%dT%H:%M:%SZ", W.now - ago) :: string
end
W.iso = iso

-- A pull request as a search or a branch finds it (`ci`: where its checks
-- stand, or their whole rollup).
function W.found(repo: string, number: number, title: string, more: any?): any
	local pr: any = {
		number = number, title = title, url = `https://github.com/{repo}/pull/{number}`, state = "OPEN", isDraft = false,
		updatedAt = iso(number * 60), repository = { nameWithOwner = repo }, author = { login = "ada" }, additions = 12, deletions = 3,
	}
	for k, v in more or {} do
		if k == "ci" then
			pr.commits = { nodes = { { commit = { statusCheckRollup = if type(v) == "table" then v else { state = v } } } } }
		else
			pr[k] = v
		end
	end
	return pr
end

-- What a search answers: `authored` and `asked`, else everything matching.
W.authored, W.requested = {}, {}
function W.search(q: string): { any }
	local list = if string.find(q, "author:@me", 1, true) then W.authored elseif string.find(q, "review-requested:@me", 1, true) then W.requested else nil
	local out = {}
	for _, pr in list or W.authored do
		if string.find(q, `repo:{pr.repository.nameWithOwner}`, 1, true) and (list or string.find(string.lower(pr.title), string.lower(string.match(q, "(%S+)$") or ""), 1, true)) then
			table.insert(out, pr)
		end
	end
	return out
end

-- A diff of `files` (each { path, lines }), every line an addition after one
-- line of context.
function W.patch(files: { any }): string
	local out = {}
	for _, f in files do
		table.insert(out, `diff --git a/{f.path} b/{f.path}\n--- a/{f.path}\n+++ b/{f.path}\n@@ -1,1 +1,{#f.lines + 1} @@\n first line`)
		for _, l in f.lines do table.insert(out, `+{l}`) end
	end
	return table.concat(out, "\n") .. "\n"
end

function W.file(path: string, additions: number?, viewed: boolean?): any
	return { path = path, additions = additions or 1, deletions = 0, changeType = "MODIFIED", viewerViewedState = if viewed then "VIEWED" else "UNVIEWED" }
end

W.pr = {
	id = "PR_1", number = 7, title = "Keep sync steady when the network drops", body = "## Why\n\nA dropped socket lost the last edit.\n\n- Retries are bounded\n- Edits queue while offline",
	url = "https://github.com/acme/atlas/pull/7", state = "OPEN", isDraft = false, createdAt = iso(7200), additions = 42, deletions = 6,
	mergeable = "MERGEABLE", mergeStateStatus = "CLEAN", headRepository = { nameWithOwner = "acme/atlas" }, isCrossRepository = false, viewerDidAuthor = false,
	allCommits = { totalCount = 3 }, author = { login = "grace" }, baseRefName = "main", headRefName = "fix/sync", headRefOid = string.rep("a", 40), baseRefOid = string.rep("0", 40),
	files = { W.file("src/sync/queue.ts", 2), W.file("src/sync/socket.ts", 1) },
	comments = { nodes = {} }, reviews = { nodes = {} }, reviewThreads = { nodes = {} },
	commits = { nodes = { { commit = { statusCheckRollup = { state = "SUCCESS", contexts = { nodes = { { __typename = "CheckRun", databaseId = 1, name = "Build", status = "COMPLETED", conclusion = "SUCCESS" } } } } } } } },
}
W.diff = W.patch({ { path = "src/sync/queue.ts", lines = { "old queue line", "second" } }, { path = "src/sync/socket.ts", lines = { "socket line" } } })

return W
