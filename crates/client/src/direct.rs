//! Direct instance transport. Reuses the normal registry mirror, session renderer
//! and durable outbox; no edge rooms or WorkOS requests are made in this mode.
use crate::{
    client::ClientInner,
    error::{ClientError, Result},
    lock,
    session::SessionCore,
};
use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};
use zeron_rpc::{RpcClient, RpcError, methods};

const TIMEOUT: Duration = Duration::from_secs(12);
/// The first sync carries every row, which a slow link needs longer for.
const FULL_REGISTRY_TIMEOUT: Duration = Duration::from_secs(30);
/// The answer to "is this socket still good?" after the network changed.
const PROBE_TIMEOUT: Duration = Duration::from_secs(4);
const RETRY: Duration = Duration::from_secs(1);
/// How often a chat that keeps changing is saved. A crash loses only what the
/// instance sends again.
const SAVE_EVERY: Duration = Duration::from_secs(5);
/// How long a first transcript may stay on the way once the instance has also
/// stopped answering elsewhere.
const STALLED: Duration = Duration::from_secs(60);

pub fn endpoint_url(input: &str) -> Result<String> {
    let mut url = reqwest::Url::parse(input.trim()).map_err(|_| {
        ClientError::InvalidArgument("Enter a valid https:// instance address".into())
    })?;
    if !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(ClientError::InvalidArgument(
            "Instance addresses cannot contain credentials, queries or fragments".into(),
        ));
    }
    match url.scheme() {
        "https" => {
            let _ = url.set_scheme("wss");
        }
        "wss" => {}
        "http" | "ws" if matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")) => {
            let _ = url.set_scheme("ws");
        }
        _ => {
            return Err(ClientError::InvalidArgument(
                "Use HTTPS for remote instances (HTTP is allowed only on localhost)".into(),
            ));
        }
    }
    url.set_path("/rpc");
    Ok(url.to_string())
}

/// Exchanges a one-time key for a phone-specific credential.
pub async fn pair(endpoint: &str, code: &str, name: &str) -> Result<crate::Credentials> {
    let endpoint = endpoint_url(endpoint)?;
    let rpc = zeron_rpc::connect_ws_authorized(&endpoint, Some(&format!("Pair {}", code.trim())))
        .await
        .map_err(|e| {
            if rejected(&e) {
                return ClientError::Auth(
                    "This pairing key has expired or was already used. Run zeron-remote pair on your computer for a new one.".into(),
                );
            }
            tracing::warn!(error = %e, "pairing could not reach the instance");
            ClientError::HostUnavailable(
                "Couldn't reach your computer. Check the address, and that Zeron and zeron-remote are running there.".into(),
            )
        })?;
    let reply = timed_call(&rpc, "Pair", json!({"name": name})).await?;
    let instance_id = reply["instanceId"]
        .as_str()
        .ok_or_else(|| ClientError::HostError("Invalid pairing response".into()))?
        .to_owned();
    let token = reply["token"]
        .as_str()
        .ok_or_else(|| ClientError::HostError("Invalid pairing credential".into()))?
        .to_owned();
    Ok(crate::Credentials::Direct {
        endpoint,
        instance_id,
        token,
    })
}

fn rejected(e: &RpcError) -> bool {
    matches!(e, RpcError::Transport(reason) if reason.ends_with("(401)"))
}
/// The instance won't ever take what was sent: a retry fails the same way.
fn refused(e: &RpcError) -> Option<&str> {
    match e {
        RpcError::Failed(reason) if reason.starts_with("bad params: ") => Some(reason),
        _ => None,
    }
}
fn no_answer() -> ClientError {
    ClientError::HostUnavailable("Instance did not respond".into())
}
fn storage(e: impl std::fmt::Display) -> ClientError {
    ClientError::Storage(e.to_string())
}
fn rpc_error(e: RpcError) -> ClientError {
    ClientError::HostUnavailable(e.to_string())
}
async fn timed_call(rpc: &RpcClient, method: &str, params: Value) -> Result<Value> {
    tokio::time::timeout(TIMEOUT, rpc.call(method, params))
        .await
        .map_err(|_| no_answer())?
        .map_err(rpc_error)
}

