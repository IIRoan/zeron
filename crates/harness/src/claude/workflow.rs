//! A Workflow tool's run. The parent's stream reports its phases and agents
//! (`task_progress`), but not what the agents say: each writes its own
//! transcript under the session's `subagents/workflows/<run>/`, read here.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use tokio::time::Instant;
use zeron_proto::{
    AgentEvent, DoneStatus, ToolCall, WorkflowAgent, WorkflowRun, WorkflowState, workflow_agent_id,
};

use super::background::WORKFLOW_TASK;
use super::normalize::{Normalizer, path_safe, tag, task_outcome};
use super::wire::{Frame, SystemFrame};
use crate::jsonl_tail::TailReader;

const POLL: Duration = Duration::from_millis(250);
/// Every update of the card rewrites it whole, so a larger run shows them less often.
const CARD_EVERY: Duration = Duration::from_millis(500);
const CARD_EVERY_PER_AGENT: Duration = Duration::from_millis(20);
/// The CLI reports a run's end before its last agent's last words are on disk,
/// and can drop it from its task list before it reports how it ended.
const GRACE: Duration = Duration::from_secs(1);

#[derive(Default)]
pub(super) struct Workflows {
    runs: Vec<Run>,
    next: Option<Instant>,
}

#[derive(Default)]
struct Run {
    tool: String,
    task: String,
    name: String,
    description: Option<String>,
    state: WorkflowState,
    result: Option<String>,
    dir: Option<PathBuf>,
    phases: BTreeMap<u64, String>,
    agents: BTreeMap<u64, Agent>,
    /// Transcripts of agents a retry replaced.
    replaced: Vec<Transcript>,
    changed: bool,
    shown: Option<Instant>,
    /// When the CLI's task list last lost it without a word on its end.
    unlisted: Option<Instant>,
    /// Until when an ended run's transcripts may still grow.
    settles: Option<Instant>,
}

#[derive(Default)]
struct Agent {
    id: Option<String>,
    label: String,
    phase: Option<u64>,
    state: WorkflowState,
    transcript: Option<Transcript>,
}

struct Transcript {
    chip: String,
    reader: TailReader,
    /// The card names this agent, so its events have somewhere to go.
    announced: bool,
    prompted: bool,
    /// Its agent had ended at the last read: one more read gets its last words.
    ending: bool,
    settled: bool,
}

impl Workflows {
    pub fn observe(&mut self, frame: &Frame, norm: &mut Normalizer) -> Vec<AgentEvent> {
        match frame {
            Frame::System(system) if !system.owned_by_subagent => self.system(system, norm),
            Frame::User(message) if message.parent_tool_use_id.is_none() => {
                if let Some((tool, launched)) = launched(message.tool_use_result.as_ref(), || {
                    message
                        .message
                        .blocks()
                        .find(|b| b.kind == "tool_result")
                        .map(|b| b.tool_use_id)
                }) {
                    let run = self.run(&tool);
                    run.dir = Some(launched);
                    self.wake();
                }
                Vec::new()
            }
            _ => Vec::new(),
        }
    }

    pub fn next_read(&self) -> Option<Instant> {
        self.next
    }

    pub fn read(&mut self, norm: &mut Normalizer) -> Vec<AgentEvent> {
        let now = Instant::now();
        let events = self
            .runs
            .iter_mut()
            .filter(|run| run.open())
            .flat_map(|run| run.read(norm, now))
            .collect();
        self.next = self.runs.iter().any(Run::open).then(|| now + POLL);
        events
    }

    /// The agent process is gone, and its runs with it.
    pub fn stop(&mut self, norm: &mut Normalizer) -> Vec<AgentEvent> {
        self.next = None;
        self.runs
            .iter_mut()
            .filter(|run| run.open())
            .flat_map(|run| {
                if !run.state.ended() {
                    run.end(WorkflowState::Stopped);
                }
                run.settles = None;
                run.read(norm, Instant::now())
            })
            .collect()
    }

    fn wake(&mut self) {
        self.next.get_or_insert_with(Instant::now);
    }

