//! The part of the registry a directly paired phone reads and writes.
use std::collections::{HashMap, VecDeque};
use std::hash::{DefaultHasher, Hash, Hasher};

use serde_json::{Value, json};
use zeron_doc::registry::{RegistryRow, RowOp};

use super::{WorkspaceHost, lock};
use crate::EngineError;

/// Registry rows no device owns (the owner's sidebar and project looks): a
/// direct phone reads and writes them as they are. A row kind missing here
/// makes the phone's whole write batch refused, and its sync loop with it.
pub(crate) fn direct_shared_kind(kind: &str) -> bool {
    matches!(
        kind,
        "preferences" | "sidebarPins" | "sidebarLocations" | "sidebarSections" | "repositoryLooks"
    )
}

/// Revisions a phone can still name to get only the rows changed since. One is
/// kept per poll that found a change, so this covers several phones polling.
const KEPT_REVISIONS: usize = 16;

pub(super) type Revisions = VecDeque<Revision>;

pub(super) struct Revision {
    /// The registry's own change counter when this was read.
    generation: u64,
    id: String,
    rows: HashMap<(String, String), u64>,
}

fn hash(value: impl Hash) -> u64 {
    let mut hasher = DefaultHasher::new();
    value.hash(&mut hasher);
    hasher.finish()
}

impl WorkspaceHost {
    fn direct_rows(&self) -> (u64, Vec<RegistryRow>) {
        let device = self.inner.config.device_id.as_str();
        let (generation, rows) = self.read(|doc| (doc.generation(), doc.direct_rows()));
        let mut rows: Vec<_> = rows
            .into_iter()
            .filter(|row| match row.kind.as_str() {
                "devices" => row.id == device,
                "chats" | "spaces" | "sessions" => {
                    row.fields.get("deviceId").and_then(|v| v.as_str()) == Some(device)
                }
                kind => direct_shared_kind(kind),
            })
            .collect();
        // Sorted, so the same rows always hash the same.
        rows.sort_by(|a, b| (&a.kind, &a.id).cmp(&(&b.kind, &b.id)));
        (generation, rows)
    }

    /// The registry for a phone holding `params.revision`: nothing when it is
    /// current, the rows changed since when the phone reads those
    /// (`params.delta`), else every row.
    pub(crate) fn direct_registry(&self, params: &Value) -> Value {
        let device = &self.inner.config.device_id;
        let known = params["revision"].as_str();
        let unchanged = |id: &str| json!({"protocol": 1, "deviceId": device, "revision": id, "unchanged": true});
        let mut kept = lock(&self.inner.direct_revisions);
        // A phone polls every second; an idle registry needs no work at all.
        if let Some(last) = kept.back()
            && known == Some(last.id.as_str())
            && last.generation == self.read(|doc| doc.generation())
        {
            return unchanged(&last.id);
        }
        let (generation, rows) = self.direct_rows();
        let hashes: Vec<u64> = rows
            .iter()
            .map(|row| hash(serde_json::to_vec(row).unwrap_or_default()))
            .collect();
        let id = format!("{:016x}", hash(&hashes));
        let base = kept.iter().rev().find(|r| known == Some(r.id.as_str()));
        let reply = if known == Some(id.as_str()) {
            unchanged(&id)
        } else if let Some(base) = base.filter(|_| params["delta"] == true) {
            let key = |row: &RegistryRow| (row.kind.clone(), row.id.clone());
            let current: std::collections::HashSet<_> = rows.iter().map(key).collect();
            let removed: Vec<_> = base.rows.keys().filter(|k| !current.contains(*k)).collect();
            let changed: Vec<_> = rows
                .iter()
                .zip(&hashes)
                .filter(|(row, hash)| base.rows.get(&key(row)) != Some(hash))
                .map(|(row, _)| row)
                .collect();
            json!({"protocol": 1, "deviceId": device, "revision": id,
                   "changed": changed, "removed": removed})
        } else {
            json!({"protocol": 1, "deviceId": device, "revision": id, "rows": rows})
        };
        match kept.back_mut().filter(|last| last.id == id) {
            Some(last) => last.generation = generation,
            None => {
                let rows = rows
                    .into_iter()
                    .map(|row| (row.kind, row.id))
                    .zip(hashes)
                    .collect();
                kept.push_back(Revision {
                    generation,
                    id,
                    rows,
                });
                if kept.len() > KEPT_REVISIONS {
                    kept.pop_front();
                }
            }
        }
        reply
    }

    pub(crate) fn direct_push(&self, ops: Vec<RowOp>) -> Result<(), EngineError> {
        self.mutate(|doc| doc.accept_direct_ops(ops));
        self.inner.persist(false)?;
        Ok(())
    }
}
