use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use zeron_doc::{MessagePart, MessageRole, MessageStatus, SessionCommandPayload};
use zeron_proto::delegation::TeamBudget;
use zeron_proto::{
    Chat, CohortDisposition, CompletionWake, DelegatedInput, DelegatedStatus, DelegatedTask, DelegatedTaskView,
    DelegationBaseline, DelegationMode, DeliveryState, DoneStatus, HarnessId, Session, SessionStatus, WaitingKind,
    WaitingOn, WakeItem, WakeKind, WakeNotice, delegation,
};

use crate::doc_host::DocHost;
use crate::sessions::SessionsEngine;
use crate::workspace_host::WorkspaceHost;

const RESULT_LIMIT: usize = 12_000;
const KEEP_SETTLED: chrono::Duration = chrono::Duration::days(3);
const KEEP_PER_PARENT: usize = 100;
const HOLDS_MACHINE: chrono::Duration = chrono::Duration::minutes(30);
const QUESTION_RETRY: Duration = Duration::from_millis(500);

#[derive(Debug, Clone, Copy)]
pub struct Timing {
    pub coalesce: Duration,
    pub question_grace: Duration,
    pub tick: Duration,
    pub reply_local: Duration,
    pub reply_remote: Duration,
}

impl Default for Timing {
    fn default() -> Self {
        Self {
            coalesce: Duration::from_millis(800),
            question_grace: Duration::from_secs(5),
            tick: Duration::from_secs(5),
            reply_local: Duration::from_secs(5),
            reply_remote: Duration::from_secs(120),
        }
    }
}

