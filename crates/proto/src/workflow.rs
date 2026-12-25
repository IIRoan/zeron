//! A workflow: one background tool call that starts many agents. Its card is
//! the tool call itself, whose input is replaced by the run's latest state.

use serde::{Deserialize, Serialize};

use crate::ToolCall;

const NAME: &str = "Workflow";
/// Between the workflow's own tool id and its agent's, in the agent's spawn id.
const AGENT_MARK: &str = "--";

pub const WORKFLOW_MAX_AGENTS: usize = 400;
pub const WORKFLOW_MAX_PHASES: usize = 64;
pub const WORKFLOW_LABEL_MAX_CHARS: usize = 120;
pub const WORKFLOW_TEXT_MAX_CHARS: usize = 4_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorkflowState {
    Queued,
    #[default]
    Running,
    Done,
    Failed,
    Stopped,
}

impl WorkflowState {
    pub fn ended(self) -> bool {
        matches!(self, Self::Done | Self::Failed | Self::Stopped)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkflowAgent {
    /// The id its transcript's events are tagged with; the engine turns it into `doc`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    /// The doc its transcript is in, once it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub doc: Option<String>,
    pub label: String,
    /// Its phase's place in `WorkflowRun::phases`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub phase: Option<usize>,
    pub state: WorkflowState,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkflowRun {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub state: WorkflowState,
    #[serde(default)]
    pub phases: Vec<String>,
    #[serde(default)]
    pub agents: Vec<WorkflowAgent>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<String>,
    /// Read back from disk when a chat is resumed, not reported by a live run.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub restored: bool,
}

impl WorkflowRun {
    /// The run once nothing is left to finish it.
    pub fn stop(&mut self) {
        let agents = self.agents.iter_mut().map(|agent| &mut agent.state);
        for state in agents.chain([&mut self.state]).filter(|state| !state.ended()) {
            *state = WorkflowState::Stopped;
        }
    }

    pub fn capped(mut self) -> Self {
        self.agents.truncate(WORKFLOW_MAX_AGENTS);
        self.phases.truncate(WORKFLOW_MAX_PHASES);
        let labels = self.agents.iter_mut().map(|agent| &mut agent.label);
        for label in labels.chain(&mut self.phases) {
            cap(label, WORKFLOW_LABEL_MAX_CHARS);
        }
        for text in [&mut self.description, &mut self.result].into_iter().flatten() {
            cap(text, WORKFLOW_TEXT_MAX_CHARS);
        }
        self
    }
}

fn cap(text: &mut String, max: usize) {
    if let Some((at, _)) = text.char_indices().nth(max) {
        text.truncate(at);
        text.push('…');
    }
}

/// The spawn id of a workflow's agent.
pub fn workflow_agent_id(workflow: &str, agent: &str) -> String {
    format!("{workflow}{AGENT_MARK}{agent}")
}

/// The tool id of the workflow a spawn id belongs to.
pub fn workflow_of_agent(id: &str) -> Option<&str> {
    id.split_once(AGENT_MARK).map(|(workflow, _)| workflow)
}

impl ToolCall {
    pub fn workflow(name: &str, run: &WorkflowRun) -> Self {
        ToolCall::Unknown {
            name: match name.trim() {
                "" => NAME.into(),
                name => format!("{NAME}: {name}"),
            },
            input: serde_json::to_value(run).ok(),
        }
    }

    pub fn is_workflow(&self) -> bool {
        self.workflow_name().is_some()
    }

    /// Its name, empty when it was not given one.
    pub fn workflow_name(&self) -> Option<&str> {
        let ToolCall::Unknown { name, .. } = self else {
            return None;
        };
        match name.strip_prefix(NAME)? {
            "" => Some(""),
            rest => rest.strip_prefix(": "),
        }
    }

    /// The run's state. None for the call as the agent made it.
    pub fn workflow_run(&self) -> Option<WorkflowRun> {
        self.workflow_name()?;
        let ToolCall::Unknown { input: Some(input), .. } = self else {
            return None;
        };
        input.get("state")?;
        WorkflowRun::deserialize(input).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn agent(state: WorkflowState) -> WorkflowAgent {
        WorkflowAgent {
            label: "read:high".into(),
            state,
            ..WorkflowAgent::default()
        }
    }

    #[test]
    fn a_run_survives_its_tool_call_and_the_agents_own_call_is_no_run() {
        let run = WorkflowRun {
            agents: vec![agent(WorkflowState::Running)],
            ..WorkflowRun::default()
        };
        let call = ToolCall::workflow("tides", &run);
        assert_eq!(call.workflow_name(), Some("tides"));
        assert_eq!(call.workflow_run(), Some(run));
        let made = ToolCall::Unknown {
            name: "Workflow".into(),
            input: Some(serde_json::json!({ "script": "return 1" })),
        };
        assert!(made.is_workflow() && made.workflow_run().is_none());
        let other = ToolCall::Unknown { name: "Workflows".into(), input: None };
        assert!(!other.is_workflow());
    }

    #[test]
    fn stopping_a_run_keeps_what_already_ended() {
        use WorkflowState::*;
        let mut run = WorkflowRun {
            agents: [Queued, Running, Done, Failed].map(agent).into(),
            ..WorkflowRun::default()
        };
        run.stop();
        assert_eq!(run.state, Stopped);
        let states: Vec<_> = run.agents.iter().map(|a| a.state).collect();
        assert_eq!(states, [Stopped, Stopped, Done, Failed]);
    }

    #[test]
    fn an_agents_spawn_id_names_its_workflow() {
        let id = workflow_agent_id("toolu_1", "a6ec");
        assert_eq!(workflow_of_agent(&id), Some("toolu_1"));
        assert_eq!(workflow_of_agent("toolu_1"), None);
    }
}
