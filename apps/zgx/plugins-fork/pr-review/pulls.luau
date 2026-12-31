--!strict
-- (PR Review: a copy of the GitHub plugin's pulls.luau, through your token
-- (github.luau) rather than gh, with each file's viewed state, comments on a
-- range of lines, a branch's pull request, and a folder's submodules'
-- repositories.)
-- Pull requests, from GitHub's own API through gh (gh.luau): one pull
-- request whole (what the viewer shows), its diff, what you say on it
-- (comments, line comments, replies, resolving, editing and deleting your
-- own), a repository's open pull requests (the board), and which repository
-- a folder on this Mac is.
--
-- What's read is kept (the plugin's database): a pull request shows at once
-- from what was kept, then as GitHub has it now; a diff between two commits
-- never changes, so it's asked once.

local Gh = require("./github")

-- A pull request as GraphQL gives it, whole.
local DETAIL = [[
query($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed deleteBranchOnMerge viewerPermission autoMergeAllowed
    pullRequest(number: $number) {
      id number title body url state isDraft createdAt reviewDecision additions deletions
      mergeable mergeStateStatus merged mergedAt mergedBy { login } closed closedAt
      headRepository { nameWithOwner } isCrossRepository viewerDidAuthor allCommits: commits { totalCount }
      autoMergeRequest { enabledAt mergeMethod enabledBy { login } }
      author { login avatarUrl(size: 96) } baseRefName headRefName headRefOid baseRefOid
      files(first: 100) { pageInfo { hasNextPage endCursor } nodes { path additions deletions changeType viewerViewedState } }
      comments(first: 100) { nodes { id author { login avatarUrl(size: 96) } body createdAt url viewerDidAuthor reactionGroups { content viewerHasReacted reactors { totalCount } } } }
      reviews(first: 100) { nodes { author { login avatarUrl(size: 96) } body state submittedAt } }
      reviewThreads(first: 100) {
        nodes {
          id path line originalLine startLine diffSide isResolved isOutdated
          comments(first: 100) { nodes { id author { login avatarUrl(size: 96) } body createdAt url replyTo { id } viewerDidAuthor reactionGroups { content viewerHasReacted reactors { totalCount } } } }
        }
      }
      commits(last: 1) {
        nodes { commit { statusCheckRollup { state contexts(first: 100) { nodes {
          __typename
          ... on CheckRun { databaseId name status conclusion detailsUrl }
          ... on StatusContext { context state targetUrl }
        } } } } }
      }
    }
  }
}]]

-- (PR Review.) The files past the first hundred, a page at a time; GitHub
-- lists no more than 3,000.
local FILES = [[
query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    headRefOid baseRefOid
    files(first: 100, after: $after) { pageInfo { hasNextPage endCursor } nodes { path additions deletions changeType viewerViewedState } }
  } }
}]]
local FILE_PAGES = 30

-- Where checks stand and how many there are, by how each stands. (One is
-- asked for as GitHub counts a list only by a page of it.)
local ROLLUP = [[commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 1) {
  totalCount checkRunCountsByState { state count } statusContextCountsByState { state count }
} } } } }]]

-- A repository's pull requests, as a search finds them.
local LIST = [[
query($q: String!, $after: String, $first: Int = 30) {
  search(query: $q, type: ISSUE, first: $first, after: $after) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest {
      number title url state isDraft updatedAt reviewDecision mergeable additions deletions
      repository { nameWithOwner } author { login avatarUrl(size: 96) }
      ]] .. ROLLUP .. [[

    } }
  }
}]]

local FILE_STATUS: { [string]: string } = { ADDED = "added", DELETED = "deleted", RENAMED = "renamed", COPIED = "added" }

-- Where checks stand, in one word (the board's and the badge's).
local function ci_of(state: string?): string?
	local s = string.upper(state or "")
	if s == "SUCCESS" then
		return "passed"
	elseif s == "FAILURE" or s == "ERROR" then
		return "failed"
	elseif s == "PENDING" or s == "EXPECTED" then
		return "pending"
	end
	return nil
end

local function nodes(of: any): { any }
	return if type(of) == "table" and type(of.nodes) == "table" then of.nodes else {}
end

-- A pull request's owner, repository and number, from its address.
local function parse(url: string): (string?, string?, number?)
	local owner, name, number = string.match(url or "", "^https://github%.com/([%w%-%._]+)/([%w%-%._]+)/pull/(%d+)")
	return owner, name, tonumber(number)
end