#[derive(Debug, Clone)]
pub struct NewTask {
    pub parent_chat_id: String,
    pub parent_turn_id: String,
    pub child_chat_id: String,
    pub target_device_id: String,
    pub message_id: String,
    pub harness: HarnessId,
    pub model: Option<String>,
    pub title: String,
    pub mode: DelegationMode,
    pub completion_wake: CompletionWake,
    pub baseline: DelegationBaseline,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct State {
    tasks: Vec<DelegatedTask>,
    // While a correction is being sent, only its predecessor is supervised.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    corrections: Vec<DelegatedTask>,
    stopped: Vec<(String, String)>,
    teams: HashMap<String, Team>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Team {
    turn: String,
    budget: TeamBudget,
    deadline: DateTime<Utc>,
    // Child -> immediate parent. Settling a task doesn't buy another launch.
    members: HashMap<String, String>,
}

impl State {
    fn open(&self, parent: &str, child: &str) -> bool {
        self.tasks
            .iter()
            .any(|t| t.parent_chat_id == parent && t.child_chat_id == child && t.is_open())
    }

    fn lead_team(&self, lead: &str) -> Option<&Team> {
        self.teams.iter().find_map(|(root, team)| {
            (team.members.get(lead) == Some(root) && team.deadline > Utc::now() && self.open(root, lead))
                .then_some(team)
        })
    }

    fn current_team(&self, root: &str, turn: &str) -> Option<&Team> {
        self.teams.get(root).filter(|team| {
            // A wake resumes the same work. Only a fresh request after the
            // last lead settles can start a different team.
            team.turn == turn
                || self.tasks.iter().any(|t| {
                    t.parent_chat_id == root
                        && team.members.contains_key(&t.child_chat_id)
                        && (t.holds_parent() || t.delivery_message_id.as_deref() == Some(turn))
                })
        })
    }
}

#[derive(Clone)]
pub struct Delegations {
    inner: Arc<Store>,
}

struct Store {
    path: PathBuf,
    state: Mutex<State>,
    changed: tokio::sync::watch::Sender<u64>,
    timing: Mutex<Timing>,
    finalizing: Mutex<HashSet<String>>,
    waking: Mutex<HashSet<String>>,
    backoff: Mutex<HashMap<String, (u32, tokio::time::Instant)>>,
    asked: Mutex<HashMap<String, tokio::time::Instant>>,
    last_live: Mutex<HashMap<String, DateTime<Utc>>>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Delegations {
    pub fn open(store_root: &Path) -> Self {
        let path = store_root.join("delegated-tasks.json");
        let mut state: State = std::fs::read(&path)
            .ok()
            .and_then(|bytes| match serde_json::from_slice(&bytes) {
                Ok(state) => Some(state),
                Err(error) => {
                    tracing::error!(%error, "delegated tasks couldn't be read; starting over");
                    None
                }
            })
            .unwrap_or_default();
        for task in &mut state.tasks {
            // A crash between dispatch and acknowledgement leaves the result in
            // flight. Reconcile its persisted id against the transcript before retrying.
            if task.delivery_state == DeliveryState::Delivered {
                task.delivery_state = DeliveryState::Pending;
            }
            if task.is_open() {
                task.mode = DelegationMode::Async;
            }
        }
        for correction in &mut state.corrections {
            correction.mode = DelegationMode::Async;
        }
        Self {
            inner: Arc::new(Store {
                path,
                state: Mutex::new(state),
                changed: tokio::sync::watch::channel(0).0,
                timing: Mutex::new(Timing::default()),
                finalizing: Mutex::default(),
                waking: Mutex::default(),
                backoff: Mutex::default(),
                asked: Mutex::default(),
                last_live: Mutex::default(),
            }),
        }
    }

    #[doc(hidden)]
    pub fn set_timing(&self, timing: Timing) {
        *lock(&self.inner.timing) = timing;
        self.inner.changed.send_modify(|n| *n += 1);
    }

    fn timing(&self) -> Timing {
        *lock(&self.inner.timing)
    }

    fn update<T>(&self, change: impl FnOnce(&mut State) -> T) -> T {
        let out = {
            let mut state = lock(&self.inner.state);
            let out = change(&mut state);
            prune(&mut state);
            let written = serde_json::to_vec(&*state)
                .map_err(std::io::Error::other)
                .and_then(|bytes| {
                    let tmp = self.inner.path.with_extension("json.tmp");
                    std::fs::write(&tmp, bytes)?;
                    std::fs::rename(&tmp, &self.inner.path)
                });
            if let Err(error) = written {
                tracing::error!(%error, "delegated tasks weren't saved");
            }
            out
        };
        self.inner.changed.send_modify(|n| *n += 1);
        out
    }

    fn update_task<T>(&self, task_id: &str, change: impl FnOnce(&mut DelegatedTask) -> T) -> Option<T> {
        self.update(|state| {
            let task = state.tasks.iter_mut().find(|t| t.task_id == task_id)?;
            task.updated_at = Utc::now();
            Some(change(task))
        })
    }

    pub(crate) fn check_ordinary_launch(&self, host: &DocHost, root: &str) -> Result<(), String> {
        if lock(&self.inner.state).teams.contains_key(root) {
            let turn = current_turn(host, root);
            if lock(&self.inner.state).current_team(root, &turn).is_some() {
                return Err("Use the existing team budget for each lead".into());
            }
        }
        Ok(())
    }

    pub(crate) fn check_send(&self, origin: &str, target: &str, message: Option<&str>) -> Result<(), String> {
        let state = lock(&self.inner.state);
        for (root, team) in &state.teams {
            if !team.members.contains_key(origin) && !team.members.contains_key(target) {
                continue;
            }
            if team.members.get(target).is_none_or(|p| p != origin)
                || team.deadline <= Utc::now()
                || (origin != root && !state.open(root, origin))
                // A correction is authorized before it replaces the supervised task.
                || !state.tasks.iter().chain(&state.corrections).any(|t| {
                    t.parent_chat_id == origin
                        && t.child_chat_id == target
                        && t.is_open()
                        && Some(t.message_id.as_str()) == message
                })
            {
                return Err("Team messages require an active task from the immediate parent".into());
            }
        }
        Ok(())
    }

    pub(crate) fn is_lead(&self, chat: &str) -> bool {
        lock(&self.inner.state).lead_team(chat).is_some()
    }

    // Reserve before creating the workspace row. Concurrent batches and leads
    // all contend on the same persisted root budget, including across restarts.
    pub(crate) fn reserve(
        &self,
        root: &str,
        turn: &str,
        parent: &str,
        child: &str,
        budget: Option<TeamBudget>,
    ) -> Result<(), String> {
        let nested = parent != root;
        self.update(|state| {
            let now = Utc::now();
            if state.stopped.contains(&(root.to_owned(), turn.to_owned())) {
                return Err("This turn was stopped".into());
            }
            if nested {
                if budget.is_some() || !state.open(root, parent) {
                    return Err("Only an active team lead can delegate one more level".into());
                }
            } else {
                let budget = budget.ok_or("Only a root chat can set the team budget")?;
                budget.validate()?;
                if let Some(team) = state.current_team(root, turn) {
                    if team.budget != budget {
                        return Err("The shared team budget cannot be changed".into());
                    }
                } else {
                    if state
                        .tasks
                        .iter()
                        .any(|task| task.parent_chat_id == root && task.holds_parent())
                    {
                        return Err("Finish existing delegations before starting a team".into());
                    }
                    state.teams.insert(
                        root.to_owned(),
                        Team {
                            turn: turn.to_owned(),
                            budget,
                            deadline: now + chrono::Duration::seconds(i64::from(budget.runtime_secs)),
                            members: HashMap::new(),
                        },
                    );
                }
            }
            let team = state
                .teams
                .get_mut(root)
                .ok_or("Delegation stops at one level by default")?;
            if nested && team.members.get(parent).is_none_or(|p| p != root) {
                return Err("Only a team lead can delegate one more level".into());
            }
            if team.deadline <= now {
                return Err("The team runtime limit was reached".into());
            }
            if team.members.len() >= usize::from(team.budget.max_agents) {
                return Err(format!(
                    "The team limit of {} agents was reached",
                    team.budget.max_agents
                ));
            }
            if team.members.contains_key(child) {
                return Err("That team chat has already been reserved".into());
            }
            team.members.insert(child.to_owned(), parent.to_owned());
            Ok(())
        })
    }

    pub fn register(&self, new: NewTask) -> Result<DelegatedTask, String> {
        self.register_before_send(new, false)
    }

    pub(crate) fn register_before_send(&self, new: NewTask, defer: bool) -> Result<DelegatedTask, String> {
        self.register_from(new, false, defer)
    }

    pub(crate) fn register_from(&self, new: NewTask, nested: bool, defer: bool) -> Result<DelegatedTask, String> {
        self.update(|state| {
            let turn = (new.parent_chat_id.clone(), new.parent_turn_id.clone());
            if state.stopped.contains(&turn) {
                return Err("This turn was stopped: it starts no more work".to_owned());
            }
            let now = Utc::now();
            let team = if nested {
                Some(
                    state
                        .lead_team(&new.parent_chat_id)
                        .ok_or("This chat is not an active team lead")?,
                )
            } else {
                let current = state.current_team(&new.parent_chat_id, &new.parent_turn_id);
                current.or_else(|| {
                    state
                        .teams
                        .get(&new.parent_chat_id)
                        .filter(|team| team.members.contains_key(&new.child_chat_id))
                })
            };
            if let Some(team) = team
                && (team.deadline <= now || team.members.get(&new.child_chat_id) != Some(&new.parent_chat_id))
            {
                return Err("That launch is outside the team budget".into());
            }
            let task = DelegatedTask {
                task_id: uuid::Uuid::new_v4().to_string(),
                parent_chat_id: new.parent_chat_id,
                parent_turn_id: new.parent_turn_id,
                child_chat_id: new.child_chat_id,
                target_device_id: new.target_device_id,
                message_id: new.message_id,
                harness: new.harness,
                model: new.model,
                title: new.title,
                mode: new.mode,
                status: DelegatedStatus::Queued,
                completion_wake: new.completion_wake,
                delivery_state: DeliveryState::Pending,
                delivery_message_id: None,
                baseline: new.baseline,
                saw_active: false,
                created_at: now,
                updated_at: now,
                settled_at: None,
                result: None,
                input: None,
            };
            let same_child = |t: &DelegatedTask| {
                t.parent_chat_id == task.parent_chat_id && t.child_chat_id == task.child_chat_id
            };
            if state.corrections.iter().any(same_child) {
                return Err("A correction is already being sent to this child".into());
            }
            if defer && state.tasks.iter().any(|t| same_child(t) && t.holds_parent()) {
                state.corrections.push(task.clone());
            } else {
                Self::activate(state, task.clone());
            }
            Ok(task)
        })
    }

    fn activate(state: &mut State, task: DelegatedTask) {
        let now = Utc::now();
        for old in state.tasks.iter_mut().filter(|t| {
            t.parent_chat_id == task.parent_chat_id && t.child_chat_id == task.child_chat_id && t.holds_parent()
        }) {
            old.delivery_state = DeliveryState::Disposed;
            old.updated_at = now;
            if !old.status.is_settled() {
                old.status = DelegatedStatus::Cancelled;
                old.settled_at = Some(now);
            }
        }
        state.tasks.push(task);
    }

    pub(crate) fn confirm(&self, parent: &str, task_id: &str) -> bool {
        self.update(|state| {
            let matches = |t: &DelegatedTask| t.parent_chat_id == parent && t.task_id == task_id;
            let Some(i) = state.corrections.iter().position(matches) else {
                return state.tasks.iter().any(matches);
            };
            let task = state.corrections.remove(i);
            Self::activate(state, task);
            true
        })
    }

    pub fn of_parent(&self, parent: &str) -> Vec<DelegatedTask> {
        lock(&self.inner.state)
            .tasks
            .iter()
            .filter(|t| t.parent_chat_id == parent)
            .cloned()
            .collect()
    }

    pub fn views(&self, parent: &str, sessions: &[Session]) -> Vec<DelegatedTaskView> {
        let now = Utc::now();
        let state = lock(&self.inner.state);
        let stopped = &state.stopped;
        let leads: HashSet<_> = state
            .tasks
            .iter()
            .filter(|t| t.parent_chat_id == parent)
            .map(|t| t.child_chat_id.as_str())
            .collect();
        state
            .tasks
            .iter()
            .filter(|t| t.parent_chat_id == parent || leads.contains(t.parent_chat_id.as_str()))
            .cloned()
            .map(|task| DelegatedTaskView {
                cohort: if stopped.contains(&(task.parent_chat_id.clone(), task.parent_turn_id.clone())) {
                    CohortDisposition::Stopped
                } else {
                    CohortDisposition::Open
                },
                unreachable: task.is_open()
                    && task.status != DelegatedStatus::Queued
                    && row_of(sessions, &task)
                        .is_none_or(|row| zeron_proto::view::session_stale(row, now)),
                task,
            })
            .collect()
    }

    fn owned(&self, parent: &str, task_id: &str) -> Option<DelegatedTask> {
        self.of_parent(parent).into_iter().find(|t| t.task_id == task_id)
    }

    pub fn cancel(&self, parent: &str, task_id: &str) -> Option<DelegatedTask> {
        self.update(|state| {
            let task = state.tasks.iter_mut().find(|t| t.parent_chat_id == parent && t.task_id == task_id)?;
            if task.holds_parent() {
                // Cancelling the active task also revokes its pending replacement.
                state.corrections.retain(|t| t.parent_chat_id != parent || t.child_chat_id != task.child_chat_id);
            }
            task.updated_at = Utc::now();
            let before = task.clone();
            if !task.status.is_settled() {
                task.status = DelegatedStatus::Cancelled;
                task.settled_at = Some(Utc::now());
            }
            task.delivery_state = DeliveryState::Acknowledged;
            Some(before)
        })
    }

    pub fn discard(&self, parent: &str, task_id: &str) -> bool {
        self.update(|state| {
            let keep = |t: &DelegatedTask| t.parent_chat_id != parent || t.task_id != task_id;
            let before = state.tasks.len() + state.corrections.len();
            state.corrections.retain(keep);
            state.tasks.retain(keep);
            state.tasks.len() + state.corrections.len() != before
        })
    }

    pub fn retry_delivery(&self, parent: &str, task_id: &str) -> bool {
        if !self.owned(parent, task_id).is_some_and(|task| {
            task.status.is_settled() && task.delivery_state == DeliveryState::Pending
        }) {
            return false;
        }
        if let Some((_, due)) = lock(&self.inner.backoff).get_mut(parent) {
            *due = tokio::time::Instant::now();
        }
        self.inner.changed.send_modify(|n| *n += 1);
        true
    }

    pub fn make_async(&self, parent: &str, task_id: &str) -> bool {
        self.owned(parent, task_id).is_some()
            && self
                .update_task(task_id, |task| task.mode = DelegationMode::Async)
                .is_some()
    }

    pub fn acknowledge(&self, parent: &str, task_id: &str, status: Option<DelegatedStatus>) -> bool {
        self.owned(parent, task_id).is_some()
            && self
                .update_task(task_id, |task| {
                    if !task.status.is_settled() {
                        task.status = status.filter(|s| s.is_settled()).unwrap_or(DelegatedStatus::Completed);
                        task.settled_at = Some(Utc::now());
                    }
                    if task.delivery_state == DeliveryState::Pending {
                        task.delivery_state = DeliveryState::Acknowledged;
                    }
                })
                .is_some()
    }

    pub fn stop_parent(&self, parent: &str, current_turn: Option<&str>) -> Vec<DelegatedTask> {
        let held = current_turn.is_some()
            || lock(&self.inner.state)
                .tasks
                .iter()
                .any(|t| t.parent_chat_id == parent && t.holds_parent());
        if !held {
            return Vec::new();
        }
        self.update(|state| {
            let now = Utc::now();
            let mut turns: HashSet<String> = current_turn.map(str::to_owned).into_iter().collect();
            let mut open = Vec::new();
            for task in state
                .tasks
                .iter_mut()
                .filter(|t| t.parent_chat_id == parent && t.holds_parent())
            {
                turns.insert(task.parent_turn_id.clone());
                if task.is_open() {
                    open.push(task.clone());
                    task.status = DelegatedStatus::Cancelled;
                    task.settled_at = Some(now);
                }
                task.delivery_state = DeliveryState::Disposed;
                task.updated_at = now;
            }
            state.corrections.retain(|t| t.parent_chat_id != parent);
            for turn in turns {
                let key = (parent.to_owned(), turn);
                if !state.stopped.contains(&key) {
                    state.stopped.push(key);
                }
            }
            open
        })
    }

    pub(crate) fn wake_pending(&self, parent: &str, message: &str) -> bool {
        lock(&self.inner.state).tasks.iter().any(|t| {
            t.parent_chat_id == parent
                && t.holds_parent()
                && (t.delivery_message_id.as_deref() == Some(message)
                    || t.input.as_ref().and_then(|i| i.message_id.as_deref()) == Some(message))
        })
    }

    pub fn waiting_on(&self, parent: &str) -> Option<Vec<WaitingOn>> {
        let state = lock(&self.inner.state);
        let mut held = state
            .tasks
            .iter()
            .filter(|t| t.parent_chat_id == parent && t.holds_parent())
            .peekable();
        held.peek()?;
        Some(
            held.filter(|t| t.is_open())
                .map(|t| WaitingOn {
                    id: t.task_id.clone(),
                    kind: WaitingKind::SubagentChat,
                    label: t.title.clone(),
                    child_chat_id: Some(t.child_chat_id.clone()),
                    device_id: Some(t.target_device_id.clone()),
                    harness: Some(t.harness),
                    started_at: Some(t.created_at),
                })
                .collect(),
        )
    }

    fn parents(&self) -> HashSet<String> {
        lock(&self.inner.state)
            .tasks
            .iter()
            .filter(|t| t.holds_parent())
            .map(|t| t.parent_chat_id.clone())
            .collect()
    }

    fn held(&self) -> Vec<DelegatedTask> {
        lock(&self.inner.state)
            .tasks
            .iter()
            .filter(|t| t.holds_parent())
            .cloned()
            .collect()
    }

    pub fn parents_expecting(&self, now: DateTime<Utc>) -> usize {
        let last_live = lock(&self.inner.last_live);
        lock(&self.inner.state)
            .tasks
            .iter()
            .filter(|t| {
                let fresh_at = last_live
                    .get(&t.task_id)
                    .copied()
                    .map_or(t.updated_at, |seen| t.updated_at.max(seen));
                t.holds_parent() && now - fresh_at < HOLDS_MACHINE
            })
            .map(|t| t.parent_chat_id.as_str())
            .collect::<HashSet<_>>()
            .len()
    }
}

fn prune(state: &mut State) {
    let cutoff = Utc::now() - KEEP_SETTLED;
    state.teams.retain(|root, team| {
        team.deadline > cutoff || state.tasks.iter().any(|t| t.parent_chat_id == *root && t.holds_parent())
    });
    state.tasks.retain(|t| t.holds_parent() || t.updated_at > cutoff);
    let mut kept: HashMap<String, usize> = HashMap::new();
    let mut keep: Vec<bool> = state
        .tasks
        .iter()
        .rev()
        .map(|t| {
            let n = kept.entry(t.parent_chat_id.clone()).or_default();
            *n += 1;
            t.holds_parent() || *n <= KEEP_PER_PARENT
        })
        .collect();
    keep.reverse();
    let mut keep = keep.into_iter();
    state.tasks.retain(|_| keep.next().unwrap_or(true));
    let len = state.stopped.len();
    if len > 500 {
        state.stopped.drain(..len - 500);
    }
}

fn row_of<'a>(sessions: &'a [Session], task: &DelegatedTask) -> Option<&'a Session> {
    sessions
        .iter()
        .find(|s| s.chat_id == task.child_chat_id && s.device_id == task.target_device_id)
}

pub fn baseline_of(sessions: &[Session], chat: &Chat) -> DelegationBaseline {
    sessions
        .iter()
        .find(|s| s.chat_id == chat.id && s.device_id == chat.device_id)
        .map(|s| DelegationBaseline {
            last_completed_turn: s.last_completed_turn.clone(),
            last_outcome_at: s.last_turn_outcome.map(|o| o.finished_at),
        })
        .unwrap_or_default()
}

fn evidence(task: &DelegatedTask, row: Option<&Session>, now: DateTime<Utc>) -> Option<DelegatedStatus> {
    let row = row?;
    if zeron_proto::view::session_stale(row, now) {
        return None;
    }
    let outcome = row
        .last_turn_outcome
        .filter(|o| task.baseline.last_outcome_at != Some(o.finished_at));
    match row.status {
        SessionStatus::Working => Some(DelegatedStatus::Running),
        SessionStatus::AwaitingInput => Some(DelegatedStatus::AwaitingInput),
        SessionStatus::Errored => (outcome.is_some() || task.saw_active).then_some(DelegatedStatus::Failed),
        SessionStatus::Idle if row.waiting.is_some() => zeron_proto::view::waiting(Some(row), now)
            .is_some()
            .then_some(DelegatedStatus::Running),
        SessionStatus::Idle => {
            if row.last_completed_turn.is_some() && row.last_completed_turn != task.baseline.last_completed_turn {
                return Some(DelegatedStatus::Completed);
            }
            let outcome = outcome?;
            match outcome.status {
                DoneStatus::Interrupted if outcome.resumes => None,
                DoneStatus::Interrupted => Some(DelegatedStatus::Cancelled),
                DoneStatus::Errored => Some(DelegatedStatus::Failed),
                DoneStatus::Completed => None,
            }
        }
    }
}

#[derive(Clone)]
pub(crate) struct Supervisor {
    pub(crate) tasks: Delegations,
    pub(crate) sessions: SessionsEngine,
    pub(crate) doc_host: DocHost,
    pub(crate) workspace: WorkspaceHost,
}

impl Supervisor {
    pub(crate) fn spawn(self) {
        // Recover a crash between queueing a correction and confirming it.
        let corrections = lock(&self.tasks.inner.state).corrections.clone();
        for task in corrections {
            let sent = self.doc_host.open(&task.child_chat_id).is_ok_and(|handle| {
                let doc = handle.doc();
                doc.read_entries_shared().is_ok_and(|entries| entries.iter().any(|e| e.id == task.message_id))
                    || doc.read_commands().is_ok_and(|commands| commands.iter().any(|c| {
                        matches!(c.status, zeron_doc::SessionCommandStatus::Pending | zeron_doc::SessionCommandStatus::Applied)
                            && matches!(&c.payload,
                                SessionCommandPayload::Run { message_id, .. }
                                | SessionCommandPayload::Steer { message_id: Some(message_id), .. }
                                if message_id == &task.message_id)
                    }))
            });
            if sent {
                self.tasks.confirm(&task.parent_chat_id, &task.task_id);
            } else {
                self.tasks.discard(&task.parent_chat_id, &task.task_id);
            }
        }
        let host = self.doc_host.clone();
        host.spawn_worker(self.run());
    }

