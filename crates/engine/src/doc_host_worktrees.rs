//! A chat works in one folder. One whose worktree couldn't be made, or is
//! gone, runs nowhere until a place is chosen: what it was sent goes back to
//! the person, never into the project's own folder.
use super::*;
use tokio::sync::oneshot;
use zeron_proto::{PendingWorktreeSetup, WorktreeSetupChoice};

pub(super) struct WorktreeSend {
    stop: CancellationToken,
    pending: Option<SetupDecision>,
}

struct SetupDecision {
    root: String,
    path: String,
    info: PendingWorktreeSetup,
    reply: oneshot::Sender<WorktreeSetupChoice>,
}

impl DocHost {
    /// Why this chat has no folder to run in. None when it has one.
    fn homeless(&self, chat_id: &str) -> Option<String> {
        let ws = self.workspace()?;
        let chat = ws.chat(chat_id).ok()??;
        if let Some(why) = chat.unplaced() {
            return Some(if why.is_empty() {
                "This chat has no folder yet. Choose where it works first.".into()
            } else {
                format!("This chat has no folder: {why} Choose where it works first.")
            });
        }
        let (cwd, space) = (chat.cwd?, ws.space(chat.space_id.as_deref()?).ok()??);
        (cwd != space.path && Path::new(&cwd).is_absolute() && !Path::new(&cwd).exists()).then(|| {
            format!("This chat's folder is gone: {cwd}. Recreate it, or choose another place for the chat.")
        })
    }

    /// The last check before an agent starts.
    pub(super) fn placed(&self, chat_id: &str) -> Result<(), EngineError> {
        self.homeless(chat_id).map_or(Ok(()), |why| Err(EngineError::Other(why)))
    }

    /// What a chat without a folder was sent, handed back. None to go on.
    pub(super) fn not_placed(
        &self,
        handle: &Arc<ChatDocHandle>,
        entry: &SessionCommandEntry,
    ) -> Option<(SessionCommandStatus, Option<String>)> {
        let message = match &entry.payload {
            SessionCommandPayload::Run { request, .. } => request.worktree.is_none(),
            SessionCommandPayload::Steer { .. } => true,
            _ => false,
        };
        let why = self.homeless(&handle.chat_id).filter(|_| message)?;
        self.hand_back(handle, entry);
        Some((SessionCommandStatus::Applied, Some(why)))
    }

    /// Puts a message that didn't run first in the chat's queue, which waits
    /// until the person sends again. Apps take it into the message box.
    pub(super) fn hand_back(&self, handle: &Arc<ChatDocHandle>, entry: &SessionCommandEntry) {
        let (id, text, attachments) = match &entry.payload {
            SessionCommandPayload::Run { request, message_id } => {
                (message_id.clone(), request.prompt.clone(), request.attachments.clone())
            }
            SessionCommandPayload::Steer { prompt, message_id } => {
                (message_id.clone().unwrap_or_else(|| entry.id.clone()), prompt.clone(), Vec::new())
            }
            _ => return,
        };
        let row = QueuedMessage {
            id,
            text,
            attachments,
            hold_for_turn_end: false,
            issued_by: entry.issued_by.clone(),
            issued_at: entry.issued_at.min(now_ms()),
            edited_at: None,
            delivery_gate: None,
            config: None,
        };
        // Held first: nothing may take the row in between.
        handle.queue_paused.store(true, Ordering::Release);
        let queued = handle.doc.read_queue().is_ok_and(|q| q.iter().any(|r| r.id == row.id));
        if !queued && let Err(err) = handle.doc.insert_queued(0, &row) {
            tracing::warn!(chat = %handle.chat_id, error = %err, "message that didn't run not kept in the queue");
        }
        handle.publish_queue();
    }

    /// The worktree wasn't made: the chat is left without a folder, saying why.
    pub(super) fn unplace(
        &self,
        handle: &Arc<ChatDocHandle>,
        entry: &SessionCommandEntry,
        spec: &zeron_proto::WorktreeSpec,
        why: &str,
    ) {
        if let Some(ws) = self.workspace()
            && let Err(err) = ws
                .claim_chat(&handle.chat_id, Some(&spec.repo_path))
                .and_then(|()| ws.set_chat_unplaced(&handle.chat_id, why))
        {
            tracing::error!(chat = %handle.chat_id, error = %err, "a chat without a worktree wasn't marked");
        }
        tracing::warn!(chat = %handle.chat_id, why, "worktree not made; the message went back");
        self.hand_back(handle, entry);
    }

    /// A chat's folder wins over a request written before it had one (its
    /// first follow-up names the project's folder, or none).
    pub(super) fn own_folder(&self, chat_id: &str, cwd: &mut String) {
        if let Some(ws) = self.workspace()
            && let Ok(Some(chat)) = ws.chat(chat_id)
            && let (Some(own), Some(space)) = (chat.cwd, chat.space_id)
            && own != *cwd
            && (zeron_proto::projectless::is_home_cwd(cwd)
                || ws.space(&space).is_ok_and(|s| s.is_some_and(|s| s.path == *cwd)))
        {
            *cwd = own;
        }
    }