-- GitHub's answer as the viewer reads a pull request.
local function shape(pr: any, viewer: string?, repository: any?): any
	-- The repository's ways in, and what you may do there.
	local r = repository or {}
	local repo = {
		squash = r.squashMergeAllowed ~= false,
		merge = r.mergeCommitAllowed ~= false,
		rebase = r.rebaseMergeAllowed ~= false,
		deleteOnMerge = r.deleteBranchOnMerge == true,
		permission = r.viewerPermission,
		autoMerge = r.autoMergeAllowed == true,
	}
	local rollup = nil
	for _, n in nodes(pr.commits) do
		rollup = n.commit and n.commit.statusCheckRollup
	end
	local checks: { any } = {}
	for _, c in nodes(rollup and rollup.contexts) do
		if c.__typename == "StatusContext" then
			table.insert(checks, { name = c.context, context = c.context, state = c.state, targetUrl = c.targetUrl })
		else
			table.insert(checks, { id = c.databaseId, name = c.name, status = c.status, conclusion = c.conclusion, detailsUrl = c.detailsUrl })
		end
	end
	local files: { any } = {}
	for _, f in nodes(pr.files) do
		table.insert(files, { path = f.path, additions = f.additions, deletions = f.deletions, status = FILE_STATUS[f.changeType or ""] or "modified", viewed = f.viewerViewedState == "VIEWED" })
	end
	local threads: { any } = {}
	for _, t in nodes(pr.reviewThreads) do
		table.insert(threads, {
			id = t.id,
			path = t.path,
			line = t.line,
			originalLine = t.originalLine,
			startLine = t.startLine,
			diffSide = t.diffSide,
			isResolved = t.isResolved,
			isOutdated = t.isOutdated,
			comments = nodes(t.comments),
		})
	end
	local ci = ci_of(rollup and rollup.state)
	return {
		id = pr.id,
		title = pr.title or "",
		body = pr.body or "",
		url = pr.url,
		number = pr.number,
		author = pr.author,
		baseRefName = pr.baseRefName,
		headRefName = pr.headRefName,
		state = pr.state,
		isDraft = pr.isDraft,
		createdAt = pr.createdAt,
		reviewDecision = pr.reviewDecision,
		additions = pr.additions,
		deletions = pr.deletions,
		headRefOid = pr.headRefOid,
		baseRefOid = pr.baseRefOid,
		ci = { state = if #checks == 0 and rollup == nil then "noChecks" else ci, totalCount = #checks },
		statusCheckRollup = checks,
		files = files,
		comments = nodes(pr.comments),
		reviews = nodes(pr.reviews),
		reviewThreads = threads,
		viewerLogin = viewer,
		-- Whether and how it can go in (the merge section's).
		mergeable = pr.mergeable,
		mergeStateStatus = pr.mergeStateStatus,
		merged = pr.merged,
		mergedAt = pr.mergedAt,
		mergedBy = pr.mergedBy,
		closedAt = pr.closedAt,
		headRepo = pr.headRepository and pr.headRepository.nameWithOwner,
		isCrossRepository = pr.isCrossRepository,
		viewerDidAuthor = pr.viewerDidAuthor,
		commitCount = pr.allCommits and pr.allCommits.totalCount,
		repo = repo,
		-- (PR Review: merging once it may, if someone turned that on.)
		autoMerge = if type(pr.autoMergeRequest) == "table"
			then { method = pr.autoMergeRequest.mergeMethod, by = pr.autoMergeRequest.enabledBy and pr.autoMergeRequest.enabledBy.login }
			else nil,
	}
end

-- How many checks there are, how many passed (one skipped is in nobody's
-- way) and how many failed (as the viewer has it); nil where GitHub gave no
-- counts.
local COUNTED: { [string]: string } = { SUCCESS = "passed", NEUTRAL = "passed", SKIPPED = "passed", FAILURE = "failed", ERROR = "failed", TIMED_OUT = "failed", ACTION_REQUIRED = "failed" }
local function counts(of: any): { total: number?, passed: number?, failed: number? }
	if type(of) ~= "table" or type(of.totalCount) ~= "number" then
		return {}
	end
	local out: { [string]: number } = { total = of.totalCount, passed = 0, failed = 0 }
	for _, list in { of.checkRunCountsByState, of.statusContextCountsByState } do
		for _, c in if type(list) == "table" then list else {} do
			local as = COUNTED[c.state or ""]
			if as then
				out[as] += c.count or 0
			end
		end
	end
	return out :: any
end

-- A search's pull request as a row of the board.
local function item(pr: any): any
	local rollup: any = nil
	for _, n in nodes(pr.commits) do
		rollup = n.commit and n.commit.statusCheckRollup
	end
	local ci: any = counts(rollup and rollup.contexts)
	ci.state = ci_of(rollup and rollup.state)
	local review = string.upper(pr.reviewDecision or "")
	return {
		number = pr.number,
		title = pr.title,
		url = pr.url,
		repository = pr.repository and pr.repository.nameWithOwner,
		author = pr.author,
		state = pr.state,
		isDraft = pr.isDraft,
		updatedAt = pr.updatedAt,
		reviewDecision = if review == "APPROVED" then "approved" elseif review == "CHANGES_REQUESTED" then "changesRequested" else "unknown",
		mergeability = if pr.mergeable == "CONFLICTING" then "conflicting" else "mergeable",
		ci = ci,
		additions = pr.additions,
		deletions = pr.deletions,
	}
end

-- A path in an address: each part as an address keeps it.
local function encoded(path: string): string
	return (string.gsub(path, "[^%w%-%._~/]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end))
end

-- The GitHub repository (`owner/name`) a remote's address names, or nil:
-- `https://github.com/o/n.git`, `git@github.com:o/n`, `ssh://git@github.com/
-- o/n`, or one through a proxy that keeps GitHub's path (`http://127.0.0.1:
-- 7457/github.com/o/n.git`). Any other host is no GitHub repository.
local function github_remote(url: string?): string?
	if type(url) ~= "string" then
		return nil
	end
	-- (GitHub's own host, not one ending in it: after a start, `/` or `@`.
	-- PR Review: or an SSH alias for it, `github-<account>` as ~/.ssh/config
	-- names one per account, e.g. `git@github-work:o/n.git`.)
	-- ponytail: aliases by name; read `ssh -G <host>` if one named otherwise matters.
	local host, owner, name = string.match(`/{url}`, "[/@]([%w%-%.]+)[:/]+([%w%-_%.]+)/([%w%-_%.]+)/?$")
	if not owner or not (host == "github.com" or string.match(host :: string, "^github%-")) then
		return nil
	end
	name = string.gsub(name :: string, "%.git$", "")
	if name == "" or owner == "." or owner == ".." or name == "." or name == ".." then
		return nil
	end
	return `{owner}/{name}`
end

-- The repository of a folder from `git remote -v`, the remote chosen as gh
-- chooses (upstream, github, origin), else the only GitHub repository its
-- remotes name; nil if none, or several and none of those.
local function remote_repository(listing: string?): (string?, string?)
	local by_remote: { [string]: string } = {}
	local distinct: { [string]: boolean } = {}
	local count = 0
	for line in string.gmatch(listing or "", "[^\n]+") do
		local remote, url = string.match(line, "^(%S+)%s+(%S+)")
		local repo = github_remote(url)
		if remote and repo then
			by_remote[remote] = by_remote[remote] or repo
			if not distinct[repo] then
				distinct[repo] = true
				count += 1
			end
		end
	end
	local preferred = by_remote.upstream or by_remote.github or by_remote.origin
	if not preferred and count == 1 then preferred = next(distinct) end
	return preferred, by_remote.origin or preferred
end

-- (PR Review.) The GitHub repository a submodule's address in a repository
-- `own` (`owner/name`) names: as written, or relative (`../name.git` beside
-- it, `../../owner/name.git` elsewhere on GitHub), as git reads it.
local function submodule_repository(url: string, own: string): string?
	local direct = github_remote(url)
	if direct then
		return direct
	end
	local owner = string.match(own, "^([^/]+)/")
	local rest = string.match(url, "^%.%./(.+)$")
	if not owner or not rest then
		return nil
	end
	local further = string.match(rest, "^%.%./(.+)$")
	return github_remote(if further then `https://github.com/{further}` else `https://github.com/{owner}/{rest}`)
end

return function(zeron: any, auth: any)
	local gh = Gh(zeron, auth)
	local M = {}
	M.task = gh.task
	M.parse = parse
	M.encoded = encoded

	local function failed(why: string): Gh.Task
		return gh.task(function(_resolve, reject)
			reject(why)
		end)
	end

	-- The pull request at `url`, as GitHub has it now. Unless `refresh`,
	-- what was kept is told first (`kept`), so it shows at once.
	-- How long what was kept stands as GitHub's word without asking again
	-- (Zeron's own: five minutes).
	local FRESH_SECONDS = 5 * 60

	function M.pr(url: string, refresh: boolean?, kept: ((d: any) -> ())?): Gh.Task
		local owner, name, number = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		local key = `pr:{owner}/{name}#{number}`
		return gh.task(function(resolve, reject)
			local function ask()
				gh.graphql(DETAIL, { owner = owner, name = name, number = number }):after(function(data: any)
					local pr = data.repository and data.repository.pullRequest
					if not pr then
						reject(zeron.s("pulls.not_found"))
						return
					end
					local function whole()
						local d = shape(pr, data.viewer and data.viewer.login, data.repository)
						gh.keep(key, d)
						resolve(d)
					end
					-- (PR Review: every file, or none: a list cut short would
					-- leave files unreviewed without a word.)
					local files = table.clone(nodes(pr.files))
					local function more(info: any, page: number)
						if not (info and info.hasNextPage) then
							pr.files = { nodes = files }
							whole()
							return
						end
						if page > FILE_PAGES or not info.endCursor then
							reject(zeron.s("pulls.incomplete"))
							return
						end
						gh.graphql(FILES, { owner = owner, name = name, number = number, after = info.endCursor }):after(function(next_page: any)
							local at = next_page.repository and next_page.repository.pullRequest
							if not at or not at.files or not at.files.pageInfo or at.headRefOid ~= pr.headRefOid or at.baseRefOid ~= pr.baseRefOid then
								reject(zeron.s("pulls.incomplete"))
								return
							end
							local batch = nodes(at.files)
							table.move(batch, 1, #batch, #files + 1, files)
							more(at.files.pageInfo, page + 1)
						end, reject)
					end
					more(pr.files and pr.files.pageInfo, 2)
				end, reject)
			end
			if refresh or not kept then
				ask()
				return
			end
			-- What was kept shows at once; GitHub is asked again only once
			-- it's five minutes old (its rate limits are tight: opening the
			-- same pull request again and again asks nothing).
			gh.cached(key, function(value: any?, at: number?)
				if value then
					(kept :: (d: any) -> ())(value)
					if at and os.time() - at < FRESH_SECONDS then
						resolve(value)
						return
					end
				end
				ask()
			end)
		end)
	end

	-- Its diff, unified, between `head` and `base` (asked once a pair).
	function M.diff(url: string, at: { head: string?, base: string? }): Gh.Task
		local owner, name, number = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		local key = `diff:{owner}/{name}#{number}:{at.head or ""}:{at.base or ""}`
		return gh.task(function(resolve, reject)
			local function ask()
				gh.text(`repos/{owner}/{name}/pulls/{number}`, "application/vnd.github.v3.diff"):after(function(text: string)
					if at.head and at.base then
						gh.keep(key, text)
					end
					resolve(text)
				end, reject)
			end
			if at.head and at.base then
				gh.cached(key, function(value: any?)
					if type(value) == "string" then
						resolve(value)
					else
						ask()
					end
				end)
			else
				ask()
			end
		end)
	end

	-- A comment on the pull request, as you.
	function M.comment(url: string, body: string): Gh.Task
		local owner, name, number = parse(url)
		return if owner then gh.rest("POST", `repos/{owner}/{name}/issues/{number}/comments`, { body = body }) else failed(zeron.s("pulls.not_pr"))
	end

	-- A comment on a line of a file, at a commit, as you.
	-- (`start_line`, `start_side`: the first of a range of lines.)
	function M.line_comment(url: string, at: { path: string, line: number, side: string, commit: string, start_line: number?, start_side: string? }, body: string): Gh.Task
		local owner, name, number = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		return gh.rest("POST", `repos/{owner}/{name}/pulls/{number}/comments`, {
			body = body,
			commit_id = at.commit,
			path = at.path,
			line = at.line,
			side = at.side,
			start_line = at.start_line,
			start_side = at.start_side,
		})
	end

	-- A file of the pull request marked viewed by you, or not (GitHub's own
	-- mark, as its Files changed tab keeps it).
	function M.viewed(id: string, path: string, viewed: boolean): Gh.Task
		local verb = if viewed then "markFileAsViewed" else "unmarkFileAsViewed"
		return gh.graphql(`mutation($id: ID!, $path: String!) \{ {verb}(input: \{ pullRequestId: $id, path: $path \}) \{ clientMutationId \} \}`, { id = id, path = path })
	end

	-- The pull request a branch of `repository` (`owner/name`) is in: its
	-- newest open one, else its newest. Kept a minute.
	function M.for_branch(repository: string, branch: string): Gh.Task
		local owner, name = string.match(repository, "^([^/]+)/([^/]+)$")
		if not owner or branch == "" then
			return failed(zeron.s("pulls.not_pr"))
		end
		local key = `branch:{repository}:{branch}`
		return gh.task(function(resolve, reject)
			gh.cached(key, function(value: any?, at: number?)
				if at and os.time() - at < 60 then
					resolve(if type(value) == "table" and value.url then value else nil)
					return
				end
				gh.graphql(
					"query($owner: String!, $name: String!, $branch: String!) { repository(owner: $owner, name: $name) { pullRequests(headRefName: $branch, first: 5, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { number title url state isDraft updatedAt reviewDecision repository { nameWithOwner } author { login avatarUrl(size: 96) } " .. ROLLUP .. " } } } }",
					{ owner = owner, name = name, branch = branch }
				):after(function(data: any)
					local list = nodes(data.repository and data.repository.pullRequests)
					local pick = nil
					for _, pr in list do
						if pr.state == "OPEN" then
							pick = pr
							break
						end
					end
					pick = if pick or list[1] then item(pick or list[1]) else nil
					gh.keep(key, pick or {})
					resolve(pick)
				end, reject)
			end)
		end)
	end

	function M.reply(_url: string, thread: string, body: string): Gh.Task
		return gh.task(function(resolve, reject)
			gh.graphql(
				"mutation($id: ID!, $body: String!) { addPullRequestReviewThreadReply(input: { pullRequestReviewThreadId: $id, body: $body }) { comment { id author { login avatarUrl(size: 96) } } } }",
				{ id = thread, body = body }
			):after(function(data: any)
				local reply = data.addPullRequestReviewThreadReply
				resolve(reply and reply.comment or {})
			end, reject)
		end)
	end

	function M.resolve(_url: string, thread: string, resolved: boolean): Gh.Task
		local verb = if resolved then "resolveReviewThread" else "unresolveReviewThread"
		return gh.graphql(`mutation($id: ID!) \{ {verb}(input: \{ threadId: $id \}) \{ thread \{ id isResolved \} \} \}`, { id = thread })
	end

	-- Your comment, edited or deleted: one on a line (`review`) or on the
	-- pull request.
	function M.edit(id: string, body: string, review: boolean): Gh.Task
		if review then
			return gh.graphql("mutation($id: ID!, $body: String!) { updatePullRequestReviewComment(input: { pullRequestReviewCommentId: $id, body: $body }) { pullRequestReviewComment { id } } }", { id = id, body = body })
		end
		return gh.graphql("mutation($id: ID!, $body: String!) { updateIssueComment(input: { id: $id, body: $body }) { issueComment { id } } }", { id = id, body = body })
	end

	function M.delete(id: string, review: boolean): Gh.Task
		if review then
			return gh.graphql("mutation($id: ID!) { deletePullRequestReviewComment(input: { id: $id }) { clientMutationId } }", { id = id })
		end
		return gh.graphql("mutation($id: ID!) { deleteIssueComment(input: { id: $id }) { clientMutationId } }", { id = id })
	end

	-- The pull request, merged: `method` "squash", "merge" or "rebase"; its
	-- branch deleted after (on GitHub; one from a fork is the fork's).
	function M.merge(url: string, d: any, method: string, delete_branch: boolean): Gh.Task
		local owner, name = parse(url)
		if not owner or type(d.id) ~= "string" then
			return failed(zeron.s("pulls.not_pr"))
		end
		local how = if method == "rebase" then "REBASE" elseif method == "merge" then "MERGE" else "SQUASH"
		return gh.task(function(resolve, reject)
			gh.graphql(
				"mutation($id: ID!, $how: PullRequestMergeMethod!, $head: GitObjectID) { mergePullRequest(input: { pullRequestId: $id, mergeMethod: $how, expectedHeadOid: $head }) { pullRequest { merged } } }",
				{ id = d.id, how = how, head = d.headRefOid }
			):after(function(data: any)
				local merged = data.mergePullRequest and data.mergePullRequest.pullRequest and data.mergePullRequest.pullRequest.merged
				if not merged then
					reject(zeron.s("pulls.not_merged"))
					return
				end
				if delete_branch and not d.isCrossRepository and type(d.headRefName) == "string" and d.headRefName ~= "" then
					-- (A branch that won't go leaves it merged: said, not failed.)
					gh.rest("DELETE", `repos/{owner}/{name}/git/refs/heads/{encoded(d.headRefName)}`):after(function()
						resolve({ merged = true, deleted = true })
					end, function(why: string)
						resolve({ merged = true, deleted = false, why = why })
					end)
				else
					resolve({ merged = true })
				end
			end, reject)
		end)
	end

	-- Closed without merging, or opened again.
	function M.close(id: string): Gh.Task
		return gh.graphql("mutation($id: ID!) { closePullRequest(input: { pullRequestId: $id }) { pullRequest { state } } }", { id = id })
	end

	function M.reopen(id: string): Gh.Task
		return gh.graphql("mutation($id: ID!) { reopenPullRequest(input: { pullRequestId: $id }) { pullRequest { state } } }", { id = id })
	end

	-- A draft marked ready for review, or a pull request back to a draft.
	function M.ready(id: string, ready: boolean): Gh.Task
		if ready then
			return gh.graphql("mutation($id: ID!) { markPullRequestReadyForReview(input: { pullRequestId: $id }) { pullRequest { isDraft } } }", { id = id })
		end
		return gh.graphql("mutation($id: ID!) { convertPullRequestToDraft(input: { pullRequestId: $id }) { pullRequest { isDraft } } }", { id = id })
	end

	-- Its branch brought up to date with its base (GitHub merges the base in).
	function M.update_branch(id: string): Gh.Task
		return gh.graphql("mutation($id: ID!) { updatePullRequestBranch(input: { pullRequestId: $id }) { pullRequest { id } } }", { id = id })
	end

	-- Your review: "APPROVE", "REQUEST_CHANGES" or "COMMENT", with a note.
	function M.review(id: string, event: string, body: string?): Gh.Task
		local vars: { [string]: any } = { id = id, event = event }
		if body and string.match(body, "%S") then
			vars.body = body
		end
		return gh.graphql(
			"mutation($id: ID!, $event: PullRequestReviewEvent!, $body: String) { addPullRequestReview(input: { pullRequestId: $id, event: $event, body: $body }) { pullRequestReview { id state } } }",
			vars
		)
	end

	-- A file of the pull request on GitHub: as it is at its head (or, gone
	-- in it, at its base).
	function M.file_url(url: string, path: string, commit: string?): string?
		local owner, name = parse(url)
		if not owner or not commit or commit == "" then
			return nil
		end
		return `https://github.com/{owner}/{name}/blob/{commit}/{encoded(path)}`
	end

	-- A repository's open pull requests, newest updates first, a page at a
	-- time: yours, waiting for your review, or all. `cached`: what was kept
	-- of the first page, if any (with when, `fetchedAt`), instead of asking.
	function M.list(repository: string, opts: { filter: string?, after: string?, refresh: boolean?, cached: boolean? }?): Gh.Task
		local o = opts or {}
		local filter = o.filter or "authored"
		local q = `repo:{repository} is:pr is:open sort:updated-desc`
		if filter == "authored" then
			q ..= " author:@me"
		elseif filter == "reviewing" then
			q ..= " review-requested:@me"
		end
		local key = `list:{repository}:{filter}`
		return gh.task(function(resolve, reject)
			local function ask()
				gh.graphql(LIST, { q = q, after = o.after }):after(function(data: any)
					local search = data.search or {}
					local items: { any } = {}
					for _, pr in nodes(search) do
						if pr.number then
							table.insert(items, item(pr))
						end
					end
					local info = search.pageInfo or {}
					local page = {
						items = items,
						nextCursor = if info.hasNextPage then info.endCursor else nil,
						totalCount = search.issueCount,
						fetchedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
					}
					if not o.after then
						gh.keep(key, page)
					end
					resolve(page)
				end, reject)
			end
			if o.cached and not o.after and not o.refresh then
				gh.cached(key, function(value: any?)
					if type(value) == "table" then
						resolve(value)
					else
						ask()
					end
				end)
			elseif o.refresh and not o.after then
				-- (Refresh pressed again within 15 seconds of an answer asks
				-- nothing: that answer is GitHub's word still, as Zeron's.)
				gh.cached(key, function(value: any?, at: number?)
					if type(value) == "table" and at and os.time() - at < 15 then
						resolve(value)
					else
						ask()
					end
				end)
			else
				ask()
			end
		end)
	end

	-- (PR Review.) Pull requests of these repositories, anyone's, open or
	-- not, matching `text` as GitHub's search reads it, newest updates first:
	-- `first` of them (30). `background`: nobody is waiting for it.
	function M.search(repositories: { string }, text: string, opts: { first: number?, background: boolean? }?): Gh.Task
		return gh.task(function(resolve, reject)
			if #repositories == 0 then
				resolve({})
				return
			end
			local q = "is:pr sort:updated-desc"
			for _, r in repositories do
				q ..= ` repo:{r}`
			end
			gh.graphql(LIST, { q = `{q} {text}`, first = opts and opts.first }, { background = opts and opts.background }):after(function(data: any)
				local items: { any } = {}
				for _, pr in nodes(data.search) do
					if pr.number then
						table.insert(items, item(pr))
					end
				end
				resolve(items)
			end, reject)
		end)
	end

	-- (PR Review.) The folder at `path` on GitHub: the repository you push
	-- to (origin's, else as gh chooses; a fork's upstream is everyone's) and
	-- its submodules (its .gitmodules: each one's repository and folder in
	-- it). Kept while the plugin runs.
	local folders: { [string]: Gh.Task } = {}
	function M.folder(path: string): Gh.Task
		if folders[path] then return folders[path] end
		local task = gh.task(function(resolve, reject)
			local function lines(r: any): string
				return if type(r) == "table" and r.status == 0 then r.stdout or "" else ""
			end
			zeron.run("git", { "remote", "-v" }, { cwd = path, timeout = 30 }):after(function(remotes: any)
				local preferred, own = remote_repository(lines(remotes))
				if not own then
					reject(zeron.s("pulls.no_repo"))
					return
				end
				local function done(out: string)
					local by: { [string]: { [string]: string } } = {}
					local names: { string } = {}
					for line in string.gmatch(out, "[^\n]+") do
						local name, key, value = string.match(line, "^submodule%.(.+)%.(%a+)%s+(%S+)$")
						if name and key and value then
							if not by[name] then
								by[name] = {}
								table.insert(names, name)
							end
							by[name][key] = value
						end
					end
					local subs: { any } = {}
					for _, name in names do
						local url = by[name].url
						local repo = if url then submodule_repository(url, own :: string) else nil
						if repo then
							table.insert(subs, { repo = repo, path = by[name].path or name })
						end
					end
					resolve({ preferred = preferred, own = own, subs = subs })
				end
				-- (No .gitmodules, or nothing in it: git says 1, and it's just
				-- its own.)
				zeron.run("git", { "config", "--file", ".gitmodules", "--get-regexp", "^submodule\\..*\\.(path|url)$" }, { cwd = path, timeout = 10 }):after(function(r: any)
					done(lines(r))
				end, function()
					done("")
				end)
			end, function(err: any)
				reject(tostring(if type(err) == "table" and err.message then err.message else err))
			end)
		end)
		-- Share in-flight reads between the home page and checkout picker.
		-- A failed read can be retried on the next visit.
		folders[path] = task
		task:after(function() end, function()
			if folders[path] == task then folders[path] = nil end
		end)
		return task
	end

	-- (PR Review.) A failed check's annotations, GitHub's notes on what
	-- failed and where (its check run's id).
	function M.annotations(url: string, check: number): Gh.Task
		local owner, name = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		return gh.rest("GET", `repos/{owner}/{name}/check-runs/{check}/annotations`)
	end

	-- (PR Review.) An Actions job's log, whole. GitHub answers with a link
	-- elsewhere, which the plugin's own requests may not follow: curl asks,
	-- your token handed it on its input (never its arguments), and curl
	-- leaves it behind as the link goes to another host.
	function M.job_log(url: string, job: number): Gh.Task
		local owner, name = parse(url)
		local token = auth.token()
		return gh.task(function(resolve, reject)
			if not owner or not token then
				reject(zeron.s(if owner then "auth.signed_out" else "pulls.not_pr"))
				return
			end
			zeron.run("curl", {
				"--silent",
				"--show-error",
				"--location",
				"--fail",
				"--max-time",
				"60",
				"--max-filesize",
				"60000000",
				"--header",
				"@-",
				"--header",
				"Accept: application/vnd.github+json",
				"--header",
				"X-GitHub-Api-Version: 2022-11-28",
				"--header",
				"User-Agent: Zeron-PR-Review",
				`https://api.github.com/repos/{owner}/{name}/actions/jobs/{job}/logs`,
			}, { stdin = `Authorization: Bearer {token}\n`, timeout = 75 }):after(function(r: any)
				if type(r) == "table" and r.status == 0 and type(r.stdout) == "string" then
					resolve(r.stdout)
				else
					local why = if type(r) == "table" and type(r.stderr) == "string" then string.match(r.stderr, "curl: %(%d+%) (.-)%s*$") else nil
					reject(why or zeron.s("gh.said_no"))
				end
			end, function(err: any)
				reject(tostring(if type(err) == "table" and err.message then err.message else err))
			end)
		end)
	end

	-- (PR Review.) An Actions run's failed jobs run again.
	function M.rerun(url: string, run: number): Gh.Task
		local owner, name = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		return gh.rest("POST", `repos/{owner}/{name}/actions/runs/{run}/rerun-failed-jobs`)
	end

	-- (PR Review.) The files changed between two commits (since you last
	-- looked): their paths. A commit force-pushed away fails.
	function M.compare(url: string, from: string, to: string): Gh.Task
		local owner, name = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		return gh.task(function(resolve, reject)
			gh.rest("GET", `repos/{owner}/{name}/compare/{from}...{to}`):after(function(c: any)
				local paths: { string } = {}
				for _, f in (type(c) == "table" and c.files) or {} do
					if type(f.filename) == "string" then
						table.insert(paths, f.filename)
					end
				end
				resolve(paths)
			end, reject)
		end)
	end

	-- (PR Review.) A file as it is at a commit, its text.
	function M.contents(url: string, path: string, ref: string): Gh.Task
		local owner, name = parse(url)
		if not owner then
			return failed(zeron.s("pulls.not_pr"))
		end
		return gh.text(`repos/{owner}/{name}/contents/{encoded(path)}?ref={ref}`, "application/vnd.github.raw")
	end

	-- (PR Review.) Merging once checks and reviews allow it, on or off.
	function M.auto_merge(id: string, on: boolean, method: string?): Gh.Task
		if not on then
			return gh.graphql("mutation($id: ID!) { disablePullRequestAutoMerge(input: { pullRequestId: $id }) { clientMutationId } }", { id = id })
		end
		local how = if method == "rebase" then "REBASE" elseif method == "merge" then "MERGE" else "SQUASH"
		return gh.graphql("mutation($id: ID!, $how: PullRequestMergeMethod!) { enablePullRequestAutoMerge(input: { pullRequestId: $id, mergeMethod: $how }) { clientMutationId } }", { id = id, how = how })
	end

	-- (PR Review.) A merged pull request undone: GitHub opens one that
	-- reverts it. Its address and number.
	function M.revert(id: string): Gh.Task
		return gh.task(function(resolve, reject)
			gh.graphql("mutation($id: ID!) { revertPullRequest(input: { pullRequestId: $id }) { revertPullRequest { url number } } }", { id = id }):after(function(data: any)
				local pr = data.revertPullRequest and data.revertPullRequest.revertPullRequest
				if pr and pr.url then
					resolve(pr)
				else
					reject(zeron.s("gh.said_no"))
				end
			end, reject)
		end)
	end

	-- (PR Review.) A reaction of yours on a comment, added or taken back.
	function M.react(subject: string, content: string, on: boolean): Gh.Task
		local verb = if on then "addReaction" else "removeReaction"
		return gh.graphql(`mutation($id: ID!, $content: ReactionContent!) \{ {verb}(input: \{ subjectId: $id, content: $content \}) \{ clientMutationId \} \}`, { id = subject, content = content })
	end

	-- (PR Review.) Your review with its line comments, sent as one:
	-- `event` "COMMENT", "APPROVE" or "REQUEST_CHANGES"; each thread
	-- `{ path, line, side, startLine?, startSide?, body }`.
	function M.submit_review(id: string, commit: string?, event: string, body: string?, threads: { any }): Gh.Task
		local vars: { [string]: any } = { id = id, event = event, threads = threads }
		if commit and commit ~= "" then
			vars.commit = commit
		end
		if body and string.match(body, "%S") then
			vars.body = body
		end
		return gh.graphql(
			"mutation($id: ID!, $commit: GitObjectID, $event: PullRequestReviewEvent!, $body: String, $threads: [DraftPullRequestReviewThread]) { addPullRequestReview(input: { pullRequestId: $id, commitOID: $commit, event: $event, body: $body, threads: $threads }) { pullRequestReview { id } } }",
			vars
		)
	end

	-- (PR Review.) The stack a pull request stands in: the open ones its
	-- branch was made on (each one's base another's branch, down to the
	-- repository's own), it, and the open ones made on its branch. Oldest
	-- first; a lone pull request's stack is itself.
	local STACK = [[
query($owner: String!, $name: String!, $head: String!, $base: String!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    under: pullRequests(headRefName: $base, states: OPEN, first: 1) { nodes { number title url state isDraft baseRefName headRefName } }
    over: pullRequests(baseRefName: $head, states: OPEN, first: 5) { nodes { number title url state isDraft baseRefName headRefName } }
  }
}]]
	function M.stack(url: string, d: any): Gh.Task
		local owner, name = parse(url)
		return gh.task(function(resolve, reject)
			if not owner or type(d.headRefName) ~= "string" or type(d.baseRefName) ~= "string" then
				resolve({})
				return
			end
			local me = { number = d.number, title = d.title, url = d.url or url, state = d.state, isDraft = d.isDraft, current = true }
			local below: { any } = {}
			local above: { any } = {}
			local function done()
				local out: { any } = {}
				for i = #below, 1, -1 do
					table.insert(out, below[i])
				end
				table.insert(out, me)
				for _, pr in above do
					table.insert(out, pr)
				end
				resolve(out)
			end
			-- (Down from its base, a pull request at a time; four at most.)
			local function down(head: string, base: string, first: boolean)
				gh.graphql(STACK, { owner = owner, name = name, head = head, base = base }):after(function(data: any)
					local repo = data.repository or {}
					if first then
						for _, pr in nodes(repo.over) do
							table.insert(above, pr)
						end
					end
					local main = repo.defaultBranchRef and repo.defaultBranchRef.name
					local under = nodes(repo.under)[1]
					if under and base ~= main and #below < 4 then
						table.insert(below, under)
						down(under.headRefName, under.baseRefName, false)
					else
						done()
					end
				end, if first then reject else function()
					done()
				end)
			end
			down(d.headRefName, d.baseRefName, true)
		end)
	end

	function M.forget()
		folders = {}
		gh.forget()
	end
	return M
end
