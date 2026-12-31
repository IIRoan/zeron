//! `ProjectWorktrees`: a project's checkouts, for the app.

use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::Value;
use zeron_proto::ProjectWorktreesOp as Op;

use super::{EngineRpc, RpcError, RpcReply, parse_params};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Params {
    space_id: String,
    #[serde(flatten)]
    op: Op,
}

impl EngineRpc {
    /// This device's chats in `folder`, archived ones too.
    pub(super) fn chats_in(&self, folder: &Path) -> Result<Vec<zeron_proto::Chat>, RpcError> {
        let real = |path: &Path| path.canonicalize().unwrap_or_else(|_| path.into());
        let folder = real(folder);
        Ok(self
            .workspace
            .read_chats()
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .into_iter()
            .filter(|chat| chat.device_id == self.doc_host.device_id())
            .filter(|chat| chat.cwd.as_ref().is_some_and(|cwd| real(Path::new(cwd)).starts_with(&folder)))
            .collect())
    }

    pub(super) fn agents_working(&self, chats: &[zeron_proto::Chat]) -> bool {
        use zeron_proto::SessionStatus::{AwaitingInput, Working};
        chats.iter().any(|chat| {
            self.sessions
                .session_status(&chat.id)
                .is_some_and(|s| matches!(s.status, Working | AwaitingInput))
        })
    }

    pub(super) async fn project_worktrees(&self, params: Value) -> Result<RpcReply, RpcError> {
        let Params { space_id, op } = parse_params(params)?;
        let space = self.local_project_action_space(&space_id)?;
        let root = PathBuf::from(&space.path);
        let (repos, failed) = (&self.repos, |e: crate::EngineError| RpcError::Failed(e.to_string()));
        // An agent mid-turn would have its files changed under it.
        if let Op::Update { path } | Op::Abort { path } | Op::Merge { path, .. } | Op::PullRequest { path, .. } = &op
            && self.agents_working(&self.chats_in(Path::new(path))?)
        {
            return Err(RpcError::Failed(
                "An agent is working in this worktree. Wait for it to finish, or stop it.".into(),
            ));
        }
        // A merge moves the base branch's files too, wherever it is checked out.
        if let Op::Merge { .. } = &op {
            let base = repos.base_branch(&root).await.map_err(failed)?;
            if let Some(folder) = repos.base_checkout(&root, &base).await.map_err(failed)? {
                for chat in self.chats_in(&folder)? {
                    // (A worktree kept inside the project's folder isn't in it.)
                    let Some(cwd) = chat.cwd.clone() else { continue };
                    let top = crate::checkout_git::text(Path::new(&cwd), &["rev-parse", "--show-toplevel"]).await;
                    let here = top.is_ok_and(|top| Path::new(&top).canonicalize().ok() == folder.canonicalize().ok());
                    if here && self.agents_working(std::slice::from_ref(&chat)) {
                        return Err(RpcError::Failed(format!(
                            "An agent is working where {base} is checked out. Wait for it to finish, or stop it."
                        )));
                    }
                }
            }
        }
        match op {
            Op::Propose { name, branch } => {
                RpcReply::value(&repos.propose_worktree(&root, name.as_deref(), branch.as_deref()).await.map_err(failed)?)
            }
            Op::ResolveSetup { chat_id, attempt, choice } => {
                self.doc_host.resolve_setup(&root, &chat_id, &attempt, choice).map_err(failed)?;
                RpcReply::value(&serde_json::json!({ "ok": true }))
            }
            Op::List => RpcReply::value(&repos.worktree_overviews(&root).await.map_err(failed)?),
            Op::Status { path } => {
                RpcReply::value(&repos.worktree_overview(&root, Path::new(&path)).await.map_err(failed)?)
            }
            Op::Size { path } => {
                RpcReply::value(&repos.worktree_size(&root, Path::new(&path)).await.map_err(failed)?)
            }
            Op::Restore { path, branch } => {
                repos.restore_worktree(&root, Path::new(&path), &branch).await.map_err(failed)?;
                RpcReply::value(&serde_json::json!({ "ok": true }))
            }
            Op::Update { path } => {
                RpcReply::value(&repos.update_worktree(&root, Path::new(&path)).await.map_err(failed)?)
            }
            Op::Abort { path } => {
                repos.abort_merge(&root, Path::new(&path)).await.map_err(failed)?;
                RpcReply::value(&serde_json::json!({ "ok": true }))
            }
            Op::Merge { path, push } => {
                RpcReply::value(&repos.merge_worktree(&root, Path::new(&path), push).await.map_err(failed)?)
            }
            Op::PullRequest { path, expected, title, body, draft } => RpcReply::value(
                &repos
                    .open_pull_request(&root, Path::new(&path), &expected, &title, &body, draft)
                    .await
                    .map_err(failed)?,
            ),
        }
    }
}
