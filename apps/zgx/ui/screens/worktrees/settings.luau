-- How a project's chats and worktrees behave, on its page in Settings. Each
-- change saves by itself, over whatever else is saved by then.

local ds = require("@ds")
local Segmented = require("@ds/segmented")
local Dropdown = require("@ds/dropdown")
local TextField = require("@ds/text_field")
local data = require("@app/screens/worktrees/data")
local actions = require("@app/screens/worktrees/actions")
local pane = require("@app/screens/worktrees/pane")
local route = require("@app/screens/shell/route")

local function t(key: string, args: { [string]: any }?): Message
	return ui.t(`worktrees.{key}`, args)
end

local places = ui.state("worktrees_places", {} :: { [string]: any })

return ui.component(function(props: { project: string }): Node
	local id = props.project
	local function project(): any
		return data.project(id)
	end
	local p = project()
	if not p or not p.git then
		return ui.div {}
	end
	ui.after(0, function()
		data.read_settings(p, true)
		data.refresh(id)
		data.call(p.device, "GetWorktreeLocationSettings", {}, function(status: any)
			places:set_key(p.device, status)
		end)
	end)
	local function defaults(): any
		local s = data.settings(id)
		return (s and s.defaults) or {}
	end
	local function complain(why: string)
		ds.toast.show { title = t("couldnt_save"):get(), body = why, tone = "danger" }
		data.read_settings(p, true)
	end
	local function save(field: string, value: any)
		data.change_settings(p, { [field] = value }, complain)
	end
	-- A control's state, following what is saved.
	local function follow<T>(read: () -> T): State<T>
		local state = ui.use_state(read())
		ui.effect(function()
			local now = read()
			if state:peek() ~= now then
				state:set(now)
			end
		end)
		return state
	end
	local starts = follow(function(): string
		return defaults().newChatsIn or "worktree"
	end)
	local archived = follow(function(): string
		return defaults().onLastArchive or "ask"
	end)
	local prefix = follow(function(): string
		return defaults().branchPrefix or ""
	end)
	local renames = follow(function(): boolean
		return defaults().renameFromTitle ~= false
	end)
	local requires_setup = follow(function(): boolean
		return defaults().requireSuccessfulSetup == true
	end)
	local folder = follow(function(): string
		local at = places:get()[p.device]
		return if at then at.effectiveDirectory or "" else ""
	end)
	ui.effect(function()
		local now = starts:get()
		if now ~= (data.settings(id) and defaults().newChatsIn or "worktree") then
			ui.after(0, function()
				save("newChatsIn", now)
			end)
		end
	end)
	return ui.show(function(): boolean
		-- (Only where the engine keeps them.)
		return data.supports(p.device) and data.settings(id) ~= nil
	end, function(): Node
		return ds.Settings.Section {
			title = t("tab"),
			ds.Settings.Group {
				ds.Settings.Row {
					label = t("set_starts"),
					control = Segmented {
						value = starts,
						label = t("set_starts"),
						options = {
							{ value = "worktree", label = ui.t("ds.where.new") },
							{ value = "main", label = ui.t("ds.where.main") },
						},
					},
				},
				ds.Settings.Row {
					label = t("set_folder"),
					description = function(): string
						local at = places:get()[p.device]
						return if at and at.environmentOverride then t("set_folder_env"):get() else ""
					end,
					control = TextField {
						value = folder,
						name = t("set_folder"),
						size = "sm",
						w = 240,
						disabled = function(): boolean
							local at = places:get()[p.device]
							return at == nil or at.environmentOverride ~= nil
						end,
						on_commit = function(text: string)
							local at = places:peek()[p.device]
							local path = string.match(text, "^%s*(.-)%s*$") or ""
							if not at or path == at.effectiveDirectory then
								return
							end
							local own = path ~= "" and path ~= at.defaultDirectory
							data.call(p.device, "SetWorktreeLocationSettings", { useCustomDirectory = own, customDirectory = if own then path else ui.null }, function(status: any)
								places:set_key(p.device, status)
							end, function(why: string)
								complain(why)
								folder:set(at.effectiveDirectory)
							end)
						end,
					},
				},
				ds.Settings.Row {
					label = t("set_prefix"),
					control = TextField {
						value = prefix,
						name = t("set_prefix"),
						size = "sm",
						w = 160,
						on_commit = function(text: string)
							if text ~= defaults().branchPrefix then
								save("branchPrefix", text)
							end
						end,
					},
				},
				ds.Settings.Row {
					label = t("set_rename"),
					control = ds.Switch {
						value = renames,
						label = t("set_rename"),
						on_change = function(on: boolean)
							save("renameFromTitle", on)
						end,
					},
				},
				ds.Settings.Row {
					label = t("set_require_setup"),
					control = ds.Switch {
						value = requires_setup,
						label = t("set_require_setup"),
						on_change = function(on: boolean)
							save("requireSuccessfulSetup", on)
						end,
					},
				},
				ds.Settings.Row {
					label = t("set_archive"),
					description = function(): string
						return if archived:get() == "remove" then t("ignored_too"):get() else ""
					end,
					control = Dropdown {
						value = archived,
						label = t("set_archive"),
						width = 200,
						items = {
							{ value = "ask", label = t("set_ask"):get() },
							{ value = "keep", label = t("keep"):get() },
							{ value = "remove", label = t("remove"):get() },
						},
						on_choose = function(value: string)
							save("onLastArchive", value)
						end,
					},
				},
				ds.Settings.Row {
					label = t("set_now"),
					description = function(): string
						local list = data.list(id)
						local n, idle = 0, 0
						for _, row in if list then list.rows else {} do
							if not row.main then
								n += 1
								idle += if pane.spare(row, #data.chats_in(p.device, row.path)) then 1 else 0
							end
						end
						return t("set_now_count", { n = n, idle = idle }):get()
					end,
					control = ds.Button {
						ui.t("common.open"),
						size = "sm",
						tone = "secondary",
						on_click = function()
							local chat = route.session:peek()
							route.leave_settings()
							actions.show(chat, id)
						end,
					},
				},
			},
		}
	end)
end)
