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

zeron.place {
	at = "hook:panel.empty",
	after = function(): Node
		local session = zeron.context("session")
		local panel = zeron.context("panel")
		if not session or not panel then
			return ui.div {}
		end
		local key = zeron.live("panel_key")
		local now = key()
		local seen = if type(now) == "table" then now.n else nil
		ui.effect(function()
			local k = key()
			if type(k) ~= "table" or k.n == seen then
				return
			end
			seen = k.n
			local letter = string.upper(tostring(k.key or ""))
			if letter == "C" or (Repo.HISTORY and letter == "H") then
				ui.after(0, function()
					Repo.open_tab(panel, session.id, if letter == "H" then "history" else "changes")
				end)
			end
		end)
		local function row(id: string, icon: string, label: () -> string, view: string, letter: string): Node
			return PanelHome.Choice {
				id = id,
				icon = icon :: any,
				label = label :: any,
				key = letter,
				on_click = function()
					Repo.open_tab(panel, session.id, view)
				end,
			}
		end
		return ui.column {
			id = "git-empty-rows",
			w_full = true,
			gap = "$zeron.list.gap",
			row("git-open-changes", "file-diff", zeron.t("empty_page.changes"), "changes", "C"),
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
		local function current(): any
			local s = zeron.read("session")
			return if s and s.id then Repo.get(s.id) else nil
		end
		ui.effect(function()
			local s = zeron.read("session")
			local record = if s and s.id then zeron.sessions()[s.id] else nil
			if not record or not record.cwd or record.cwd == "" then
				return
			end
			local key = `{s.id}|{record.cwd}|{record.branch or ""}|{record.status or ""}`
			if key ~= asked then
				asked = key
				Repo.get(s.id).refresh()
			end
		end)
		local function count(): number
			local m = current()
			local s = if m then m.status:get() else nil
			return if s then s.changes or 0 else 0
		end
		return ui.show(function(): boolean
			return count() > 0
		end, ui.row {
			id = "git-rail-count",
			h = 16,
			min_w = 16,
			px = "$space.1",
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
