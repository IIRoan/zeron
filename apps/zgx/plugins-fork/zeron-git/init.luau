--!strict

local zeron = require("./fork_sdk")(require("./zeron")("zeron-git"), "zeron-git")
local PanelHome = require("@ds/panel_home")
local Repo = require("./repo")(zeron)
local words = require("./words")(zeron)
local View = require("./view")(zeron, Repo, words)

zeron.tab(Repo.KINDS.changes, function(tab: any): Node
	return View { tab = tab, view = "changes", panel = zeron.context("panel") }
end)
zeron.tab(Repo.KINDS.history, function(tab: any): Node
	return View { tab = tab, view = "history", panel = zeron.context("panel") }
end)
zeron.tab(Repo.KINDS.commit, function(tab: any): Node
	return View { tab = tab, view = "commit", panel = zeron.context("panel") }
end)
zeron.tab("git", function(tab: any): Node
	return View { tab = tab, view = if tab.data and tab.data.view == "history" then "history" else "changes", panel = zeron.context("panel") }
end)

-- The Explorer asks for a changed file as last committed (Linux Workbench's
-- screens/files): the bars beside its changed lines are what differs from it.
do
	local wanted = ui.shared("files.head_wanted", nil :: any)
	local heads = ui.shared("files.heads", {} :: { [string]: string })
	ui.effect(function()
		local want = wanted:get()
		if not want then
			return
		end
		zeron.service(want.device):call("head_text", { cwd = want.cwd, path = want.path }, { timeout = 30 }):after(function(r: any)
			heads:set_key(want.key, r and r.text or nil)
		end, function(err: any)
			print(`git: a file as last committed wasn't read: {err}`)
		end)
	end)
end

zeron.place {
	-- (First: what most open it for.)
	at = "hook:panel.empty",
	before = function(): Node
		local session = zeron.context("session")
		local panel = zeron.context("panel")
		if not session or not panel then
			return ui.div {}
		end
		local function row(id: string, icon: string, label: () -> string, view: string, letter: string): Node
			return PanelHome.Choice {
				id = id,
				icon = icon :: any,
				label = label :: any,
				key = letter,
				kind = if view == "history" then Repo.KINDS.history else Repo.KINDS.changes,
				on_click = function()
					Repo.open_tab(panel, session.id, view)
				end,
			}
		end
		return ui.column {
			id = "git-empty-rows",
			w_full = true,
			gap = "$zeron.list.gap",
			row("git-open-changes", "git-branch", zeron.t("empty_page.changes"), "changes", "C"),
			if Repo.HISTORY then row("git-open-history", "git-commit", zeron.t("empty_page.history"), "history", "H") else nil,
		}
	end,
}

zeron.place {
	at = "slot:zeron.panel.branch",
	after = require("./branch_row")(zeron, Repo),
}

-- On the tools rail (Linux Workbench's): how many files the open chat's
-- checkout has uncommitted. Read as the chat shows and as its turns start and
-- end, and with the tab whenever that reads; never on a timer.
zeron.place {
	at = "slot:linux-workbench.rail.git",
	after = function(): Node
		local asked = ""
		-- (The rail's chat, held from the build: read bare later, it is the
		-- page's, and Settings has none.)
		local session = zeron.live("session")
		local function chat(): string?
			local s = session()
			return if s then s.id else nil
		end
		local function current(): any
			local id = chat()
			return if id then Repo.get(id) else nil
		end
		ui.effect(function()
			local id = chat()
			local record = if id then zeron.sessions()[id] else nil
			if not record or not record.cwd or record.cwd == "" then
				return
			end
			local key = `{id}|{record.cwd}|{record.branch or ""}|{record.status or ""}`
			if key ~= asked then
				asked = key
				Repo.get(id).refresh()
			end
		end)
		local function count(): number
			local m = current()
			local s = if m then m.status:get() else nil
			return if s then s.changes or 0 else 0
		end
		-- (On its tab too.)
		ui.effect(function()
			local id, n = chat(), count()
			if id then
				zeron.badge(id, Repo.KINDS.changes, if n > 0 then { count = n } else nil)
			end
		end)
		return ui.show(function(): boolean
			return count() > 0
		end, ui.row {
			id = "git-rail-count",
			h = 20,
			min_w = 20,
			px = "$zeron.space.hair",
			items = "center",
			justify = "center",
			rounded = "$radius.full",
			bg = "$zeron.accent.fill",
			border = 2,
			border_color = "$zeron.window",
			ui.text {
				function(): string
					local n = count()
					return if n > 99 then "99+" else tostring(n)
				end,
				text_size = "$font.size.xs",
				weight = "$font.weight.medium",
				color = "$zeron.primary.text",
				tabular = true,
			},
		})
	end,
}

do
	local was: { [string]: string } = {}
	local function new(s: any): boolean
		local made = tonumber(s.created)
		if not made then
			return false
		end
		if made > 1e12 then
			made /= 1000
		end
		return os.time() - made < 60
	end
	ui.effect(function()
		local sessions = zeron.sessions()
		for id, s in sessions do
			local status = s.status or ""
			local before = was[id]
			was[id] = status
			local started = status == "working" and before ~= "working" and (before ~= nil or new(s))
			if started and type(s.cwd) == "string" and s.cwd ~= "" then
				zeron.service(s.device):call("turn_start", { cwd = s.cwd, chat = id }, { timeout = 120 }):after(nil, function(err: any)
					print(`git: turn_start for {id}: {err}`)
				end)
			end
		end
	end)
end
