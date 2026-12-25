--!strict
-- What a workflow's tool row opens to: its phases, the agents of each, and
-- what it came back with.

local Icon = require("@self/icon")
local Markdown = require("@self/markdown")
local control = require("@self/control")
local locale = require("@self/locale")
local status = require("@self/status")

local M = {}

export type State = "queued" | "running" | "done" | "failed" | "stopped"
export type Agent = { id: string, label: string, state: State, subagent: { ref: string, title: string?, status: string? }? }
export type Phase = { id: string, title: string?, agents: { Agent } }
export type Run = { state: State, description: string?, result: string?, ended: number, total: number, phases: { Phase } }

local ROW, MARK = 28, 14
local MOST = 420

local function by_id(it: { id: string }): string
	return it.id
end
-- A row that gets a transcript to open is made again, as a button.
local function by_opens(it: Agent): string
	return `{it.id}:{it.subagent ~= nil}`
end

-- A run's tail in its own row: how far it is, or how it ended short.
function M.progress(run: Run): string
	if run.state == "failed" or run.state == "stopped" then
		return locale.s(`ds.workflow.{run.state}`)
	end
	return if run.total > 0 then `{run.ended}/{run.total}` else ""
end

function M.height(run: Run): number
	local rows = 0
	for _, phase in run.phases do
		rows += #phase.agents + (if phase.title then 1 else 0)
	end
	return math.min(MOST, rows * ROW + 16) + (if run.description then 32 else 0) + (if run.result then 60 else 0)
end

local function mark(state: () -> State): Node
	return ui.switch(state, {
		queued = ui.div { color = "$text.tertiary", Icon { name = "clock-circle", size = MARK } },
		running = status.StatusIcon { kind = "working", size = MARK },
		done = status.StatusIcon { kind = "done", size = MARK },
		failed = status.StatusIcon { kind = "failed", size = MARK },
		stopped = ui.div { color = "$text.tertiary", Icon { name = "stop", size = MARK } },
	})
end

local function agent_row(now: () -> Agent, open: ((sub: any) -> ())?): Node
	local opens = open ~= nil and now().subagent ~= nil
	local function state_word(): string
		return locale.s(`ds.workflow.{now().state}`)
	end
	return ui.button {
		class = "workflow-agent",
		label = function(): string
			local agent = now()
			local name = if opens then locale.s("ds.activity.open_subagent", { title = agent.label }) else agent.label
			return `{name}, {state_word()}`
		end,
		w_full = true,
		min_w = 0,
		h = ROW,
		px = "$space.3",
		gap = "$space.2",
		items = "center",
		bg = "#00000000",
		hover = { bg = if opens then "$hover" else "#00000000" },
		active = { bg = if opens then "$pressed" else "#00000000" },
		focusable = opens,
		focus = if opens then control.ring else { border = 0 },
		cursor = if opens then "pointer" else nil,
		selectable = false,
		on_click = function()
			local sub = now().subagent
			if sub and open then
				open(sub)
			end
		end,
		mark(function(): State
			return now().state
		end),
		ui.text {
			function(): string
				return now().label
			end,
			literal = true,
			grow = 1,
			min_w = 0,
			truncate = true,
			text_size = "$font.size.sm",
			color = "$text.primary",
		},
		ui.text { state_word, shrink = 0, text_size = "$font.size.xs", color = "$text.tertiary" },
		ui.div {
			w = MARK,
			h = MARK,
			shrink = 0,
			items = "center",
			justify = "center",
			color = "$text.tertiary",
			if opens then Icon { name = "arrow-up-right", size = 12 } else nil,
		},
	}
end

local function phase_view(now: () -> Phase, open: ((sub: any) -> ())?): Node
	return ui.column {
		w_full = true,
		ui.show(function(): boolean
			return now().title ~= nil
		end, ui.row {
			w_full = true,
			h = ROW,
			px = "$space.3",
			items = "center",
			ui.text {
				function(): string
					return now().title or ""
				end,
				literal = true,
				grow = 1,
				min_w = 0,
				truncate = true,
				text_size = "$font.size.xs",
				weight = "$font.weight.medium",
				color = "$text.tertiary",
			},
		}),
		ui.each(ui.computed(function(): { Agent }
			return now().agents
		end), function(_a: Agent, _i: number, item: State<Agent>): Node
			return agent_row(function(): Agent
				return item:get()
			end, open)
		end, { key = by_opens, w_full = true }),
	}
end

local function rule(): Node
	return ui.div { w_full = true, h = 1, shrink = 0, bg = "$border.subtle" }
end

function M.View(props: { run: () -> Run, open_subagent: ((sub: any) -> ())? }): Node
	local run = props.run
	return ui.column {
		class = "workflow-run",
		w_full = true,
		min_w = 0,
		ui.show(function(): boolean
			return run().description ~= nil
		end, ui.text {
			function(): string
				return run().description or ""
			end,
			literal = true,
			wrap = true,
			w_full = true,
			px = "$space.3",
			pt = "$space.2",
			text_size = "$font.size.sm",
			line_height = "$font.line.sm",
			color = "$text.secondary",
		}),
		ui.scroll {
			w_full = true,
			max_h = ui.raw(MOST, "a long run scrolls inside its card, as long output does"),
			fade = { 14, 14 },
			fade_overflow = true,
			ui.column {
				w_full = true,
				py = "$space.1",
				ui.each(ui.computed(function(): { Phase }
					return run().phases
				end), function(_p: Phase, _i: number, item: State<Phase>): Node
					return phase_view(function(): Phase
						return item:get()
					end, props.open_subagent)
				end, { key = by_id, w_full = true }),
			},
		},
		ui.show(function(): boolean
			return run().result ~= nil
		end, function(): Node
			return ui.column {
				class = "workflow-result",
				w_full = true,
				min_w = 0,
				rule(),
				ui.div {
					w_full = true,
					min_w = 0,
					px = "$space.3",
					py = "$space.2",
					Markdown {
						text = function(): string
							return run().result or ""
						end,
						small = true,
						ink = "$text.secondary",
					},
				},
			}
		end),
	}
end

return M
