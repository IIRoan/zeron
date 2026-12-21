//! Real engine + authenticated gateway + Rust mobile client, without an edge.
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};
use zeron_client::{Client, ClientConfig, NewSession, SendRequest, SessionTarget};
use zeron_engine::{EngineCore, HarnessRegistry};
use zeron_harness::mock::MockHarness;
use zeron_proto::{AgentEvent, DoneStatus, HarnessId};

async fn until(label: &str, mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(Duration::from_secs(20), async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("timed out: {label}"));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn direct_mobile_pair_create_send_stream_restart_and_revoke() {
    direct_mobile_send_flow(false, false, false).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn direct_mobile_sends_to_desktop_chat_after_hydration_and_restart() {
    direct_mobile_send_flow(true, false, false).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn direct_mobile_slow_history_does_not_block_sends_or_presence() {
    direct_mobile_send_flow(true, true, false).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn direct_mobile_refused_registry_write_does_not_block_sends() {
    direct_mobile_send_flow(false, false, true).await;
}

/// A host that refuses the phone's sidebar writes for good, as one without
/// those row kinds did: the refused batch must not hold back any send.
struct RefusesSidebarWrites(Arc<dyn zeron_rpc::RpcService>);
#[async_trait::async_trait]
impl zeron_rpc::RpcService for RefusesSidebarWrites {
    async fn handle(
        &self,
        method: &str,
        params: Value,
    ) -> Result<zeron_rpc::RpcReply, zeron_rpc::RpcError> {
        if method == zeron_rpc::methods::DIRECT_REGISTRY_PUSH
            && params["ops"].as_array().is_some_and(|ops| {
                ops.iter().any(|op| {
                    op["kind"]
                        .as_str()
                        .is_some_and(|k| k.starts_with("sidebar"))
                })
            })
        {
            return Err(zeron_rpc::RpcError::BadParams(
                "invalid direct registry batch".into(),
            ));
        }
        self.0.handle(method, params).await
    }
}

// Every connection has a slow downstream, like a constrained cellular link.
// Control replies are small; a large transcript must not sit ahead of them.
async fn slow_downstream_proxy(
    upstream: std::net::SocketAddr,
    transferred: Arc<AtomicUsize>,
) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let task = tokio::spawn(async move {
        let mut connections = tokio::task::JoinSet::new();
        loop {
            let (phone, _) = tokio::select! {
                result = listener.accept() => result.unwrap(),
                _ = connections.join_next(), if !connections.is_empty() => continue,
            };
            let transferred = transferred.clone();
            connections.spawn(async move {
                let host = tokio::net::TcpStream::connect(upstream).await.unwrap();
                let (mut phone_read, mut phone_write) = phone.into_split();
                let (mut host_read, mut host_write) = host.into_split();
                tokio::select! {
                    _ = tokio::io::copy(&mut phone_read, &mut host_write) => {},
                    _ = async {
                        let mut bytes = [0; 4096];
                        loop {
                            let count = host_read.read(&mut bytes).await?;
                            if count == 0 { return Ok::<(), std::io::Error>(()); }
                            phone_write.write_all(&bytes[..count]).await?;
                            transferred.fetch_add(count, Ordering::Relaxed);
                            tokio::time::sleep(Duration::from_millis(20)).await;
                        }
                    } => {},
                }
            });
        }
    });
    (address, task)
}

async fn direct_mobile_send_flow(desktop_created: bool, slow_history: bool, refusing_host: bool) {
    let dir = tempfile::tempdir().unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(MockHarness {
        script: vec![
            AgentEvent::TextDelta {
                text: "reply from the instance".into(),
            },
            AgentEvent::Done {
                status: DoneStatus::Completed,
                result: None,
                error: None,
                session_id: Some("mock-direct".into()),
            },
        ],
    }));
    let core = EngineCore::assemble(
        &dir.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    let existing_chat = "desktop-created";
    if desktop_created {
        core.workspace
            .create_chat(
                existing_chat,
                None,
                Some(&core.device_id),
                None,
                Some(dir.path().to_string_lossy().into_owned()),
            )
            .unwrap();
        core.doc_host
            .open(existing_chat)
            .unwrap()
            .doc()
            .push_message(&zeron_doc::SessionMessageEntry {
                id: "desktop-history".into(),
                role: zeron_doc::MessageRole::User,
                parts: vec![zeron_doc::MessagePart::Text {
                    id: "desktop-text".into(),
                    text: if slow_history {
                        // Deterministic incompressible text keeps the download in
                        // flight beyond the 12-second control request deadline.
                        let mut state = 1u32;
                        (0..2 * 1024 * 1024)
                            .map(|_| {
                                state ^= state << 13;
                                state ^= state >> 17;
                                state ^= state << 5;
                                char::from(b'!' + (state % 90) as u8)
                            })
                            .collect()
                    } else {
                        "desktop history".into()
                    },
                }],
                created_at: 1,
                device_id: core.device_id.clone(),
                status: None,
                continuation_of: None,
                duration_ms: None,
            })
            .unwrap();
    }
    let ipc = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ipc_url = format!("ws://{}", ipc.local_addr().unwrap());
    let token = zeron_rpc::ipc_auth::issue_token(&dir.path().join("engine")).unwrap();
    let service: Arc<dyn zeron_rpc::RpcService> = if refusing_host {
        Arc::new(RefusesSidebarWrites(core.rpc_service()))
    } else {
        core.rpc_service()
    };
    let ipc_task = tokio::spawn(zeron_rpc::serve_ws_listener(ipc, service, token));
    let store = zeron_rpc::remote::RemoteStore::open(dir.path().join("gateway")).unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let transferred = Arc::new(AtomicUsize::new(0));
    let (phone_address, proxy) = if slow_history {
        let (address, task) = slow_downstream_proxy(address, transferred.clone()).await;
        (address, Some(task))
    } else {
        (address, None)
    };
    let url = format!("http://{phone_address}");
    let gateway = tokio::spawn(zeron_rpc::remote::serve_with_data_dir(
        listener,
        ipc_url.clone(),
        store.clone(),
        Some(dir.path().join("engine")),
    ));
    tokio::time::sleep(Duration::from_millis(100)).await;
    let credentials = zeron_client::direct::pair(&url, &store.pairing_key().unwrap(), "Test phone")
        .await
        .unwrap();
    let config = ClientConfig::new(&url, dir.path().join("phone"));
    let phone = Client::new(
        config.clone(),
        credentials.clone(),
        Arc::new(zeron_client::events::NullListener),
    )
    .unwrap();
    until("host discovered", || {
        phone
            .workspace()
            .devices
            .iter()
            .any(|d| d.id == core.device_id)
    })
    .await;
    let chat = if desktop_created {
        until("desktop chat discovered", || {
            phone.workspace().session(existing_chat).is_some()
        })
        .await;
        existing_chat.to_owned()
    } else {
        phone
            .create_session(NewSession {
                target: SessionTarget::Projectless {
                    device_id: core.device_id.clone(),
                },
                config: None,
                branch: None,
                cwd: None,
                title: Some("Direct test".into()),
            })
            .unwrap()
    };
    let handle = phone.open_session(&chat).unwrap();
    if desktop_created && !slow_history {
        until("desktop history hydrated", || {
            handle
                .snapshot()
                .entries
                .iter()
                .any(|entry| entry.id == "desktop-history")
        })
        .await;
    }
    if slow_history {
        until("history download started", || {
            transferred.load(Ordering::Relaxed) > 64 * 1024
        })
        .await;
        handle
            .send(SendRequest::text("send while history downloads"))
            .unwrap();
        let host_doc = core.doc_host.open(&chat).unwrap();
        let replied = || {
            host_doc.doc().read_commands().unwrap().len() == 1
                && host_doc.doc().read_entries_shared().unwrap().iter().any(|entry| {
                    entry.parts.iter().any(|part| matches!(part,
                        zeron_doc::MessagePart::Text { text, .. } if text == "reply from the instance"))
                })
        };
        tokio::time::timeout(
            Duration::from_secs(5),
            until("message delivered during history download", replied),
        )
        .await
        .expect("a history download must not block sending a message");
        tokio::time::sleep(Duration::from_secs(13)).await;
        assert!(
            !handle.snapshot().hydrated,
            "history should still be downloading during the presence check"
        );
        assert!(
            handle.composer().host.online,
            "a slow history download must not mark the laptop offline"
        );
        assert!(matches!(
            phone.connectivity().state,
            zeron_client::ConnectivityState::Connected
        ));
        phone.shutdown();
        proxy.unwrap().abort();
        gateway.abort();
        ipc_task.abort();
        core.shutdown().await;
        return;
    }
    // An unpin writes sidebar rows: the host must take them, or the phone's
    // sync stalls and every send after it waits on a host it calls offline.
    until("chat on host", || {
        core.workspace.chat(&chat).unwrap().is_some()
    })
    .await;
    core.workspace
        .change_sidebar_pin(&zeron_proto::SidebarPinChange::Pin {
            session_id: chat.clone(),
            after: None,
            before: None,
        })
        .unwrap();
    until("pin on phone", || {
        phone.workspace().pins_ready && phone.workspace().front.pinned.iter().any(|r| r.id == chat)
    })
    .await;
    phone.unpin_session(&chat).unwrap();
    handle.send(SendRequest::text("hello instance")).unwrap();
    until("reply on phone", || handle.snapshot().entries.iter().any(|entry| entry.parts().iter().any(|part| matches!(part, zeron_doc::MessagePart::Text { text, .. } if text.contains("reply from the instance"))))).await;
    until("send acknowledged", || {
        handle.composer().pending_sends.is_empty()
    })
    .await;
    let host_doc = core.doc_host.open(&chat).unwrap();
    assert_eq!(host_doc.doc().read_commands().unwrap().len(), 1);
    let replay = host_doc.doc().export_snapshot().unwrap();
    let local = zeron_rpc::memory_client(core.rpc_service());
    local
        .call(
            zeron_rpc::methods::DIRECT_SESSION_PUSH,
            json!({"chatId":chat,"update":replay}),
        )
        .await
        .unwrap();
    assert_eq!(
        host_doc.doc().read_commands().unwrap().len(),
        1,
        "replayed delivery must not mint another command"
    );
    let registry = |revision: Value| {
        local.call(
            zeron_rpc::methods::DIRECT_REGISTRY,
            json!({ "revision": revision }),
        )
    };
    let first = registry(Value::Null).await.unwrap();
    let again = registry(first["revision"].clone()).await.unwrap();
    assert!(
        again["unchanged"] == true || again["revision"] != first["revision"],
        "a phone holding the current revision must not download every row again"
    );
    gateway.abort();
    let _ = gateway.await;
    until("connection lost", || {
        !matches!(
            phone.connectivity().state,
            zeron_client::ConnectivityState::Connected
        )
    })
    .await;
    handle
        .send(SendRequest::text("deliver after restart"))
        .unwrap();
    phone.on_background();
    phone.shutdown();
    drop(handle);
    drop(phone);
    let listener = tokio::net::TcpListener::bind(address).await.unwrap();
    let gateway = tokio::spawn(zeron_rpc::remote::serve_with_data_dir(
        listener,
        ipc_url,
        store.clone(),
        Some(dir.path().join("engine")),
    ));
    let phone = Client::new(
        config,
        credentials,
        Arc::new(zeron_client::events::NullListener),
    )
    .unwrap();
    until("cached chat restored", || {
        phone.workspace().session(&chat).is_some()
    })
    .await;
    let handle = phone.open_session(&chat).unwrap();
    until("cached transcript", || {
        !handle.snapshot().entries.is_empty()
    })
    .await;
    // Judge the delivery by the transcript: the host's command list can hold
    // fewer rows than commands it ran, so its length is no count of runs.
    let delivered = || {
        let entries = host_doc.doc().read_entries().unwrap();
        let has = |e: &zeron_doc::SessionMessageEntry, needle: &str| {
            e.parts.iter().any(|part| {
                matches!(part, zeron_doc::MessagePart::Text { text, .. } if text.contains(needle))
            })
        };
        let sent = entries
            .iter()
            .filter(|e| e.role == zeron_doc::MessageRole::User && has(e, "deliver after restart"))
            .count();
        let replies = entries
            .iter()
            .filter(|e| {
                e.role == zeron_doc::MessageRole::Assistant && has(e, "reply from the instance")
            })
            .count();
        (sent, replies)
    };
    until("offline send delivered once after restart", || {
        delivered() == (1, 2) && handle.composer().pending_sends.is_empty()
    })
    .await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(
        delivered(),
        (1, 2),
        "the offline send must run exactly once"
    );
    let id = store.devices().unwrap().remove(0).id;
    store.revoke(&id).unwrap();
    until("revoked connection", || {
        !matches!(
            phone.connectivity().state,
            zeron_client::ConnectivityState::Connected
        )
    })
    .await;
    phone.shutdown();
    gateway.abort();
    ipc_task.abort();
    core.shutdown().await;
}

struct ControlledHarness;
#[async_trait::async_trait]
impl zeron_harness::Harness for ControlledHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "Controlled"
    }
    fn supports_steering(&self) -> bool {
        true
    }
    fn steering_mode(&self) -> zeron_proto::SteeringMode {
        zeron_proto::SteeringMode::StepBoundary
    }
    fn reasoning_levels(&self) -> &[zeron_proto::ReasoningLevel] {
        &[]
    }
    async fn models(&self) -> Result<Vec<zeron_proto::Model>, zeron_harness::HarnessError> {
        Ok(vec![])
    }
    async fn run(
        &self,
        request: zeron_proto::RunRequest,
        controls: zeron_harness::RunControls,
    ) -> Result<
        futures::stream::BoxStream<'static, Result<AgentEvent, zeron_harness::HarnessError>>,
        zeron_harness::HarnessError,
    > {
        use futures::StreamExt;
        let (tx, rx) = tokio::sync::mpsc::channel(8);
        tokio::spawn(async move {
            let _ = tx
                .send(Ok(AgentEvent::TextDelta {
                    text: "started".into(),
                }))
                .await;
            let status = if request.prompt == "question" {
                let answers = (controls.request_input)(vec![zeron_proto::UserInputQuestion {
                    id: "q".into(),
                    header: "Question".into(),
                    question: "Continue?".into(),
                    options: vec!["Yes".into()],
                    prefill: None,
                    multiline: false,
                    multi_select: false,
                    note: None,
                }])
                .await
                .unwrap();
                assert_eq!(answers[0].labels, ["Yes"]);
                DoneStatus::Completed
            } else {
                controls.interrupt.cancelled().await;
                DoneStatus::Interrupted
            };
            let _ = tx
                .send(Ok(AgentEvent::Done {
                    status,
                    result: None,
                    error: None,
                    session_id: None,
                }))
                .await;
        });
        Ok(
            futures::stream::unfold(rx, |mut rx| async move { Some((rx.recv().await?, rx)) })
                .boxed(),
        )
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn direct_mobile_answers_questions_and_interrupts_runs() {
    let dir = tempfile::tempdir().unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(ControlledHarness));
    let core = EngineCore::assemble(
        &dir.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    let ipc = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ipc_url = format!("ws://{}", ipc.local_addr().unwrap());
    let token = zeron_rpc::ipc_auth::issue_token(&dir.path().join("engine")).unwrap();
    let ipc_task = tokio::spawn(zeron_rpc::serve_ws_listener(ipc, core.rpc_service(), token));
    let store = zeron_rpc::remote::RemoteStore::open(dir.path().join("gateway")).unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let gateway = tokio::spawn(zeron_rpc::remote::serve_with_data_dir(
        listener,
        ipc_url,
        store.clone(),
        Some(dir.path().join("engine")),
    ));
    tokio::time::sleep(Duration::from_millis(100)).await;
    let credentials = zeron_client::direct::pair(&url, &store.pairing_key().unwrap(), "Phone")
        .await
        .unwrap();
    let phone = Client::new(
        ClientConfig::new(&url, dir.path().join("phone")),
        credentials,
        Arc::new(zeron_client::events::NullListener),
    )
    .unwrap();
    until("host discovered", || {
        phone
            .workspace()
            .devices
            .iter()
            .any(|d| d.id == core.device_id)
    })
    .await;
    let chat = phone
        .create_session(NewSession {
            target: SessionTarget::Projectless {
                device_id: core.device_id.clone(),
            },
            config: None,
            branch: None,
            cwd: None,
            title: None,
        })
        .unwrap();
    let session = phone.open_session(&chat).unwrap();
    session.send(SendRequest::text("question")).unwrap();
    until("input requested", || {
        session.composer().open_input.is_some()
    })
    .await;
    let request = session.composer().open_input.clone().unwrap();
    session
        .respond_input(
            &request.request_id,
            vec![zeron_proto::UserInputAnswer {
                question_id: "q".into(),
                labels: vec!["Yes".into()],
            }],
        )
        .unwrap();
    until("question answered", || {
        session.composer().open_input.is_none()
            && !session.composer().live.turn_running
            && session.composer().pending_sends.is_empty()
    })
    .await;
    session.send(SendRequest::text("wait")).unwrap();
    until("running", || session.composer().live.turn_running).await;
    session.interrupt().unwrap();
    until("interrupted", || {
        !session.composer().live.turn_running && session.composer().pending_sends.is_empty()
    })
    .await;
    phone.shutdown();
    gateway.abort();
    ipc_task.abort();
    core.shutdown().await;
}
