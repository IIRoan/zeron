//! What was done with the VM, and by whom: the panel's timeline. The person's
//! and the agents' steps alike, newest last, in
//! `<data dir>/windows-vm-history.jsonl`; what doesn't fit a line of it (a
//! long output, a picture an agent took) beside it in `windows-vm-history/`.
//! Nothing here leaves this machine but to the project's own app.
use std::collections::VecDeque;
use std::io::Write as _;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::Instant;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::EngineError;

/// Steps kept.
const KEPT: usize = 400;
/// Of those, how many of the latest keep their picture.
const PICTURES: usize = 80;
/// What the list itself says of an output (its end).
const SHOWN: usize = 1_000;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Step {
    pub id: String,
    /// When it began, in Unix seconds.
    pub at: i64,
    #[serde(flatten)]
    pub by: By,
    pub kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    /// Milliseconds, once it ended.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub took: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit: Option<i32>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub failed: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub output: String,
    /// The list has only the end of its output.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub more: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub has_image: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub running: bool,
}

/// Who did it: `who` is `you`, `agent` (with its harness and chat) or
/// `windows` (Zeron itself, as with a service that brings the VM up).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct By {
    pub who: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chat: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chat_title: Option<String>,
}

impl By {
    pub fn you() -> Self {
        Self {
            who: "you".into(),
            ..Default::default()
        }
    }
    pub fn windows() -> Self {
        Self {
            who: "windows".into(),
            ..Default::default()
        }
    }
}

/// How a step ended.
#[derive(Default)]
pub struct Outcome {
    pub exit: Option<i32>,
    pub failed: bool,
    pub output: String,
    /// A JPEG.
    pub image: Option<Vec<u8>>,
}

#[derive(Default)]
struct Log {
    steps: VecDeque<Step>,
    /// Changes with every step; another engine's never matches.
    revision: u64,
    loaded: bool,
}

static LOG: Mutex<Log> = Mutex::new(Log {
    steps: VecDeque::new(),
    revision: 0,
    loaded: false,
});

fn file() -> PathBuf {
    super::data_dir().join("windows-vm-history.jsonl")
}

fn beside(id: &str, extension: &str) -> PathBuf {
    super::data_dir()
        .join("windows-vm-history")
        .join(format!("{id}.{extension}"))
}

fn forget(id: &str) {
    for extension in ["txt", "jpg"] {
        let _ = std::fs::remove_file(beside(id, extension));
    }
}

fn log() -> std::sync::MutexGuard<'static, Log> {
    let mut log = LOG.lock().unwrap_or_else(|e| e.into_inner());
    if !log.loaded {
        log.loaded = true;
        log.revision = chrono::Utc::now().timestamp_millis() as u64;
        let text = std::fs::read_to_string(file()).unwrap_or_default();
        let lines = text.lines().count();
        // (A line an older or newer engine wrote differently is left out.)
        log.steps = text
            .lines()
            .skip(lines.saturating_sub(KEPT))
            .filter_map(|line| serde_json::from_str(line).ok())
            .collect();
        if lines > KEPT * 2 {
            let kept: String = log
                .steps
                .iter()
                .filter_map(|step| serde_json::to_string(step).ok())
                .map(|line| line + "\n")
                .collect();
            let _ = std::fs::write(file(), kept);
        }
    }
    log
}

/// The end of `text`, on a whole line where there is one.
fn end_of(text: &str) -> &str {
    if text.len() <= SHOWN {
        return text;
    }
    let end = &text[text.ceil_char_boundary(text.len() - SHOWN)..];
    end.split_once('\n')
        .map_or(end, |(_, rest)| if rest.is_empty() { end } else { rest })
}

/// A step that is running: [`Running::end`] says how it went; dropped before
/// that (its caller went away), it was stopped.
pub struct Running {
    id: Option<String>,
    began: Instant,
}