    fn run(&mut self, tool: &str) -> &mut Run {
        let at = self.runs.iter().position(|run| run.tool == tool);
        let at = at.unwrap_or_else(|| {
            self.runs.push(Run {
                tool: tool.to_owned(),
                changed: true,
                ..Run::default()
            });
            self.runs.len() - 1
        });
        &mut self.runs[at]
    }

    fn system(&mut self, system: &SystemFrame, norm: &mut Normalizer) -> Vec<AgentEvent> {
        let task = system.task_id.as_deref().unwrap_or_default();
        match system.subtype.as_str() {
            "task_started" if system.task_type.as_deref() == Some(WORKFLOW_TASK) => {
                let Some(tool) = system.tool_use_id.as_deref().filter(|id| !id.is_empty()) else {
                    return Vec::new();
                };
                let run = self.run(tool);
                run.task = task.to_owned();
                run.name = system.workflow_name.clone().unwrap_or_default();
                run.description = system.description.clone();
                self.wake();
                return self.read(norm);
            }
            "background_tasks_changed" => {
                let listed = |run: &Run| {
                    let mut tasks = system.tasks.iter().flatten();
                    tasks.any(|t| t.get("task_id").and_then(Value::as_str) == Some(&run.task))
                };
                for run in self.runs.iter_mut().filter(|run| !run.task.is_empty()) {
                    run.unlisted = match listed(run) {
                        true => None,
                        false => run.unlisted.or_else(|| Some(Instant::now())),
                    };
                }
                return Vec::new();
            }
            "task_progress" | "task_notification" => {}
            _ => return Vec::new(),
        }
        let Some(run) = self.runs.iter_mut().find(|run| !task.is_empty() && run.task == task)
        else {
            return Vec::new();
        };
        run.progress(system.workflow_progress.as_deref().unwrap_or_default());
        if system.subtype == "task_progress" {
            return Vec::new();
        }
        let state = match task_outcome(system.status.as_deref().unwrap_or_default()) {
            Some(DoneStatus::Completed) => WorkflowState::Done,
            Some(DoneStatus::Errored) => WorkflowState::Failed,
            Some(DoneStatus::Interrupted) => WorkflowState::Stopped,
            None => return Vec::new(),
        };
        // The stream leaves agents out of a long run's list; its output has them all.
        let output = system.output_file.as_deref().and_then(|path| read_json(Path::new(path)));
        run.finished(output.as_ref());
        if run.result.is_none() && state == WorkflowState::Failed {
            run.result = system.summary.clone();
        }
        run.end(state);
        let events = run.read(norm, Instant::now());
        self.wake();
        events
    }
}

impl Run {
    fn open(&self) -> bool {
        let unread = |agent: &Agent| agent.transcript.as_ref().is_some_and(|t| !t.settled);
        !self.state.ended() || self.changed || self.agents.values().any(unread)
    }

    fn progress(&mut self, items: &[Value]) {
        for item in items {
            let text = |key: &str| item.get(key).and_then(Value::as_str).map(str::to_owned);
            let number = |key: &str| item.get(key).and_then(Value::as_u64);
            let Some(index) = number("index") else { continue };
            match item.get("type").and_then(Value::as_str) {
                Some("workflow_phase") => {
                    let title = text("title").unwrap_or_default();
                    self.changed |= self.phases.insert(index, title.clone()) != Some(title);
                }
                Some("workflow_agent") => {
                    let phase = number("phaseIndex");
                    if let (Some(phase), Some(title)) = (phase, text("phaseTitle")) {
                        self.phases.entry(phase).or_insert(title);
                    }
                    let state = agent_state(item);
                    let label = text("label").unwrap_or_else(|| format!("Agent {index}"));
                    let id = text("agentId").filter(|id| path_safe(id));
                    let agent = self.agents.entry(index).or_default();
                    self.changed |=
                        (&agent.label, agent.phase, agent.state) != (&label, phase, state);
                    // A retry is a new agent with a transcript of its own.
                    if id.is_some() && agent.id != id {
                        agent.id = id;
                        self.replaced.extend(agent.transcript.take());
                    }
                    (agent.label, agent.phase, agent.state) = (label, phase, state);
                }
                _ => {}
            }
        }
    }