pub(crate) struct Direct {
    endpoint: String,
    instance_id: String,
    token: String,
    connection: tokio::sync::Mutex<Option<Arc<RpcClient>>>,
    stream_connection: tokio::sync::Mutex<Option<Arc<RpcClient>>>,
    host: Mutex<String>,
    connected: AtomicBool,
    failure: Mutex<Option<String>>,
    /// The open session each chat's stream feeds.
    watches: Mutex<HashMap<String, Weak<SessionCore>>>,
    /// The instance's registry revision this device holds; None pulls every row.
    revision: Mutex<Option<String>>,
    /// Chats whose queued messages the instance refused, at the queue version it
    /// refused: they wait for a new message or connection, not every pass.
    refused: Mutex<HashMap<String, i64>>,
    /// Wakes the sync loop to look at its connections again.
    recheck: tokio::sync::Notify,
    redial: AtomicBool,
    probe: AtomicBool,
    /// Failed syncs so far, and whether the last one failed. While it did, the
    /// sync loop does the dialing and streams wait for it.
    failures: AtomicUsize,
    down: tokio::sync::watch::Sender<bool>,
    /// Bumped to move every stream to a new connection.
    stream_resets: tokio::sync::watch::Sender<u64>,
    /// Streams still waiting for their first frame, which can be a whole transcript.
    downloading: AtomicUsize,
}

/// Counts one stream in [`Direct::downloading`] until its first frame.
struct Downloading<'a>(&'a AtomicUsize);
impl<'a> Downloading<'a> {
    fn new(count: &'a AtomicUsize) -> Self {
        count.fetch_add(1, Ordering::AcqRel);
        Self(count)
    }
}
impl Drop for Downloading<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

impl Direct {
    pub(crate) fn new(endpoint: &str, instance_id: &str, token: &str) -> Arc<Self> {
        Arc::new(Self {
            endpoint: endpoint.into(),
            instance_id: instance_id.into(),
            token: token.into(),
            connection: tokio::sync::Mutex::new(None),
            stream_connection: tokio::sync::Mutex::new(None),
            host: Mutex::new(String::new()),
            connected: AtomicBool::new(false),
            failure: Mutex::new(None),
            watches: Mutex::default(),
            revision: Mutex::new(None),
            refused: Mutex::default(),
            recheck: tokio::sync::Notify::new(),
            redial: AtomicBool::new(false),
            probe: AtomicBool::new(false),
            failures: AtomicUsize::new(0),
            down: tokio::sync::watch::Sender::new(false),
            stream_resets: tokio::sync::watch::Sender::new(0),
            downloading: AtomicUsize::new(0),
        })
    }

    /// The network changed or the app came back: a socket can be dead without
    /// having closed. `redial` replaces both connections; otherwise a quick
    /// question decides, so a working download survives.
    pub(crate) fn recheck(&self, redial: bool) {
        if redial {
            self.redial.store(true, Ordering::Release);
        } else if lock(&self.revision).is_some() {
            self.probe.store(true, Ordering::Release);
        } else {
            return; // Still on the first sync, whose answer is large.
        }
        self.recheck.notify_one();
    }

    /// Moves every stream to a new connection. A held lock means one is being
    /// dialed already; waiting for it would hold up sends.
    fn reset_streams(&self) {
        if let Ok(mut slot) = self.stream_connection.try_lock() {
            *slot = None;
        }
        self.stream_resets.send_modify(|n| *n += 1);
    }

    async fn client(&self) -> Result<Arc<RpcClient>> {
        let mut slot = self.connection.lock().await;
        if let Some(rpc) = &*slot {
            return Ok(rpc.clone());
        }
        let rpc = self.connect().await?;
        *slot = Some(rpc.clone());
        Ok(rpc)
    }

    async fn connect(&self) -> Result<Arc<RpcClient>> {
        let endpoint = endpoint_url(&self.endpoint)?;
        let rpc = Arc::new(
            zeron_rpc::connect_ws_authorized(&endpoint, Some(&format!("Bearer {}", self.token)))
                .await
                .map_err(|e| {
                    if rejected(&e) {
                        return ClientError::Auth(
                            "This phone is no longer paired. Sign out, then pair it again.".into(),
                        );
                    }
                    tracing::debug!(error = %e, "direct instance not reached");
                    ClientError::HostUnavailable(
                        "Can't reach this computer. Check that it's awake and running Zeron."
                            .into(),
                    )
                })?,
        );
        let hello = timed_call(&rpc, "DirectHello", json!({})).await?;
        if hello["instanceId"].as_str() != Some(&self.instance_id)
            || hello["protocol"].as_u64() != Some(1)
        {
            return Err(ClientError::Auth(
                "This address belongs to a different instance; pair it again".into(),
            ));
        }
        *lock(&self.host) = hello["deviceId"].as_str().unwrap_or_default().to_owned();
        Ok(rpc)
    }

