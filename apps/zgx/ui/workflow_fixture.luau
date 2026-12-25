ui.theme.strict("warn")
local ds = require("@ds")
ds.setup()
local Activity = require("@ds/activity")

-- A chat's turn has ended; the workflow it started goes on.
local step = ui.state("workflow_step", 1)
ui.command { id = "workflow_next", title = "The workflow goes on", run = function()
	step:set(step:peek() + 1)
end }
local opened = ui.state("workflow_opened", "")

local function agent(id: string, label: string, state: string): any
	local status = if state == "failed" then "failed" elseif state == "running" then "running" else "done"
	return {
		id = id,
		label = label,
		state = state,
		subagent = if state == "queued" then nil else { ref = `chat--sub--{id}`, title = label, status = status },
	}
end

local function run(at: number): any
	local first = if at == 1 then "running" else "done"
	return {
		state = if at == 3 then "done" else "running",
		description = "Two readers look at the harbour notes, one writes the summary",
		result = if at == 3 then "The two times are **06:12** and **12:40**." else nil,
		ended = if at == 1 then 0 elseif at == 2 then 2 else 3,
		total = if at == 1 then 2 else 3,
		phases = {
			{ id = "0", title = "Read", agents = { agent("0", "read:high", first), agent("1", "read:low", if at == 1 then "queued" else "failed") } },
			{ id = "1", title = "Report", agents = if at == 1 then {} else { agent("2", "report", if at == 2 then "running" else "done") } },
		},
	}
end

return ui.column {
	w_full = true,
	h_full = true,
	p = "$space.4",
	ui.scroll {
		w_full = true,
		h_full = true,
		Activity {
			key = "workflow",
			summary = function(): string
				return "Called 2 tools"
			end,
			open_subagent = function(sub: any)
				opened:set(sub.ref)
			end,
			tools = function(): { any }
				return {
					{ id = "w1", kind = "workflow", verb = if step:get() < 3 then "Running a workflow" else "Ran a workflow", target = "harbour-check", workflow = run(step:get()) },
					{ id = "r1", kind = "read", verb = "Read", target = "notes.txt" },
				}
			end,
		},
	},
}