    /// What a run's own record of its end adds: the whole list, and its result.
    fn finished(&mut self, record: Option<&Value>) {
        let Some(record) = record else { return };
        if let Some(items) = record.get("workflowProgress").and_then(Value::as_array) {
            self.progress(items);
        }
        self.result = ["result", "error"]
            .iter()
            .filter_map(|key| record.get(*key))
            .find_map(|value| match value {
                Value::Null => None,
                Value::String(text) => Some(text.clone()),
                other => serde_json::to_string_pretty(other).ok(),
            })
            .filter(|text| !text.trim().is_empty());
    }

    fn read(&mut self, norm: &mut Normalizer, now: Instant) -> Vec<AgentEvent> {
        if !self.state.ended() && self.unlisted.is_some_and(|at| now >= at + GRACE) {
            self.end(WorkflowState::Stopped);
        }
        let settled = self.state.ended() && self.settles.is_none_or(|at| now >= at);
        if let Some(dir) = &self.dir {
            for agent in self.agents.values_mut().filter(|agent| agent.transcript.is_none()) {
                let Some(id) = &agent.id else { continue };
                let path = dir.join(format!("agent-{id}.jsonl"));
                if path.is_file() {
                    agent.transcript = Some(Transcript {
                        chip: workflow_agent_id(&self.tool, id),
                        reader: TailReader::new(path),
                        announced: false,
                        prompted: false,
                        ending: false,
                        settled: false,
                    });
                    self.changed = true;
                }
            }
        }
        let every = CARD_EVERY + CARD_EVERY_PER_AGENT * self.agents.len() as u32;
        let due = self.state.ended() || self.shown.is_none_or(|at| now >= at + every);
        let mut events = Vec::new();
        for mut old in self.replaced.drain(..).filter(|old| old.announced && !old.settled) {
            events.extend(old.read(norm));
            events.push(tag(&old.chip, done(WorkflowState::Stopped)));
        }
        if self.changed && due {
            self.changed = false;
            self.shown = Some(now);
            events.push(self.card(false));
            for transcript in self.agents.values_mut().filter_map(|a| a.transcript.as_mut()) {
                transcript.announced = true;
            }
        }
        for agent in self.agents.values_mut() {
            let ended = agent.state.ended();
            let Some(transcript) = &mut agent.transcript else { continue };
            if transcript.announced && !transcript.settled {
                events.extend(transcript.read(norm));
                if settled || (ended && transcript.ending && !self.state.ended()) {
                    transcript.settled = true;
                    events.push(tag(&transcript.chip, done(agent.state)));
                }
                transcript.ending = ended;
            }
        }
        events
    }

    fn end(&mut self, state: WorkflowState) {
        self.state = state;
        self.changed = true;
        self.settles = Some(Instant::now() + GRACE);
        for agent in self.agents.values_mut().filter(|agent| !agent.state.ended()) {
            agent.state = WorkflowState::Stopped;
        }
    }

    fn card(&self, restored: bool) -> AgentEvent {
        let agents = self.agents.values().map(|agent| WorkflowAgent {
            id: match &agent.transcript {
                Some(transcript) => Some(transcript.chip.clone()),
                None if restored => agent.id.as_ref().map(|id| workflow_agent_id(&self.tool, id)),
                None => None,
            },
            doc: None,
            label: agent.label.clone(),
            phase: agent.phase.and_then(|phase| self.phases.keys().position(|k| *k == phase)),
            state: agent.state,
        });
        let run = WorkflowRun {
            description: self.description.clone().filter(|d| !d.trim().is_empty()),
            state: self.state,
            phases: self.phases.values().cloned().collect(),
            agents: agents.collect(),
            result: self.result.clone(),
            restored,
        };
        AgentEvent::ToolCall {
            id: self.tool.clone(),
            call: ToolCall::workflow(&self.name, &run.capped()),
        }
    }
}

