//! Per-terminal opt-in. The profile-local file is independent of the synced
//! workspace and the UI's tab store. A record is also the permission to refresh it.
use super::*;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

const LIMIT: usize = 16;
const MAX_FILE: u64 = 2 * 1024 * 1024;

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Record {
    id: String,
    cwd: String,
    output: String,
    code: Option<i32>,
}

pub(super) struct History {
    path: Option<PathBuf>,
    records: VecDeque<Record>,
}

impl History {
    pub(super) fn open(root: Option<&Path>) -> Self {
        let path = root.map(|root| root.join("terminal-history.json"));
        let records = path
            .as_ref()
            .and_then(|path| {
                let metadata = path.symlink_metadata().ok()?;
                if !metadata.is_file() || metadata.len() > MAX_FILE {
                    return None;
                }
                let file = std::fs::File::open(path).ok()?;
                let records: VecDeque<Record> =
                    serde_json::from_reader(file.take(MAX_FILE)).ok()?;
                Some(
                    records
                        .into_iter()
                        .filter(|r| {
                            r.id.len() <= 64 && r.cwd.len() <= 4096 && r.output.len() <= 16 * 1024
                        })
                        .take(LIMIT)
                        .collect(),
                )
            })
            .unwrap_or_default();
        Self { path, records }
    }

    fn replace(&mut self, mut records: VecDeque<Record>) -> std::io::Result<()> {
        records.truncate(LIMIT);
        if self.records == records {
            return Ok(());
        }
        let path = self
            .path
            .as_ref()
            .ok_or_else(|| std::io::Error::other("No terminal history folder"))?;
        if records.is_empty() {
            match std::fs::remove_file(path) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
                _ => {}
            }
        } else {
            // NamedTempFile creates a private (0600) file on Unix. A crash
            // during replacement cannot expose a partial snapshot.
            let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
            serde_json::to_writer(&mut file, &records)?;
            file.persist(path).map_err(|e| e.error)?;
        }
        self.records = records;
        Ok(())
    }

    pub(super) fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    pub(super) fn forget(&mut self, id: &str) -> std::io::Result<()> {
        if self.records.iter().any(|r| r.id == id) {
            let mut records = self.records.clone();
            records.retain(|r| r.id != id);
            self.replace(records)?;
        }
        Ok(())
    }
}

impl Terminals {
    fn snapshot(&self, id: &str) -> Result<Record, EngineError> {
        let session = self.session(id)?;
        let cwd = {
            let live = lock(&session);
            let mut cwd = live.cwd.clone();
            #[cfg(target_os = "linux")]
            if !live.exited
                && live.shell_executable.is_some()
                && let Some(pid) = live.shell_pid
                && let Ok(dir) = std::fs::read_link(format!("/proc/{pid}/cwd"))
            {
                cwd = dir.to_string_lossy().into_owned();
            }
            cwd.truncate(cwd.floor_char_boundary(4096));
            cwd
        };
        let (output, code) = self.output_tail(id)?;
        Ok(Record {
            id: id.into(),
            cwd,
            output,
            code,
        })
    }

    pub(crate) fn history(&self, id: &str, action: &str) -> Result<serde_json::Value, EngineError> {
        let mut history = lock(&self.inner.history);
        match action {
            "keep" => {
                let snapshot = self.snapshot(id)?;
                let mut records = history.records.clone();
                records.retain(|r| r.id != id);
                records.push_front(snapshot);
                history.replace(records)?;
            }
            "forget" => history.forget(id)?,
            "read" => {
                if let Some(record) = history.records.iter().find(|r| r.id == id) {
                    return Ok(serde_json::json!(record));
                }
            }
            _ => return Err(EngineError::Other("Unknown terminal history action".into())),
        }
        Ok(serde_json::Value::Null)
    }

    // Before shutdown drains sessions and periodically before the idle sweep.
    // Hold only the history lock during disk I/O, never a PTY or session map.
    pub(super) fn refresh_history(&self) {
        let mut history = lock(&self.inner.history);
        if history.records.is_empty() {
            return;
        }
        let mut records = history.records.clone();
        for record in &mut records {
            if let Ok(now) = self.snapshot(&record.id) {
                *record = now;
            }
        }
        if history.replace(records).is_err() {
            tracing::warn!("Could not update local terminal history");
        }
    }
}