    pub(crate) async fn call_for(
        &self,
        device: &str,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let rpc = self.client().await?;
        if device != *lock(&self.host) {
            return Err(ClientError::Unsupported(
                "This connection controls one instance".into(),
            ));
        }
        tokio::time::timeout(
            crate::live::relay::deadline(method),
            rpc.call(method, params),
        )
        .await
        .map_err(|_| no_answer())?
        .map_err(rpc_error)
    }

    pub(crate) fn posture(&self) -> crate::live::RegistryPosture {
        let connected = self.connected.load(Ordering::Acquire);
        crate::live::RegistryPosture {
            connected,
            synced: connected,
            retry_at_ms: None,
            last_failure: lock(&self.failure).clone(),
        }
    }

    pub(crate) fn start(self: &Arc<Self>, inner: &Arc<ClientInner>) {
        let direct = self.clone();
        let weak = Arc::downgrade(inner);
        let cancel = inner.cancel.clone();
        crate::runtime::shared().spawn(async move {
            loop {
                let Some(inner) = weak.upgrade() else { return };
                if direct.redial.swap(false, Ordering::AcqRel) {
                    *direct.connection.lock().await = None;
                    direct.reset_streams();
                }
                let outcome = tokio::select! {
                    _ = cancel.cancelled() => return,
                    // Whatever this pass left unanswered is sent again: the
                    // instance takes a repeated write once.
                    _ = direct.recheck.notified() => {
                        inner.workspace.mutate(|doc| doc.mark_disconnected());
                        continue;
                    }
                    result = direct.synchronize(&inner) => result,
                };
                match outcome {
                    Ok(()) => {
                        direct.connected.store(true, Ordering::Release);
                        *lock(&direct.failure) = None;
                        direct.down.send_if_modified(|down| std::mem::take(down));
                    }
                    Err(err) => {
                        direct.connected.store(false, Ordering::Release);
                        *lock(&direct.failure) = Some(match err {
                            // Shown as they are, without the error's kind in front.
                            ClientError::Auth(why) | ClientError::HostUnavailable(why) => why,
                            err => err.to_string(),
                        });
                        lock(&direct.refused).clear();
                        *direct.connection.lock().await = None;
                        direct.failures.fetch_add(1, Ordering::AcqRel);
                        direct.down.send_replace(true);
                        // The streams share this one's network, and a dead socket
                        // stays quiet forever. A transcript on its way may just be
                        // slow, and starting it over would never finish it.
                        if direct.downloading.load(Ordering::Acquire) == 0 {
                            direct.reset_streams();
                        }
                        inner.workspace.replace_presence(Default::default());
                        inner.workspace.mutate(|doc| doc.mark_disconnected());
                    }
                }
                inner.recompute_connectivity();
                inner.recompute_workspace();
                let wake = inner.live().unwrap().delivery_wake.clone();
                drop(inner);
                tokio::select! {
                    _ = cancel.cancelled() => return,
                    _ = wake.notified() => {}
                    _ = direct.recheck.notified() => {}
                    _ = tokio::time::sleep(RETRY) => {}
                }
            }
        });
    }

    /// Takes the instance's answer: every row, only those that changed, or
    /// "unchanged". `acked` is this phone's write that the answer includes.
    fn adopt_registry(
        &self,
        inner: &ClientInner,
        mut reply: Value,
        acked: Option<&str>,
    ) -> Result<bool> {
        fn rows<T: serde::de::DeserializeOwned>(value: &mut Value) -> Result<T> {
            serde_json::from_value(value.take())
                .map_err(|e| ClientError::HostError(format!("Invalid workspace: {e}")))
        }
        let unchanged = reply["unchanged"] == true;
        let partial = reply.get("changed").is_some();
        let changed = if unchanged {
            Vec::new()
        } else {
            rows(&mut reply[if partial { "changed" } else { "rows" }])?
        };
        let removed: Vec<(String, String)> = if partial {
            rows(&mut reply["removed"])?
        } else {
            Vec::new()
        };
        inner.workspace.mutate(|doc| {
            if let Some(batch) = acked {
                doc.ack_batch(batch, 0);
            }
            if partial {
                doc.merge_direct_rows(changed, &removed);
            } else if !unchanged {
                doc.replace_direct_rows(changed);
            }
        });
        *lock(&self.revision) = reply["revision"].as_str().map(Into::into);
        Ok(!unchanged)
    }