    async fn run(self) {
        let mut rows = self.workspace.merged_sessions_watch(self.sessions.watch_sessions());
        let mut chats = self.workspace.watch_chats();
        let mut changed = self.tasks.inner.changed.subscribe();
        let mut wake = zeron_sync::wake::subscribe();
        let mut known: HashSet<String> = HashSet::new();
        loop {
            let sessions = rows.borrow_and_update().clone();
            let chat_rows = chats.borrow_and_update().clone();
            changed.borrow_and_update();
            let next = self.look(&sessions, &chat_rows).await;
            let parents = self.tasks.parents();
            for parent in known.union(&parents) {
                self.sessions.refresh_delegated(parent);
            }
            known = parents;
            let beat_in = self
                .sessions
                .heartbeat_and_next_in(known.iter().map(String::as_str));
            let wake_in = match (next, beat_in) {
                (Some(a), Some(b)) => Some(a.min(b)),
                (a, b) => a.or(b),
            };
            let tick = async {
                match wake_in {
                    None => std::future::pending().await,
                    Some(delay) => tokio::time::sleep(delay).await,
                }
            };
            tokio::select! {
                changed = rows.changed() => if changed.is_err() { return },
                changed = chats.changed() => if changed.is_err() { return },
                changed = changed.changed() => if changed.is_err() { return },
                _ = wake.recv(), if !known.is_empty() => {}
                () = tick => {}
            }
        }
    }