impl Transcript {
    fn read(&mut self, norm: &mut Normalizer) -> Vec<AgentEvent> {
        let mut events = Vec::new();
        for record in self.reader.read_new() {
            if !self.prompted
                && let Some(text) = prompt(&record)
            {
                self.prompted = true;
                events.push(tag(&self.chip, AgentEvent::UserMessage { text }));
            }
            events.extend(norm.transcript_record(&self.chip, record).0);
        }
        events
    }
}

fn done(state: WorkflowState) -> AgentEvent {
    AgentEvent::Done {
        status: match state {
            WorkflowState::Failed => DoneStatus::Errored,
            WorkflowState::Stopped => DoneStatus::Interrupted,
            _ => DoneStatus::Completed,
        },
        result: None,
        error: None,
        session_id: None,
    }
}

fn agent_state(item: &Value) -> WorkflowState {
    match item.get("state").and_then(Value::as_str).unwrap_or_default() {
        "start" | "queued" if item.get("startedAt").is_none_or(Value::is_null) => {
            WorkflowState::Queued
        }
        "done" => WorkflowState::Done,
        "skipped" => WorkflowState::Stopped,
        state => match task_outcome(state) {
            Some(DoneStatus::Completed) => WorkflowState::Done,
            Some(DoneStatus::Errored) => WorkflowState::Failed,
            Some(DoneStatus::Interrupted) => WorkflowState::Stopped,
            None => WorkflowState::Running,
        },
    }
}

/// The task an agent was given: its first message, without the note the CLI
/// frames it with and the indent it puts on every line.
fn prompt(record: &Value) -> Option<String> {
    if record.get("type").and_then(Value::as_str) != Some("user") {
        return None;
    }
    let content = record.pointer("/message/content")?;
    let text = content.as_str().or_else(|| {
        content.as_array()?.iter().find_map(|block| block.get("text").and_then(Value::as_str))
    })?;
    let text = match text.strip_prefix("[Workflow harness").and_then(|t| t.split_once('\n')) {
        Some((_, task)) => task
            .lines()
            .map(|line| line.strip_prefix("  ").unwrap_or(line))
            .collect::<Vec<_>>()
            .join("\n"),
        None => text.to_owned(),
    };
    (!text.trim().is_empty()).then_some(text)
}

fn read_json(path: &Path) -> Option<Value> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

/// A Workflow tool's result: the call's id, and where its agents write.
fn launched(
    result: Option<&Value>,
    tool: impl FnOnce() -> Option<String>,
) -> Option<(String, PathBuf)> {
    let result = result?;
    if result.get("taskType").and_then(Value::as_str) != Some(WORKFLOW_TASK) {
        return None;
    }
    let dir = result.get("transcriptDir").and_then(Value::as_str)?;
    Some((tool().filter(|id| !id.is_empty())?, PathBuf::from(dir)))
}

/// The card of a run an earlier process of this session started, from the
/// session's record of its launch and the files the run left.
pub(super) fn restore(record: &Value) -> Option<AgentEvent> {
    let result = record.get("toolUseResult")?;
    let (tool, dir) = launched(Some(result), || {
        let blocks = record.pointer("/message/content")?.as_array()?;
        let id = blocks.iter().find_map(|block| block.get("tool_use_id")?.as_str())?;
        Some(id.to_owned())
    })?;
    let text = |key: &str| result.get(key).and_then(Value::as_str).map(str::to_owned);
    let mut run = Run {
        tool,
        name: text("workflowName").unwrap_or_default(),
        description: text("summary"),
        state: WorkflowState::Stopped,
        ..Run::default()
    };
    // `<session>/subagents/workflows/<run>` and `<session>/workflows/<run>.json`.
    let ended = dir.ancestors().nth(3).and_then(|session| {
        let file = format!("{}.json", dir.file_name()?.to_str()?);
        read_json(&session.join("workflows").join(file))
    });
    match &ended {
        // A resumed run writes over the record of the one it resumes.
        Some(ended) if ended.get("taskId") != result.get("taskId") => return None,
        Some(ended) => {
            run.finished(Some(ended));
            run.state = match ended.get("status").and_then(Value::as_str).and_then(task_outcome) {
                Some(DoneStatus::Completed) => WorkflowState::Done,
                Some(DoneStatus::Errored) => WorkflowState::Failed,
                _ => WorkflowState::Stopped,
            };
        }
        None => run.journal(&dir),
    }
    for agent in run.agents.values_mut().filter(|agent| !agent.state.ended()) {
        agent.state = WorkflowState::Stopped;
    }
    (!run.agents.is_empty()).then(|| run.card(true))
}