    async fn synchronize(self: &Arc<Self>, inner: &Arc<ClientInner>) -> Result<()> {
        let rpc = self.client().await?;
        let live = inner.live().ok_or(ClientError::Closed)?;
        let known = lock(&self.revision).clone();
        let deadline = match (&known, self.probe.swap(false, Ordering::AcqRel)) {
            (None, _) => FULL_REGISTRY_TIMEOUT,
            (_, true) => PROBE_TIMEOUT,
            _ => TIMEOUT,
        };
        let ask = rpc.call(
            methods::DIRECT_REGISTRY,
            json!({"revision": known, "delta": true}),
        );
        let Ok(reply) = tokio::time::timeout(deadline, ask).await else {
            // Perhaps every row was on its way, on a link too slow for this
            // deadline. Ask for them with the longer one.
            if deadline == TIMEOUT {
                *lock(&self.revision) = None;
            }
            return Err(no_answer());
        };
        if self.adopt_registry(inner, reply.map_err(rpc_error)?, None)? {
            live.mark_registry_dirty();
        }
        let batches = inner.workspace.mutate(|doc| doc.take_pushable());
        let pushed = !batches.is_empty();
        for batch in batches {
            let known = lock(&self.revision).clone();
            let params = json!({"ops": batch.ops, "revision": known, "delta": true});
            match tokio::time::timeout(TIMEOUT, rpc.call(methods::DIRECT_REGISTRY_PUSH, params))
                .await
                .map_err(|_| no_answer())?
            {
                Ok(reply) => {
                    self.adopt_registry(inner, reply, Some(&batch.batch))?;
                }
                // The instance refused this batch for good (a row kind or owner it
                // does not accept). Drop it: the sends queued below must never
                // wait behind a refused write.
                Err(err) => {
                    let Some(reason) = refused(&err) else {
                        return Err(rpc_error(err));
                    };
                    inner
                        .workspace
                        .mutate(|doc| doc.reject_batch(&batch.batch, reason));
                }
            }
        }
        if pushed {
            live.persist_registry(inner)?;
        }
        inner.synced.store(true, Ordering::Release);
        inner
            .workspace
            .set_presence(&lock(&self.host), crate::now_ms());
        inner.recompute_workspace();
        // Includes cold chats with an outbox restored after process termination.
        let mut after = String::new();
        loop {
            let pending = live
                .store
                .pending_viewer_deliveries(&after, 64)
                .map_err(storage)?;
            if pending.is_empty() {
                return Ok(());
            }
            for chat in pending {
                self.deliver(inner, &rpc, &chat).await?;
                after = chat;
            }
        }
    }

    /// Sends one chat's queued messages. An error means the instance can't be
    /// reached; one it refuses stays with its chat, so the others still go.
    async fn deliver(&self, inner: &Arc<ClientInner>, rpc: &RpcClient, chat: &str) -> Result<()> {
        let live = inner.live().ok_or(ClientError::Closed)?;
        if inner.workspace.chat(chat).is_none() {
            return Ok(());
        }
        let version = live
            .store
            .sync_job_version(chat, crate::live::delivery::JOB)
            .map_err(storage)?;
        if version.is_some() && lock(&self.refused).get(chat) == version.as_ref() {
            return Ok(());
        }
        let _session = inner.resume_delivery(chat)?;
        for (id, bytes) in live.store.pending_chat_updates(chat).map_err(storage)? {
            let params = json!({"chatId": chat, "update": bytes});
            let sent =
                tokio::time::timeout(TIMEOUT, rpc.call(methods::DIRECT_SESSION_PUSH, params))
                    .await
                    .map_err(|_| no_answer())?;
            if let Err(err) = sent {
                let Some(reason) = refused(&err) else {
                    return Err(rpc_error(err));
                };
                tracing::warn!(%chat, %reason, "the instance refused a chat's queued message");
                if let Some(version) = version {
                    lock(&self.refused).insert(chat.to_owned(), version);
                }
                return Ok(());
            }
            live.store
                .acknowledge_chat_update(chat, &id)
                .map_err(storage)?;
        }
        if let Some(version) = version {
            live.store
                .complete_sync_job(chat, crate::live::delivery::JOB, version)
                .map_err(storage)?;
        }
        Ok(())
    }