    /// The worktree this chat already has, when `spec` asks for one. With
    /// nothing sent in it yet, it is taken up where it was left.
    pub(super) fn worktree_so_far(
        &self,
        chat_id: &str,
        spec: &zeron_proto::WorktreeSpec,
    ) -> Option<(String, Option<zeron_proto::Worktree>)> {
        let chat = self.workspace()?.chat(chat_id).ok()??;
        let cwd = chat.cwd?;
        let root = crate::workspace_host::linked_worktree_root(Path::new(&cwd))?;
        if !same_file::is_same_file(root, &spec.repo_path).unwrap_or(false) {
            return None;
        }
        let unsent = lock(&self.inner.handles)
            .get(chat_id)
            .is_some_and(|h| h.doc.read_entries_shared().is_ok_and(|entries| entries.is_empty()));
        let ours = self.inner.repos.get().is_some_and(|repos| {
            repos
                .worktree_settings()
                .owned_branch(Path::new(&spec.repo_path), Path::new(&cwd))
                .is_ok_and(|owned| owned.is_some())
        });
        let again = (unsent && ours).then(|| zeron_proto::Worktree {
            repo_path: spec.repo_path.clone(),
            path: cwd.clone(),
            branch: chat.branch.unwrap_or_default(),
            name: Path::new(&cwd).file_name().unwrap_or_default().to_string_lossy().into_owned(),
            checkout_id: chat.checkout_id,
        });
        Some((cwd, again))
    }

    /// The worktree a message waits for: the one it asks to be made, or its
    /// chat's own, when its setup was cut short before anything was sent.
    pub(super) fn awaited_worktree(
        &self,
        chat_id: &str,
        request: &zeron_proto::RunRequest,
    ) -> Option<zeron_proto::WorktreeSpec> {
        if request.worktree.is_some() {
            return request.worktree.clone();
        }
        let cwd = std::path::PathBuf::from(self.workspace()?.chat(chat_id).ok()??.cwd?);
        let spec = zeron_proto::WorktreeSpec {
            repo_path: crate::workspace_host::linked_worktree_root(&cwd)?,
            base: String::new(),
            space_id: None,
            name: None,
            branch: None,
        };
        let settings = self.inner.repos.get()?.worktree_settings();
        // A first prompt joining a managed worktree needs the same decision
        // before it is written to the transcript. Leave continuing chats alone.
        let required = settings.requires_successful_setup(Path::new(&spec.repo_path));
        ((required || settings.interrupted().contains(&cwd))
            && matches!(self.worktree_so_far(chat_id, &spec), Some((_, Some(_)))))
            .then_some(spec)
    }

    /// From here a Stop ends the worktree's setup, and the message with it.
    pub(super) fn begin_worktree_send(&self, chat_id: &str) -> CancellationToken {
        let stop = CancellationToken::new();
        lock(&self.inner.worktree_sends).insert(chat_id.to_owned(), WorktreeSend {
            stop: stop.clone(),
            pending: None,
        });
        stop
    }

    pub(super) fn end_worktree_send(&self, chat_id: &str) {
        lock(&self.inner.worktree_sends).remove(chat_id);
    }

    pub(super) fn stop_worktree_send(&self, chat_id: &str) {
        if let Some(send) = lock(&self.inner.worktree_sends).get(chat_id) {
            send.stop.cancel();
        }
    }

    pub(crate) fn pending_setup(&self, chat: &str, path: &Path) -> Option<PendingWorktreeSetup> {
        let sends = lock(&self.inner.worktree_sends);
        let pending = sends.get(chat)?.pending.as_ref()?;
        same_file::is_same_file(&pending.path, path).unwrap_or(false).then(|| pending.info.clone())
    }

    /// Take the reply exactly once. An old card cannot release a later retry.
    pub(crate) fn resolve_setup(
        &self,
        root: &Path,
        chat: &str,
        attempt: &str,
        choice: WorktreeSetupChoice,
    ) -> Result<(), EngineError> {
        let stale = || EngineError::Other("This setup is no longer waiting for that decision.".into());
        let mut sends = lock(&self.inner.worktree_sends);
        let send = sends.get_mut(chat).ok_or_else(stale)?;
        let pending = send.pending.take_if(|p| {
            p.info.attempt == attempt && same_file::is_same_file(&p.root, root).unwrap_or(false)
        }).ok_or_else(stale)?;
        pending.reply.send(choice).map_err(|_| stale())
    }