impl Run {
    /// A run cut off before its end only left its journal: which agents
    /// started, and which came back.
    fn journal(&mut self, dir: &Path) {
        for entry in TailReader::new(dir.join("journal.jsonl")).read_new() {
            let text = |key: &str| entry.get(key).and_then(Value::as_str).map(str::to_owned);
            let Some(id) = text("agentId").filter(|id| path_safe(id)) else { continue };
            match entry.get("type").and_then(Value::as_str) {
                Some("started") => {
                    let phase = text("phase").map(|title| {
                        let known = self.phases.iter().find(|(_, t)| **t == title).map(|(k, _)| *k);
                        known.unwrap_or_else(|| {
                            let next = self.phases.len() as u64;
                            self.phases.insert(next, title);
                            next
                        })
                    });
                    let agent = Agent {
                        id: Some(id),
                        label: text("label").unwrap_or_default(),
                        phase,
                        ..Agent::default()
                    };
                    self.agents.insert(self.agents.len() as u64, agent);
                }
                Some("result") => {
                    let mut agents = self.agents.values_mut();
                    if let Some(agent) = agents.find(|agent| agent.id.as_ref() == Some(&id)) {
                        agent.state = WorkflowState::Done;
                    }
                }
                _ => {}
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn agent(id: Option<&str>, state: &str, started: bool) -> Value {
        json!({ "type": "workflow_agent", "index": 1, "label": "read", "phaseIndex": 1,
            "phaseTitle": "Read", "agentId": id, "state": state,
            "startedAt": started.then_some(1) })
    }

    #[test]
    fn an_agent_s_state_is_read_from_what_the_cli_says() {
        use WorkflowState::*;
        for (state, started, want) in [
            ("start", false, Queued),
            ("start", true, Running),
            ("progress", true, Running),
            ("done", true, Done),
            ("failed", true, Failed),
            ("error", true, Failed),
            ("skipped", false, Stopped),
            ("something new", true, Running),
        ] {
            assert_eq!(agent_state(&agent(None, state, started)), want, "{state}");
        }
    }

    #[test]
    fn a_retried_agent_keeps_its_row_and_starts_a_transcript_of_its_own() {
        let dir = tempfile::tempdir().unwrap();
        let line = |text: &str| {
            json!({ "type": "user", "uuid": text, "message": { "role": "user", "content": text } })
                .to_string()
                + "\n"
        };
        std::fs::write(dir.path().join("agent-one.jsonl"), line("first")).unwrap();
        std::fs::write(dir.path().join("agent-two.jsonl"), line("second")).unwrap();
        let mut norm = Normalizer::new();
        let mut run = Run {
            tool: "t".into(),
            dir: Some(dir.path().into()),
            changed: true,
            ..Run::default()
        };
        let prompts = |events: &[AgentEvent]| -> Vec<(String, String)> {
            let tagged = events.iter().filter_map(|e| match e {
                AgentEvent::Subagent { parent_tool_use_id, event } => match event.as_ref() {
                    AgentEvent::UserMessage { text } => {
                        Some((parent_tool_use_id.clone(), text.clone()))
                    }
                    _ => None,
                },
                _ => None,
            });
            tagged.collect()
        };
        let now = Instant::now();
        run.progress(&[agent(Some("one"), "start", true)]);
        let first = run.read(&mut norm, now);
        assert_eq!(prompts(&first), [("t--one".to_owned(), "first".to_owned())]);
        run.progress(&[agent(Some("two"), "start", true)]);
        let second = run.read(&mut norm, now + Duration::from_secs(5));
        assert_eq!(prompts(&second), [("t--two".to_owned(), "second".to_owned())]);
        let ended = second.iter().any(|e| {
            matches!(e, AgentEvent::Subagent { parent_tool_use_id, event }
                if parent_tool_use_id == "t--one" && matches!(event.as_ref(), AgentEvent::Done { .. }))
        });
        assert!(ended, "the replaced transcript is closed: {second:?}");
        assert_eq!(run.agents.len(), 1);
    }

    fn said(events: &[AgentEvent], words: &str) -> bool {
        events.iter().any(|e| matches!(e, AgentEvent::Subagent { event, .. }
            if matches!(event.as_ref(), AgentEvent::UserMessage { text } if text == words)))
    }

    fn closed(events: &[AgentEvent]) -> bool {
        events.iter().any(|e| matches!(e, AgentEvent::Subagent { event, .. }
            if matches!(event.as_ref(), AgentEvent::Done { .. })))
    }

    fn state(events: &[AgentEvent]) -> Option<WorkflowState> {
        events.iter().rev().find_map(|e| match e {
            AgentEvent::ToolCall { call, .. } => call.workflow_run().map(|run| run.state),
            _ => None,
        })
    }

    #[test]
    fn words_written_just_after_a_run_ends_are_still_read() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("agent-one.jsonl");
        std::fs::write(&path, "").unwrap();
        let mut norm = Normalizer::new();
        let mut workflows = Workflows::default();
        let run = workflows.run("t");
        run.dir = Some(dir.path().into());
        run.progress(&[agent(Some("one"), "done", true)]);
        run.end(WorkflowState::Done);
        let now = Instant::now();
        let first = run.read(&mut norm, now);
        assert_eq!((state(&first), closed(&first)), (Some(WorkflowState::Done), false));
        let late = json!({ "type": "user", "message": { "content": "late" } });
        std::fs::write(&path, format!("{late}\n")).unwrap();
        let next = run.read(&mut norm, now + POLL);
        assert!(said(&next, "late") && !closed(&next));
        assert!(run.open());
        // The process going away meanwhile does not undo how it ended.
        let last = workflows.stop(&mut norm);
        assert_eq!((state(&last), closed(&last)), (None, true));
        assert!(!workflows.runs[0].open());
    }

    #[test]
    fn a_run_the_cli_no_longer_lists_waits_for_word_of_its_end() {
        let mut norm = Normalizer::new();
        let mut run = Run { unlisted: Some(Instant::now()), ..Run::default() };
        let now = Instant::now();
        run.read(&mut norm, now);
        assert_eq!(run.state, WorkflowState::Running);
        run.read(&mut norm, now + GRACE);
        assert_eq!(run.state, WorkflowState::Stopped);
    }

    #[test]
    fn a_launch_does_not_take_the_record_of_the_run_that_resumed_it() {
        let session = tempfile::tempdir().unwrap();
        let dir = session.path().join("subagents/workflows/wf_1");
        std::fs::create_dir_all(session.path().join("workflows")).unwrap();
        let ended = json!({ "taskId": "second", "status": "completed",
            "workflowProgress": [agent(None, "done", true)] });
        std::fs::write(session.path().join("workflows/wf_1.json"), ended.to_string()).unwrap();
        let launch = |task: &str| {
            json!({ "toolUseResult": { "taskType": WORKFLOW_TASK, "taskId": task, "transcriptDir": dir },
                "message": { "content": [{ "type": "tool_result", "tool_use_id": "t" }] } })
        };
        assert!(restore(&launch("first")).is_none());
        let second = restore(&launch("second")).unwrap();
        assert_eq!(state(&[second]), Some(WorkflowState::Done));
    }

    #[test]
    fn an_agent_id_that_is_no_file_name_is_not_read() {
        let mut run = Run::default();
        run.progress(&[agent(Some("../../secret"), "start", true)]);
        assert_eq!(run.agents[&1].id, None);
    }

    #[test]
    fn a_task_loses_the_note_it_is_framed_in() {
        let record = |text: &str| json!({ "type": "user", "message": { "content": text } });
        let framed = "[Workflow harness \u{2014} computed task] The text follows:\n  Read it.\n    Twice.";
        assert_eq!(prompt(&record(framed)).as_deref(), Some("Read it.\n  Twice."));
        assert_eq!(prompt(&record("As it is")).as_deref(), Some("As it is"));
    }
}