    pub(crate) fn watch_session(
        self: &Arc<Self>,
        inner: &Arc<ClientInner>,
        core: &Arc<SessionCore>,
    ) {
        let chat = core.chat_id.clone();
        let weak = Arc::downgrade(core);
        // A chat closed and opened again is a new session, while the stream of
        // the old one may still be winding down.
        match lock(&self.watches).insert(chat.clone(), weak.clone()) {
            Some(old) if old.ptr_eq(&weak) => return,
            _ => {}
        }
        let direct = self.clone();
        let account = Arc::downgrade(inner);
        let cancel = inner.cancel.clone();
        crate::runtime::shared().spawn(async move {
            while weak.strong_count() > 0 {
                let result = tokio::select! { _ = cancel.cancelled() => break, result = direct.stream_session(&account, &weak, &chat) => result };
                if let Err(err) = result {
                    tracing::debug!(%err, "direct session reconnect");
                    tokio::select! { _ = cancel.cancelled() => break, _ = tokio::time::sleep(RETRY) => {} }
                }
            }
            let mut watches = lock(&direct.watches);
            if watches.get(&chat).is_some_and(|current| current.ptr_eq(&weak)) {
                watches.remove(&chat);
            }
        });
    }

    async fn stream_session(
        &self,
        account: &Weak<ClientInner>,
        weak: &Weak<SessionCore>,
        chat: &str,
    ) -> Result<()> {
        let _ = self.down.subscribe().wait_for(|down| !*down).await.is_ok();
        // A transcript snapshot can take longer than the control request
        // deadline to download. Keep it off the connection that carries
        // presence checks and durable sends, using one shared stream socket.
        let (rpc, resets) = {
            let mut slot = self.stream_connection.lock().await;
            if slot.is_none() {
                *slot = Some(self.connect().await?);
            }
            (
                slot.as_ref().unwrap().clone(),
                self.stream_resets.subscribe(),
            )
        };
        let result = self
            .receive_session(&rpc, resets, account, weak, chat)
            .await;
        // One chat the instance won't stream must not cut off the others: only a
        // connection that no longer reaches the instance is replaced.
        if matches!(result, Err(ClientError::Closed)) {
            let known = lock(&self.revision).clone();
            let ask = rpc.call(
                methods::DIRECT_REGISTRY,
                json!({"revision": known, "delta": true}),
            );
            if let Ok(Err(_)) = tokio::time::timeout(TIMEOUT, ask).await {
                let mut slot = self.stream_connection.lock().await;
                if slot
                    .as_ref()
                    .is_some_and(|active| Arc::ptr_eq(active, &rpc))
                {
                    *slot = None;
                }
            }
        }
        result
    }

    /// Feeds a chat until it closes or its connection is replaced (`Ok`), or
    /// the stream ends (`Closed`).
    async fn receive_session(
        &self,
        rpc: &Arc<RpcClient>,
        mut resets: tokio::sync::watch::Receiver<u64>,
        account: &Weak<ClientInner>,
        weak: &Weak<SessionCore>,
        chat: &str,
    ) -> Result<()> {
        // Only what this phone is missing. An older instance ignores both and
        // sends the whole transcript as a number array.
        let since = {
            let Some(core) = weak.upgrade() else {
                return Ok(());
            };
            B64.encode(core.doc().doc().oplog_vv().encode())
        };
        let mut stream = rpc
            .subscribe_scoped(
                methods::DIRECT_SESSION,
                json!({"chatId": chat, "since": since, "base64": true}),
            )
            .await
            .map_err(|_| ClientError::Closed)?;
        let started = Instant::now();
        let failures = self.failures.load(Ordering::Acquire);
        let mut downloading = Some(Downloading::new(&self.downloading));
        let mut unsaved = false;
        let mut last_save = started;
        let save = |core: &SessionCore| {
            if let Some(inner) = account.upgrade()
                && let Err(err) = Self::persist_session(&inner, core)
            {
                tracing::warn!(%chat, %err, "transcript not saved");
            }
        };
        loop {
            let frame = tokio::select! {
                frame = stream.recv() => frame.ok_or(ClientError::Closed)?,
                _ = resets.changed() => return Ok(()),
                _ = tokio::time::sleep(Duration::from_secs(2)) => {
                    let Some(core) = weak.upgrade() else { return Ok(()) };
                    if std::mem::take(&mut unsaved) {
                        save(&core);
                    }
                    if downloading.is_some()
                        && started.elapsed() > STALLED
                        && self.failures.load(Ordering::Acquire) != failures
                    {
                        drop(downloading.take());
                        self.reset_streams();
                        return Ok(());
                    }
                    continue;
                }
            };
            let Some(core) = weak.upgrade() else {
                return Ok(());
            };
            let bytes: Vec<u8> = match frame["update64"].as_str() {
                Some(text) => B64
                    .decode(text)
                    .map_err(|e| ClientError::HostError(e.to_string()))?,
                None => serde_json::from_value(frame["update"].clone())
                    .map_err(|e| ClientError::HostError(e.to_string()))?,
            };
            core.doc()
                .doc()
                .import(&bytes)
                .map_err(|e| ClientError::HostError(e.to_string()))?;
            downloading = None;
            core.set_hydrated();
            core.schedule_refresh();
            unsaved = true;
            if last_save.elapsed() >= SAVE_EVERY {
                save(&core);
                unsaved = false;
                last_save = Instant::now();
            }
        }
    }