    async fn look(&self, sessions: &[Session], chats: &[Chat]) -> Option<Duration> {
        let now = Utc::now();
        let mut next: Option<Duration> = None;
        for parent in self.tasks.parents() {
            let archived = chats.iter().find(|c| c.id == parent).is_some_and(|c| c.archived);
            if archived || self.workspace.chat_deleted(&parent) {
                self.stop(&parent, None);
            }
        }
        // The supervisor can sleep indefinitely on a quiet chat. Arm it for
        // the nearest deadline even when no session row is changing.
        for task in self.tasks.held().into_iter().filter(DelegatedTask::is_open) {
            let deadline = lock(&self.tasks.inner.state)
                .teams
                .get(&task.parent_chat_id)
                .filter(|team| team.members.contains_key(&task.child_chat_id))
                .map(|team| team.deadline);
            if let Some(deadline) = deadline {
                if deadline <= now {
                    self.settle(
                        &task.task_id,
                        DelegatedStatus::Cancelled,
                        Some("Team runtime limit reached.".into()),
                    );
                    interrupt(&self.doc_host, &self.sessions, &task.child_chat_id);
                    continue;
                }
                let left = (deadline - now).to_std().unwrap_or_default();
                next = Some(next.map_or(left, |delay| delay.min(left)));
            }
            let child = chats.iter().find(|c| c.id == task.child_chat_id);
            let gone = match child {
                Some(child) if child.archived => Some("The person archived this chat."),
                None if self.workspace.chat_deleted(&task.child_chat_id) => Some("This chat was deleted."),
                _ => None,
            };
            if let Some(why) = gone {
                self.settle(&task.task_id, DelegatedStatus::Cancelled, Some(why.to_owned()));
                continue;
            }
            let device = child
                .map(|c| c.device_id.clone())
                .filter(|device| *device != task.target_device_id);
            if let Some(device) = device {
                self.tasks.update_task(&task.task_id, |task| task.target_device_id = device);
                continue;
            }
            let Some(status) = evidence(&task, row_of(sessions, &task), now) else {
                continue;
            };
            if status.is_settled() {
                if status != DelegatedStatus::Completed && deadline.is_some() {
                    self.stop(&task.child_chat_id, None);
                }
                self.finalize(task, status);
                continue;
            }
            lock(&self.tasks.inner.last_live).insert(task.task_id.clone(), now);
            if status != task.status || (!task.saw_active && status == DelegatedStatus::Running) {
                self.tasks.update_task(&task.task_id, |task| {
                    if !task.is_open() {
                        return;
                    }
                    task.status = status;
                    task.saw_active = true;
                    if status != DelegatedStatus::AwaitingInput {
                        task.input = None;
                    }
                });
                if status != DelegatedStatus::AwaitingInput {
                    lock(&self.tasks.inner.asked).remove(&task.task_id);
                }
            }
            if status == DelegatedStatus::AwaitingInput && !self.note_question(&task) {
                next = Some(next.map_or(QUESTION_RETRY, |delay| delay.min(QUESTION_RETRY)));
            }
        }
        let open_ids: HashSet<String> = self
            .tasks
            .held()
            .into_iter()
            .filter(DelegatedTask::is_open)
            .map(|t| t.task_id)
            .collect();
        lock(&self.tasks.inner.last_live).retain(|id, _| open_ids.contains(id));
        for parent in self.tasks.parents() {
            if let Some(due) = self.wake(&parent) {
                next = Some(next.map_or(due, |n| n.min(due)));
            }
        }
        next
    }