    /// Hold the original Run before dispatch. Retry never creates a second
    /// command or worktree. A Stop or Cancel hands the prompt back as usual.
    pub(super) async fn set_up_worktree(
        &self,
        chat: &str,
        message: &str,
        repos: &crate::repos::Repos,
        worktree: &zeron_proto::Worktree,
        stop: &CancellationToken,
    ) -> bool {
        let root = Path::new(&worktree.repo_path);
        while !stop.is_cancelled() {
            let setup = repos.prepare_created(root, worktree);
            tokio::pin!(setup);
            let result = tokio::select! {
                () = stop.cancelled() => {
                    // There may be another checkout ahead of ours in setup.
                    for _ in 0..100 {
                        let _ = repos.worktree_settings().cancel(Path::new(&worktree.path));
                        if tokio::time::timeout(std::time::Duration::from_millis(100), &mut setup).await.is_ok() {
                            break;
                        }
                    }
                    return false;
                }
                result = &mut setup => result,
            };
            let Err(error) = result else { return !stop.is_cancelled() };
            if !repos.worktree_settings().requires_successful_setup(root) {
                return !stop.is_cancelled();
            }
            let (reply, decision) = oneshot::channel();
            {
                let mut sends = lock(&self.inner.worktree_sends);
                let Some(send) = sends.get_mut(chat) else { return false };
                send.pending = Some(SetupDecision {
                    root: worktree.repo_path.clone(),
                    path: worktree.path.clone(),
                    info: PendingWorktreeSetup {
                        message_id: message.to_owned(),
                        attempt: new_id(),
                        error: error.to_string(),
                    },
                    reply,
                });
            }
            tokio::select! {
                () = stop.cancelled() => return false,
                choice = decision => match choice {
                    Ok(WorktreeSetupChoice::Retry) => continue,
                    Ok(WorktreeSetupChoice::StartAnyway) => return !stop.is_cancelled(),
                    Ok(WorktreeSetupChoice::Cancel) | Err(_) => return false,
                },
            }
        }
        false
    }

    /// A send that stopped with the engine while its worktree was made or set
    /// up, before the agent heard of it. None: not one of those.
    pub(super) fn resume_worktree_send(
        &self,
        handle: &Arc<ChatDocHandle>,
        entry: &SessionCommandEntry,
        commands: &[SessionCommandEntry],
    ) -> Option<ResumedSend> {
        let SessionCommandPayload::Run { request, message_id } = &entry.payload else {
            return None;
        };
        let landed = handle.doc.read_entries_shared().map_or(true, |e| e.iter().any(|m| m.id == *message_id));
        if landed {
            return None;
        }
        if self.inner.repos.get().is_none() || self.workspace().is_none() {
            return request.worktree.is_some().then_some(ResumedSend::NotYet);
        }
        let spec = self.awaited_worktree(&handle.chat_id, request)?;
        let queued = handle.doc.read_queue().is_ok_and(|q| q.iter().any(|row| row.id == *message_id));
        if queued {
            return Some(ResumedSend::HandedBack);
        }
        if self.worktree_so_far(&handle.chat_id, &spec).is_none() {
            self.unplace(handle, entry, &spec, "Zeron stopped while its worktree was being made.");
            return Some(ResumedSend::HandedBack);
        }
        let sent_again = commands.iter().any(|c| {
            c.id != entry.id
                && c.status == SessionCommandStatus::Pending
                && matches!(&c.payload, SessionCommandPayload::Run { message_id: id, .. } if id == message_id)
        });
        if !sent_again {
            let now = now_ms();
            let again = SessionCommandEntry {
                id: new_id(),
                issued_at: now,
                expires_at: Some(now + self.command_ttl(&handle.chat_id)),
                ..entry.clone()
            };
            if let Err(err) = handle.doc.queue_command(&again) {
                tracing::error!(chat = %handle.chat_id, error = %err, "a send stopped in its setup wasn't taken up again");
                self.hand_back(handle, entry);
                return Some(ResumedSend::HandedBack);
            }
        }
        Some(ResumedSend::SentAgain)
    }

    /// Opens the chats whose first message was waiting for a worktree when the
    /// engine stopped: only an open chat's sends are looked at.
    pub(crate) fn resume_worktree_sends(&self) {
        let (Some(ws), Some(repos)) = (self.workspace(), self.inner.repos.get()) else {
            return;
        };
        let interrupted = repos.worktree_settings().interrupted();
        for chat in ws.read_chats().unwrap_or_default() {
            let making = chat.unplaced() == Some("");
            let setting_up = chat.last_message_at.is_none()
                && chat.cwd.as_ref().is_some_and(|cwd| interrupted.contains(&std::path::PathBuf::from(cwd)));
            if chat.archived || chat.device_id != self.inner.config.device_id || !(making || setting_up) {
                continue;
            }
            match self.open(&chat.id) {
                Ok(handle) => {
                    let host = self.clone();
                    self.spawn_worker(async move { host.drain_commands(&handle).await });
                }
                Err(err) => tracing::warn!(chat = %chat.id, error = %err, "chat with a stopped setup not opened"),
            }
        }
    }
}

pub(super) enum ResumedSend {
    /// The engine isn't wired up far enough to say; asked again soon.
    NotYet,
    HandedBack,
    SentAgain,
}