    pub(crate) fn persist_session(inner: &ClientInner, core: &SessionCore) -> Result<()> {
        let live = inner.live().ok_or(ClientError::Closed)?;
        let bytes = core.doc().export_snapshot()?;
        live.store
            .save_snapshot_with_cursor(&core.chat_id, &bytes, 0, 2)
            .map_err(storage)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct SlowHost;

    #[async_trait::async_trait]
    impl zeron_rpc::RpcService for SlowHost {
        async fn handle(
            &self,
            _: &str,
            _: Value,
        ) -> std::result::Result<zeron_rpc::RpcReply, zeron_rpc::RpcError> {
            tokio::time::sleep(Duration::from_secs(35)).await;
            zeron_rpc::RpcReply::value(&json!([]))
        }
    }

    #[tokio::test(start_paused = true)]
    async fn slow_host_operations_keep_the_existing_long_deadlines() {
        let direct = Direct::new("https://unused.example", "instance", "token");
        *direct.connection.lock().await =
            Some(Arc::new(zeron_rpc::memory_client(Arc::new(SlowHost))));
        *lock(&direct.host) = "host".into();
        for method in [methods::LIST_MODELS, methods::CREATE_WORKTREE] {
            assert_eq!(
                direct.call_for("host", method, json!({})).await.unwrap(),
                json!([])
            );
        }
    }

    #[tokio::test]
    async fn a_reopened_chat_gets_its_own_stream() {
        let dir = tempfile::tempdir().unwrap();
        let phone = crate::Client::new(
            crate::ClientConfig::new("http://127.0.0.1:1", dir.path()),
            crate::Credentials::Direct {
                endpoint: "http://127.0.0.1:1".into(),
                instance_id: "instance".into(),
                token: "token".into(),
            },
            Arc::new(crate::events::NullListener),
        )
        .unwrap();
        let chat = phone
            .create_session(crate::NewSession {
                target: crate::SessionTarget::Projectless {
                    device_id: "host".into(),
                },
                config: None,
                branch: None,
                cwd: None,
                title: None,
            })
            .unwrap();
        let direct = phone.inner.live().unwrap().self_hosted.clone().unwrap();
        let watched = |core: &Arc<SessionCore>| {
            lock(&direct.watches)
                .get(&chat)
                .is_some_and(|w| w.ptr_eq(&Arc::downgrade(core)))
        };
        let first = phone.open_session(&chat).unwrap();
        assert!(watched(&first.core));
        // As after eviction, with the first stream still winding down.
        let doc = zeron_doc::SessionDoc::from_doc(loro::LoroDoc::new());
        let second = SessionCore::new(&chat, &phone.inner, doc, 0);
        direct.watch_session(&phone.inner, &second);
        assert!(watched(&second), "the reopened chat would never update");
        phone.shutdown();
    }

    #[test]
    fn endpoint_security_boundary() {
        assert_eq!(
            endpoint_url("https://host.example").unwrap(),
            "wss://host.example/rpc"
        );
        assert_eq!(
            endpoint_url("http://127.0.0.1:1234").unwrap(),
            "ws://127.0.0.1:1234/rpc"
        );
        for url in [
            "http://192.168.1.1",
            "ws://public.example",
            "https://user:pass@host",
            "https://host?token=secret",
            "https://host#secret",
            "file:///tmp/a",
        ] {
            assert!(endpoint_url(url).is_err(), "{url}");
        }
    }
}