    fn stop(&self, parent: &str, current_turn: Option<&str>) {
        for task in self.tasks.stop_parent(parent, current_turn) {
            interrupt(&self.doc_host, &self.sessions, &task.child_chat_id);
        }
    }

    fn settle(&self, task_id: &str, status: DelegatedStatus, result: Option<String>) {
        lock(&self.tasks.inner.asked).remove(task_id);
        self.tasks.update_task(task_id, |task| {
            if task.status.is_settled() {
                return;
            }
            task.status = status;
            task.settled_at = Some(Utc::now());
            task.result = result;
            task.input = None;
        });
    }

    fn finalize(&self, task: DelegatedTask, status: DelegatedStatus) {
        if !lock(&self.tasks.inner.finalizing).insert(task.task_id.clone()) {
            return;
        }
        let this = self.clone();
        self.doc_host.spawn_worker(async move {
            let local = task.target_device_id == this.doc_host.device_id();
            let timing = this.tasks.timing();
            let limit = if local { timing.reply_local } else { timing.reply_remote };
            let deadline = tokio::time::Instant::now() + limit;
            let mut pause = Duration::from_millis(50);
            let reply = loop {
                let read = read_reply(&this.doc_host, &task);
                match read {
                    Reply::Said(text) => break Some(text),
                    Reply::Nothing if status != DelegatedStatus::Completed => break None,
                    _ if tokio::time::Instant::now() + pause >= deadline => {
                        if matches!(read, Reply::NotSent) && local {
                            this.rebase(&task);
                            lock(&this.tasks.inner.finalizing).remove(&task.task_id);
                            return;
                        }
                        break None;
                    }
                    _ => {}
                }
                tokio::time::sleep(pause).await;
                pause = (pause * 2).min(Duration::from_secs(15));
            };
            this.settle(&task.task_id, status, reply);
            lock(&this.tasks.inner.finalizing).remove(&task.task_id);
        });
    }

    fn rebase(&self, task: &DelegatedTask) {
        let sessions = self.workspace.merged_sessions(&self.sessions.watch_sessions());
        let baseline = row_of(&sessions, task).map(|s| DelegationBaseline {
            last_completed_turn: s.last_completed_turn.clone(),
            last_outcome_at: s.last_turn_outcome.map(|o| o.finished_at),
        });
        if let Some(baseline) = baseline {
            self.tasks.update_task(&task.task_id, |task| {
                task.baseline = baseline;
                task.saw_active = false;
            });
        }
    }

    fn note_question(&self, task: &DelegatedTask) -> bool {
        let open = open_question(&self.doc_host, &task.child_chat_id);
        let observed = open.is_some();
        let Some((request_id, _)) = open.filter(|(_, questions)| !zeron_proto::is_approval(questions)) else {
            // Answering one question can leave the child awaiting an approval.
            if task.input.is_some() {
                lock(&self.tasks.inner.asked).remove(&task.task_id);
                self.tasks.update_task(&task.task_id, |task| task.input = None);
            }
            return observed;
        };
        if task.input.as_ref().is_some_and(|input| input.request_id == request_id) {
            return true;
        }
        lock(&self.tasks.inner.asked).insert(task.task_id.clone(), tokio::time::Instant::now());
        self.tasks.update_task(&task.task_id, |task| {
            task.input = Some(DelegatedInput {
                request_id,
                message_id: None,
            });
        });
        true
    }

    fn wake(&self, parent: &str) -> Option<Duration> {
        if self.sessions.turn_in_flight(parent) || lock(&self.tasks.inner.waking).contains(parent) {
            return None;
        }
        let now = tokio::time::Instant::now();
        if let Some((_, at)) = lock(&self.tasks.inner.backoff).get(parent)
            && *at > now
        {
            return Some(*at - now);
        }
        let timing = self.tasks.timing();
        let held: Vec<DelegatedTask> = self
            .tasks
            .held()
            .into_iter()
            .filter(|t| t.parent_chat_id == parent)
            .collect();
        let open_turns: HashSet<&str> = held
            .iter()
            .filter(|t| t.is_open())
            .map(|t| t.parent_turn_id.as_str())
            .collect();
        let mut results: Vec<DelegatedTask> = held
            .iter()
            .filter(|t| t.status.is_settled() && t.delivery_state == DeliveryState::Pending)
            .filter(|t| {
                t.completion_wake == CompletionWake::Always || !open_turns.contains(t.parent_turn_id.as_str())
            })
            .cloned()
            .collect();
        if !results.is_empty() {
            let latest = results.iter().map(|t| t.settled_at.unwrap_or(t.updated_at)).max();
            let since = latest.map_or(timing.coalesce, |at| (Utc::now() - at).to_std().unwrap_or_default());
            if since < timing.coalesce {
                return Some(timing.coalesce - since);
            }
            // Dispatch can fail after the message was written. Reconcile before
            // adding newly settled tasks to the retry, including after a restart.
            if results.iter().any(|t| t.delivery_message_id.is_some()) {
                let Some(entries) = self.doc_host.open(parent).ok()
                    .and_then(|handle| handle.doc().read_entries_shared().ok())
                else {
                    return Some(timing.tick);
                };
                results.retain(|task| {
                    let seen = task.delivery_message_id.as_ref()
                        .is_some_and(|id| entries.iter().any(|entry| &entry.id == id));
                    if seen {
                        self.tasks.acknowledge(parent, &task.task_id, None);
                    }
                    !seen
                });
            }
            if !results.is_empty() {
                self.deliver(parent, WakeKind::Results, results, held);
            }
            return None;
        }
        let mut due: Option<Duration> = None;
        let asked = lock(&self.tasks.inner.asked).clone();
        let questions: Vec<DelegatedTask> = held
            .iter()
            .filter(|t| t.is_open() && t.input.as_ref().is_some_and(|i| i.message_id.is_none()))
            .filter(|t| match asked.get(&t.task_id) {
                Some(at) if now.duration_since(*at) < timing.question_grace => {
                    let left = timing.question_grace - now.duration_since(*at);
                    due = Some(due.map_or(left, |d| d.min(left)));
                    false
                }
                _ => true,
            })
            .cloned()
            .collect();
        if !questions.is_empty() {
            self.deliver(parent, WakeKind::Question, questions, held);
            // A request may have changed between observing the row and reading its transcript.
            return Some(QUESTION_RETRY);
        }
        due
    }