pub fn begin(by: &By, kind: &str, command: Option<&str>) -> Running {
    let id = uuid::Uuid::new_v4().simple().to_string();
    let mut log = log();
    log.revision += 1;
    log.steps.push_back(Step {
        id: id.clone(),
        at: chrono::Utc::now().timestamp(),
        by: by.clone(),
        kind: kind.into(),
        command: command.map(|c| c.chars().take(4_000).collect()),
        running: true,
        ..Default::default()
    });
    while log.steps.len() > KEPT {
        if let Some(old) = log.steps.pop_front() {
            forget(&old.id);
        }
    }
    if let Some(old) = log.steps.len().checked_sub(PICTURES + 1)
        && std::mem::take(&mut log.steps[old].has_image)
    {
        let _ = std::fs::remove_file(beside(&log.steps[old].id, "jpg"));
    }
    Running {
        id: Some(id),
        began: Instant::now(),
    }
}

/// `work` as a step.
pub async fn recorded<T>(
    by: &By,
    kind: &str,
    command: Option<&str>,
    work: impl Future<Output = Result<T, EngineError>>,
    outcome: impl FnOnce(&T) -> Outcome,
) -> Result<T, EngineError> {
    let step = begin(by, kind, command);
    let result = work.await;
    step.end(match &result {
        Ok(value) => outcome(value),
        Err(error) => Outcome {
            failed: true,
            output: error.to_string(),
            ..Default::default()
        },
    });
    result
}

impl Running {
    pub fn end(mut self, outcome: Outcome) {
        self.finish(outcome);
    }

    fn finish(&mut self, outcome: Outcome) {
        let Some(id) = self.id.take() else { return };
        let shown = end_of(&outcome.output);
        let more = shown.len() < outcome.output.len();
        let write = |extension: &str, bytes: &[u8]| {
            let path = beside(&id, extension);
            path.parent()
                .is_some_and(|dir| std::fs::create_dir_all(dir).is_ok())
                && std::fs::write(path, bytes).is_ok()
        };
        let more = more && write("txt", outcome.output.as_bytes());
        let has_image = outcome
            .image
            .as_deref()
            .is_some_and(|bytes| write("jpg", bytes));
        let mut log = log();
        log.revision += 1;
        let Some(step) = log.steps.iter_mut().rev().find(|step| step.id == id) else {
            return;
        };
        step.running = false;
        step.took = Some(self.began.elapsed().as_millis() as u64);
        step.exit = outcome.exit;
        step.failed = outcome.failed;
        step.output = shown.to_owned();
        step.more = more;
        step.has_image = has_image;
        if let Ok(line) = serde_json::to_string(step) {
            let _ = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(file())
                .and_then(|mut file| file.write_all((line + "\n").as_bytes()));
        }
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        self.finish(Outcome {
            failed: true,
            output: "It was stopped before it ended.".into(),
            ..Default::default()
        });
    }
}

/// The steps, newest first, for one who last saw `revision`; none when
/// nothing changed since.
pub fn since(revision: Option<u64>) -> Option<Value> {
    let log = log();
    (revision != Some(log.revision)).then(
        || json!({"revision": log.revision, "steps": log.steps.iter().rev().collect::<Vec<_>>()}),
    )
}

/// One step with the whole of its output, and its picture.
pub fn whole(id: &str) -> Option<Value> {
    use base64::Engine as _;
    let step = log().steps.iter().find(|step| step.id == id)?.clone();
    let mut out = json!({"id": step.id, "output": step.output});
    if step.more
        && let Ok(text) = std::fs::read_to_string(beside(id, "txt"))
    {
        out["output"] = text.into();
    }
    if step.has_image
        && let Ok(bytes) = std::fs::read(beside(id, "jpg"))
    {
        out["mimeType"] = "image/jpeg".into();
        out["data"] = base64::engine::general_purpose::STANDARD
            .encode(bytes)
            .into();
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_list_has_the_end_of_an_output_on_whole_lines() {
        assert_eq!(end_of("one\ntwo\n"), "one\ntwo\n");
        let long = format!("{}\nlast line\n", "é".repeat(SHOWN));
        assert_eq!(end_of(&long), "last line\n");
        let one = "é".repeat(SHOWN);
        assert!(end_of(&one).len() <= SHOWN && !end_of(&one).is_empty());
    }
}