    fn deliver(&self, parent: &str, kind: WakeKind, mut tasks: Vec<DelegatedTask>, held: Vec<DelegatedTask>) {
        let questions = (kind == WakeKind::Question).then(|| questions_body(&self.doc_host, &mut tasks));
        if tasks.is_empty() {
            return;
        }
        lock(&self.tasks.inner.waking).insert(parent.to_owned());
        let message_id = tasks.iter().find_map(|task| task.delivery_message_id.clone())
            .unwrap_or_else(|| format!("delegated-{}", uuid::Uuid::new_v4()));
        let told: HashSet<&str> = tasks.iter().map(|t| t.task_id.as_str()).collect();
        let open: Vec<&DelegatedTask> = held
            .iter()
            .filter(|t| t.is_open() && (kind == WakeKind::Question || !told.contains(t.task_id.as_str())))
            .collect();
        let notice = WakeNotice {
            kind,
            tasks: tasks.iter().map(wake_item).collect(),
            open: open.len(),
        };
        let body = questions.unwrap_or_else(|| results_body(&tasks, &open));
        let text = delegation::wake_message(&notice, &body);
        // Save the whole batch together so a restart never sees a partial claim.
        let claimed = self.tasks.update(|state| {
            let batch = state.tasks.iter_mut().filter(|t| told.contains(t.task_id.as_str())).collect::<Vec<_>>();
            if batch.len() != tasks.len() || batch.iter().any(|t| !t.holds_parent() || t.delivery_state != DeliveryState::Pending) {
                return false;
            }
            for task in batch {
                task.updated_at = Utc::now();
                match kind {
                    WakeKind::Results => {
                        task.delivery_state = DeliveryState::Delivered;
                        task.delivery_message_id = Some(message_id.clone());
                    }
                    WakeKind::Question => {
                        if let Some(input) = task.input.as_mut() {
                            input.message_id = Some(message_id.clone());
                        }
                    }
                }
            }
            true
        });
        if !claimed {
            lock(&self.tasks.inner.waking).remove(parent);
            return;
        }
        let this = self.clone();
        let parent = parent.to_owned();
        self.doc_host.spawn_worker(async move {
            let sent = this.doc_host.deliver_wake(&parent, &message_id, &text).await;
            let sent = match sent {
                Ok(true) => true,
                Ok(false) => {
                    let mut backoff = lock(&this.tasks.inner.backoff);
                    let tries = backoff.get(&parent).map_or(0, |(tries, _)| *tries);
                    let next = tokio::time::Instant::now() + this.tasks.timing().tick;
                    backoff.insert(parent.clone(), (tries, next));
                    false
                }
                Err(error) => {
                    tracing::warn!(chat = %parent, %error, "delegated results weren't delivered");
                    let mut backoff = lock(&this.tasks.inner.backoff);
                    let tries = backoff.get(&parent).map_or(1, |(tries, _)| tries.saturating_add(1));
                    let wait = Duration::from_secs(2u64 << tries.min(7));
                    backoff.insert(parent.clone(), (tries, tokio::time::Instant::now() + wait));
                    false
                }
            };
            if sent {
                lock(&this.tasks.inner.backoff).remove(&parent);
            }
            for task in &tasks {
                this.tasks.update_task(&task.task_id, |task| match kind {
                    WakeKind::Results if task.delivery_state != DeliveryState::Delivered => {}
                    WakeKind::Results if sent => task.delivery_state = DeliveryState::Acknowledged,
                    WakeKind::Results => {
                        task.delivery_state = DeliveryState::Pending;
                    }
                    WakeKind::Question => {
                        if !sent && let Some(input) = task.input.as_mut() {
                            input.message_id = None;
                        }
                    }
                });
            }
            lock(&this.tasks.inner.waking).remove(&parent);
            this.tasks.inner.changed.send_modify(|n| *n += 1);
        });
    }
}

pub(crate) fn interrupt(doc_host: &DocHost, sessions: &SessionsEngine, child: &str) {
    // The lead's own task is closed first, so no more reviewers can start.
    // Use the ordinary stop path to release a parked lead's held turn as interrupted.
    if sessions.delegations().waiting_on(child).is_some() {
        for reviewer in sessions.stop_delegated(child) {
            interrupt(doc_host, sessions, &reviewer);
        }
    }
    if let Err(error) = doc_host.queue_command(child, SessionCommandPayload::Interrupt {}) {
        tracing::warn!(chat = %child, %error, "a delegated chat couldn't be stopped");
    }
}

fn wake_item(task: &DelegatedTask) -> WakeItem {
    WakeItem {
        task_id: task.task_id.clone(),
        chat_id: task.child_chat_id.clone(),
        device_id: task.target_device_id.clone(),
        title: task.title.clone(),
        harness: task.harness,
        status: task.status,
    }
}

fn plural(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

fn results_body(tasks: &[DelegatedTask], open: &[&DelegatedTask]) -> String {
    let mut body = format!(
        "{} you delegated settled. This is Zeron, not the person: nobody wrote this message. \
         Each result below is the child chat's own final reply, quoted.\n",
        plural(tasks.len(), "task", "tasks")
    );
    for task in tasks {
        let status = match task.status {
            DelegatedStatus::Failed => "failed",
            DelegatedStatus::Cancelled => "stopped before it finished",
            _ => "completed",
        };
        body.push_str(&format!(
            "\n<result task=\"{}\" chat=\"{}\" status=\"{status}\" title=\"{}\">\n",
            task.task_id,
            task.child_chat_id,
            delegation::quoted_result(&task.title).replace('"', "'"),
        ));
        match task.result.as_deref().map(str::trim).filter(|r| !r.is_empty()) {
            Some(result) => body.push_str(&delegation::quoted_result(&clip(result))),
            None => body.push_str("(No reply could be read. Use read_chat on that chat.)"),
        }
        body.push_str("\n</result>\n");
    }
    if open.is_empty() {
        body.push_str("\nNothing you delegated is still running. Carry on, and finish with your reply to the person.");
    } else {
        body.push_str(&format!(
            "\nStill running: {}. Carry on with what you have, or end your turn: you're woken when they settle.",
            open.iter()
                .map(|t| format!("{} ({})", delegation::quoted_result(&t.title), t.task_id))
                .collect::<Vec<_>>()
                .join(", ")
        ));
    }
    body
}

fn questions_body(doc_host: &DocHost, tasks: &mut Vec<DelegatedTask>) -> String {
    let mut body = "A chat you delegated to asks something before it can go on. This is Zeron, not the person. \
                    Answer with respond_to_input if you can from what you know; if only the person can, ask them \
                    in your reply and end your turn (they may answer it in that chat themselves).\n"
        .to_owned();
    // Keep the notice and the claimed inputs in sync with what we actually quote.
    tasks.retain(|task| {
        let Some((request_id, questions)) = open_question(doc_host, &task.child_chat_id) else {
            return false;
        };
        if task.input.as_ref().is_none_or(|input| input.request_id != request_id)
            || zeron_proto::is_approval(&questions)
        {
            return false;
        }
        body.push_str(&format!(
            "\n<result task=\"{}\" chat=\"{}\" request=\"{request_id}\" title=\"{}\">\n",
            task.task_id,
            task.child_chat_id,
            delegation::quoted_result(&task.title).replace('"', "'"),
        ));
        for q in questions {
            body.push_str(&format!("- [{}] {}", q.id, delegation::quoted_result(&q.question)));
            if !q.options.is_empty() {
                body.push_str(&format!(
                    " (options: {})",
                    delegation::quoted_result(&q.options.join(" | "))
                ));
            }
            body.push('\n');
        }
        body.push_str("</result>\n");
        true
    });
    body
}

fn clip(text: &str) -> String {
    if text.chars().count() <= RESULT_LIMIT {
        return text.to_owned();
    }
    let head: String = text.chars().take(RESULT_LIMIT).collect();
    format!("{head}\n… (cut short: read_chat has the rest)")
}

enum Reply {
    NotSent,
    Writing,
    Nothing,
    Said(String),
}

fn read_reply(doc_host: &DocHost, task: &DelegatedTask) -> Reply {
    let Some(entries) = doc_host
        .open(&task.child_chat_id)
        .ok()
        .and_then(|handle| handle.doc().read_entries_shared().ok())
    else {
        return Reply::NotSent;
    };
    let Some(at) = entries.iter().position(|e| e.id == task.message_id) else {
        return Reply::NotSent;
    };
    let mut said = None;
    let mut wrote = false;
    for entry in entries[at + 1..].iter().filter(|e| e.role == MessageRole::Assistant) {
        if entry.status == Some(MessageStatus::Streaming) {
            return Reply::Writing;
        }
        wrote = true;
        let mut text: Vec<&str> = Vec::new();
        for part in &entry.parts {
            match part {
                MessagePart::Text { text: t, .. } => text.push(t),
                MessagePart::Error { message, .. } => text.push(message),
                MessagePart::Tool { .. } => text.clear(),
                _ => {}
            }
        }
        let text = text.join("\n\n").trim().to_owned();
        if !text.is_empty() {
            said = Some(text);
        }
    }
    match said {
        Some(text) => Reply::Said(text),
        None if wrote => Reply::Nothing,
        None => Reply::Writing,
    }
}

fn open_question(doc_host: &DocHost, chat: &str) -> Option<(String, Vec<zeron_proto::UserInputQuestion>)> {
    let entries = doc_host.open(chat).ok()?.doc().read_entries_shared().ok()?;
    let mut open = entries.iter().rev().flat_map(|e| e.parts.iter().rev()).filter_map(|part| match part {
        MessagePart::Input {
            request_id,
            questions,
            resolved: false,
            ..
        } => Some((request_id.clone(), questions.clone())),
        _ => None,
    });
    // A newer approval must not mask a question the parent can still answer.
    let newest = open.next()?;
    if zeron_proto::is_approval(&newest.1) {
        return Some(open.find(|(_, questions)| !zeron_proto::is_approval(questions)).unwrap_or(newest));
    }
    Some(newest)
}

pub(crate) fn current_turn(doc_host: &DocHost, chat: &str) -> String {
    doc_host
        .open(chat)
        .ok()
        .and_then(|handle| handle.doc().read_entries_shared().ok())
        .and_then(|entries| {
            entries
                .iter()
                .rev()
                .find(|e| e.role == MessageRole::User)
                .map(|e| e.id.clone())
        })
        .unwrap_or_else(|| "start".to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> (tempfile::TempDir, Delegations) {
        let dir = tempfile::tempdir().unwrap();
        let store = Delegations::open(dir.path());
        (dir, store)
    }

    fn new_task(child: &str, turn: &str) -> NewTask {
        NewTask {
            parent_chat_id: "parent".into(),
            parent_turn_id: turn.into(),
            child_chat_id: child.into(),
            target_device_id: "mac".into(),
            message_id: format!("m-{child}"),
            harness: HarnessId::Codex,
            model: None,
            title: child.into(),
            mode: DelegationMode::Async,
            completion_wake: CompletionWake::Always,
            baseline: DelegationBaseline::default(),
        }
    }

    fn row(status: SessionStatus) -> Session {
        Session {
            last_turn_outcome: None,
            terminal_activity: None,
            last_completed_turn: None,
            chat_id: "a".into(),
            device_id: "mac".into(),
            status,
            started_at: None,
            updated_at: Utc::now(),
            running_subagents: 0,
            running_background_tasks: 0,
            background_tasks: Vec::new(),
            waiting: None,
            blocked_on_wait: false,
        }
    }

    #[test]
    fn tasks_survive_a_restart_and_a_dead_wait_is_pushed() {
        let (dir, store) = store();
        let mut new = new_task("a", "t1");
        new.mode = DelegationMode::Wait;
        let task = store.register(new).unwrap();
        let reopened = Delegations::open(dir.path());
        let kept = reopened.of_parent("parent");
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].task_id, task.task_id);
        assert_eq!(kept[0].mode, DelegationMode::Async);
        assert_eq!(reopened.waiting_on("parent").unwrap()[0].child_chat_id.as_deref(), Some("a"));
        assert!(reopened.waiting_on("other").is_none());
    }

    #[test]
    fn a_correction_replaces_only_after_confirmation_and_never_undoes_stop() {
        let (_dir, store) = store();
        let original = store.register(new_task("a", "t1")).unwrap();
        let next = store.register_before_send(new_task("a", "t2"), true).unwrap();
        assert_eq!(store.of_parent("parent"), [original]);
        assert!(!store.confirm("other", &next.task_id));
        assert!(store.confirm("parent", &next.task_id));
        assert!(store.confirm("parent", &next.task_id));
        assert_eq!(store.waiting_on("parent").unwrap()[0].id, next.task_id);
        assert_eq!(store.of_parent("parent")[0].delivery_state, DeliveryState::Disposed);

        let last = store.register_before_send(new_task("a", "t3"), true).unwrap();
        store.stop_parent("parent", Some("t3"));
        assert!(!store.confirm("parent", &last.task_id));
        assert!(store.waiting_on("parent").is_none());
    }

    #[test]
    fn cancelling_a_team_task_revokes_its_pending_correction() {
        let (_dir, store) = store();
        let budget = TeamBudget { max_agents: 2, runtime_secs: 60 };
        store.reserve("parent", "t1", "parent", "lead", Some(budget)).unwrap();
        let original = store.register(new_task("lead", "t1")).unwrap();
        let mut next = new_task("lead", "t1");
        next.message_id = "correction".into();
        let pending = store.register_before_send(next, true).unwrap();
        assert!(store.check_send("parent", "lead", Some("correction")).is_ok());
        store.cancel("parent", &original.task_id).unwrap();
        assert!(store.check_send("parent", "lead", Some("correction")).is_err());
        assert!(!store.confirm("parent", &pending.task_id));
    }

    #[test]
    fn a_follow_up_supersedes_the_childs_open_task() {
        let (_dir, store) = store();
        let first = store.register(new_task("a", "t1")).unwrap();
        let second = store.register(new_task("a", "t2")).unwrap();
        let tasks = store.of_parent("parent");
        assert_eq!(tasks[0].task_id, first.task_id);
        assert_eq!(tasks[0].delivery_state, DeliveryState::Disposed);
        assert!(tasks[1].is_open() && tasks[1].task_id == second.task_id);
        assert_eq!(store.waiting_on("parent").unwrap().len(), 1);
    }

    #[test]
    fn a_stop_disposes_what_ran_and_whatever_that_turn_starts_next() {
        let (_dir, store) = store();
        store.register(new_task("a", "t1")).unwrap();
        let done = store.register(new_task("b", "t1")).unwrap();
        store.update_task(&done.task_id, |t| t.status = DelegatedStatus::Completed);
        let stopped = store.stop_parent("parent", Some("t1"));
        assert_eq!(stopped.len(), 1, "only what still ran is stopped");
        assert_eq!(stopped[0].child_chat_id, "a");
        assert!(store.waiting_on("parent").is_none(), "the finished one's result is disposed too");
        assert!(store.register(new_task("c", "t1")).is_err());
        store.register(new_task("c", "t2")).expect("the person's next turn starts work again");
        assert_eq!(store.views("parent", &[])[0].cohort, CohortDisposition::Stopped);
        assert_eq!(store.views("parent", &[])[2].cohort, CohortDisposition::Open);
    }

    #[test]
    fn only_the_parent_acts_on_its_tasks() {
        let (_dir, store) = store();
        let task = store.register(new_task("a", "t1")).unwrap();
        assert!(store.cancel("someone", &task.task_id).is_none());
        assert!(!store.acknowledge("someone", &task.task_id, None));
        assert!(!store.make_async("someone", &task.task_id));
        assert!(!store.discard("someone", &task.task_id));
        assert!(store.waiting_on("parent").is_some());
        assert!(store.cancel("parent", &task.task_id).is_some());
        assert!(store.waiting_on("parent").is_none());
    }

    #[test]
    fn a_quiet_device_is_never_a_failure() {
        let (_dir, store) = store();
        let mut task = store.register(new_task("a", "t1")).unwrap();
        task.saw_active = true;
        let now = Utc::now();
        assert_eq!(evidence(&task, None, now), None);
        let mut quiet = row(SessionStatus::Working);
        quiet.updated_at = now - chrono::Duration::hours(5);
        assert_eq!(evidence(&task, Some(&quiet), now), None);
        quiet.updated_at = now;
        assert_eq!(evidence(&task, Some(&quiet), now), Some(DelegatedStatus::Running));
    }

    #[test]
    fn a_task_settles_on_an_end_after_it_was_sent() {
        let (_dir, store) = store();
        let mut task = store.register(new_task("a", "t1")).unwrap();
        let now = Utc::now();
        task.baseline.last_completed_turn = Some("before".into());
        let mut idle = row(SessionStatus::Idle);
        idle.last_completed_turn = Some("before".into());
        assert_eq!(evidence(&task, Some(&idle), now), None, "the turn before isn't this one");
        idle.last_completed_turn = Some("after".into());
        assert_eq!(evidence(&task, Some(&idle), now), Some(DelegatedStatus::Completed));
        idle.last_completed_turn = Some("before".into());
        idle.waiting = Some(zeron_proto::SessionWaiting { since: now, on: vec![] });
        assert_eq!(evidence(&task, Some(&idle), now), Some(DelegatedStatus::Running));
        idle.waiting = None;
        idle.last_turn_outcome = Some(zeron_proto::NativeTurnOutcome {
            status: DoneStatus::Interrupted,
            finished_at: now,
            resumes: false,
        });
        assert_eq!(evidence(&task, Some(&idle), now), Some(DelegatedStatus::Cancelled));
        idle.last_turn_outcome.as_mut().unwrap().resumes = true;
        assert_eq!(evidence(&task, Some(&idle), now), None);
        idle.last_turn_outcome.as_mut().unwrap().resumes = false;
        task.baseline.last_outcome_at = Some(now);
        assert_eq!(evidence(&task, Some(&idle), now), None);
        let mut errored = row(SessionStatus::Errored);
        errored.last_turn_outcome = Some(zeron_proto::NativeTurnOutcome {
            status: DoneStatus::Errored,
            finished_at: now + chrono::Duration::seconds(1),
            resumes: false,
        });
        assert_eq!(evidence(&task, Some(&errored), now), Some(DelegatedStatus::Failed));
    }

    #[test]
    fn what_was_told_is_forgotten_in_time_and_what_holds_never() {
        let (_dir, store) = store();
        let told = store.register(new_task("a", "t1")).unwrap();
        store.register(new_task("b", "t1")).unwrap();
        store.update(|state| {
            for task in &mut state.tasks {
                task.updated_at = Utc::now() - chrono::Duration::days(30);
            }
            let task = state.tasks.iter_mut().find(|t| t.task_id == told.task_id).unwrap();
            task.delivery_state = DeliveryState::Acknowledged;
        });
        let kept = store.of_parent("parent");
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].child_chat_id, "b");
    }

    #[test]
    fn parents_expecting_follows_live_child_evidence_past_thirty_minutes() {
        let (_dir, store) = store();
        let task = store.register(new_task("a", "t1")).unwrap();
        let now = Utc::now();
        store.update(|state| {
            state.tasks[0].updated_at = now - HOLDS_MACHINE - chrono::Duration::minutes(5);
        });
        assert_eq!(store.parents_expecting(now), 0);

        lock(&store.inner.last_live).insert(task.task_id.clone(), now - chrono::Duration::seconds(10));
        assert_eq!(store.parents_expecting(now), 1);

        lock(&store.inner.last_live).insert(
            task.task_id,
            now - HOLDS_MACHINE - chrono::Duration::seconds(1),
        );
        assert_eq!(store.parents_expecting(now), 0);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn supervisor_heartbeats_waiting_parent_even_under_constant_session_churn() {
        let dir = tempfile::tempdir().unwrap();
        let core = crate::EngineCore::assemble(
            dir.path(),
            Arc::new(crate::HarnessRegistry::new()),
            HarnessId::Mock,
            None,
        )
        .unwrap();
        core.workspace
            .create_chat("parent", None, Some(&core.device_id), None, None)
            .unwrap();
        core.workspace
            .create_chat_with_parent("child", None, Some(&core.device_id), None, None, Some("parent".into()))
            .unwrap();
        core.workspace
            .create_chat("noisy", None, Some(&core.device_id), None, None)
            .unwrap();

        core.sessions
            .delegations()
            .register(NewTask {
                parent_chat_id: "parent".into(),
                parent_turn_id: "t1".into(),
                child_chat_id: "child".into(),
                target_device_id: core.device_id.clone(),
                message_id: "m1".into(),
                harness: HarnessId::Mock,
                model: None,
                title: "Child work".into(),
                mode: DelegationMode::Async,
                completion_wake: CompletionWake::Always,
                baseline: DelegationBaseline::default(),
            })
            .unwrap();

        tokio::time::timeout(Duration::from_secs(3), async {
            while !core
                .sessions
                .session_status("parent")
                .is_some_and(|s| s.waiting.is_some())
            {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("parent enters waiting");

        let old = Utc::now()
            - chrono::Duration::milliseconds(zeron_proto::view::SESSION_HEARTBEAT_MS + 5_000);
        core.sessions.set_updated_at_for_tests("parent", old);

        let churn_workspace = core.workspace.clone();
        let churn_device = core.device_id.clone();
        let churn = tokio::spawn(async move {
            for i in 0..20 {
                let mut noisy = row(if i % 2 == 0 {
                    SessionStatus::Working
                } else {
                    SessionStatus::Idle
                });
                noisy.chat_id = "noisy".into();
                noisy.device_id = churn_device.clone();
                noisy.updated_at = Utc::now();
                churn_workspace.record_session(&noisy);
                tokio::time::sleep(Duration::from_millis(25)).await;
            }
        });

        tokio::time::timeout(Duration::from_secs(2), async {
            while core
                .sessions
                .session_status("parent")
                .is_none_or(|s| s.updated_at <= old)
            {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("parent heartbeat must not be starved by session churn");

        let parent = core.sessions.session_status("parent").unwrap();
        assert!(parent.waiting.is_some());
        assert!(
            zeron_proto::view::waiting(Some(&parent), Utc::now()).is_some(),
            "parent waiting row remains fresh"
        );
        churn.abort();
        core.shutdown().await;
    }
}
