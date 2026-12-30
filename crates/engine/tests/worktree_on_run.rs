use std::path::PathBuf;
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use futures::stream::BoxStream;

use zeron_doc::{
    MessageRole, MessageStatus, SessionCommandPayload, SessionCommandStatus, SessionMessageEntry,
};
use zeron_engine::{EngineCore, HarnessRegistry};
use zeron_harness::{Harness, HarnessError, RunControls};
use zeron_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ProjectActionDraft, ProjectActionIcon,
    ReasoningLevel, RunRequest, SandboxLevel, SteeringMode, WorktreeSpec,
};

const CHAT: &str = "chat-worktree-run";

struct RecordingHarness {
    cwds: Arc<Mutex<Vec<String>>>,
}

#[async_trait]
impl Harness for RecordingHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "Recorder"
    }
    fn supports_steering(&self) -> bool {
        false
    }
    fn steering_mode(&self) -> SteeringMode {
        SteeringMode::TurnBoundary
    }
    fn reasoning_levels(&self) -> &[ReasoningLevel] {
        &[ReasoningLevel::Medium]
    }
    async fn models(&self) -> Result<Vec<Model>, HarnessError> {
        Ok(vec![])
    }
    async fn run(
        &self,
        request: RunRequest,
        _controls: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        self.cwds.lock().unwrap().push(request.cwd.clone());
        let events: Vec<Result<AgentEvent, HarnessError>> = vec![
            Ok(AgentEvent::SessionStarted {
                harness: HarnessId::Mock,
                model: "mock-1".into(),
                tools: vec![],
                cwd: request.cwd.clone(),
                session_id: "sess-wt".into(),
                assistant_message_id: "a-1".into(),
            }),
            Ok(AgentEvent::TextDelta {
                text: format!("ack: {}", request.prompt),
            }),
            Ok(AgentEvent::Done {
                status: DoneStatus::Completed,
                result: None,
                error: None,
                session_id: Some("sess-wt".into()),
            }),
        ];
        Ok(futures::stream::iter(events).boxed())
    }
}

async fn wait_for<F>(mut predicate: F, what: &str)
where
    F: FnMut() -> bool,
{
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    while !predicate() {
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
}

fn complete_assistant_count(core: &EngineCore) -> usize {
    let entries: Vec<SessionMessageEntry> = core
        .doc_host
        .open(CHAT)
        .ok()
        .and_then(|h| h.doc().read_entries().ok())
        .unwrap_or_default();
    entries
        .iter()
        .filter(|e| e.role == MessageRole::Assistant && e.status == Some(MessageStatus::Complete))
        .count()
}

fn run_payload(message_id: &str, repo_path: &str, space_id: Option<&str>) -> SessionCommandPayload {
    SessionCommandPayload::Run {
        request: RunRequest {
            mcp: None,
            prompt: "isolated please".into(),
            harness: None,
            model: None,
            reasoning: None,
            model_options: Default::default(),
            cwd: repo_path.into(),
            sandbox: SandboxLevel::WorkspaceWrite,
            auto_approve: true,
            access: Default::default(),
            plan: false,
            code_mode: false,
            zeron_mcp_only: false,
            attachments: Vec::new(),
            resume: None,
            worktree: Some(WorktreeSpec {
                name: None,
                branch: None,
                repo_path: repo_path.into(),
                base: "main".into(),
                space_id: space_id.map(str::to_string),
            }),
            env: Default::default(),
            extra_mcp: Vec::new(),
            system_instructions: None,
            disable_native_subagents: false,
        },
        message_id: message_id.into(),
    }
}

fn git(cwd: &std::path::Path, args: &[&str]) {
    let out = Command::new("git")
        .args(args)
        .current_dir(cwd)
        .output()
        .expect("git runs");
    assert!(
        out.status.success(),
        "git {args:?} failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn run_with_worktree_spec_materializes_on_host_and_reuses() {
    check_worktree_setup_and_reuse(false, true).await;
    #[cfg(unix)]
    check_worktree_setup_and_reuse(true, true).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn worktree_location_supports_native_path_aliases() {
    check_worktree_setup_and_reuse(false, false).await;
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn existing_chat_dispatches_while_project_services_recover() {
    check_followup_service_recovery(false).await;
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn failed_initial_services_do_not_delay_every_followup() {
    check_followup_service_recovery(true).await;
}

#[cfg(unix)]
async fn check_followup_service_recovery(initial_failure: bool) {
    use zeron_proto::{ProjectServiceReadiness, ProjectTerminalConfig, ProjectTerminalService, WorktreeDependencyMode};
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("repo");
    std::fs::create_dir(&root).unwrap();
    git(&root, &["init", "-b", "main"]);
    git(&root, &["config", "user.email", "t@example.com"]);
    git(&root, &["config", "user.name", "Test"]);
    std::fs::write(root.join("README.md"), "hello\n").unwrap();
    git(&root, &["add", "."]);
    git(&root, &["commit", "-m", "init"]);
    let cwds = Arc::new(Mutex::new(Vec::new()));
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(RecordingHarness { cwds: cwds.clone() }));
    let core = EngineCore::assemble(&tmp.path().join("data"), Arc::new(registry), HarnessId::Mock, None).unwrap();
    let space = "followup-services";
    core.workspace.create_space(space, &core.device_id, &root.to_string_lossy(), None, false).unwrap();
    core.workspace.create_chat(CHAT, Some(space), None, None, None).unwrap();
    zeron_rpc::memory_client(core.rpc_service()).call(
        zeron_rpc::methods::SET_WORKTREE_LOCATION_SETTINGS,
        serde_json::json!({"useCustomDirectory":true,"customDirectory":tmp.path().join("worktrees")}),
    ).await.unwrap();
    let worktree = core.repos.create_worktree(&root, "main").await.unwrap();
    core.workspace.set_chat_cwd(CHAT, &worktree.path).unwrap();
    let environments = core.repos.worktree_settings();
    let mut settings = environments.defaults(&root).unwrap();
    settings.dependencies = WorktreeDependencyMode::Skip;
    settings.setup_command = "printf setup >> prepared".into();
    environments.save(&root, None, Some(settings)).unwrap();
    let services = &core.project_actions.project_terminals;
    services.save(space, &root, ProjectTerminalConfig { services: vec![ProjectTerminalService {
        id: "database".into(), name: "Local test environment".into(), directory: ".".into(),
        command: "if test -f service.fail; then exit 7; fi; exec sleep 60".into(),
        restart_on_failure: false, depends_on: None,
        setup_prerequisite: Some(ProjectServiceReadiness {
            command: "touch check.started; test -f service.ready".into(), timeout_seconds: 30,
        }),
    }] }).unwrap();
    if initial_failure {
        std::fs::write(root.join("service.fail"), "fail").unwrap();
    }
    let send = |id: &str| {
        let mut payload = run_payload(id, &worktree.path, None);
        if let SessionCommandPayload::Run { request, .. } = &mut payload {
            request.worktree = None;
        }
        core.doc_host.queue_command(CHAT, payload).unwrap();
    };
    send("first");
    if !initial_failure {
        wait_for(|| root.join("check.started").exists(), "initial readiness check").await;
        assert!(cwds.lock().unwrap().is_empty(), "a new worktree still waits for its initial setup");
        std::fs::write(root.join("service.ready"), "ready").unwrap();
    }
    wait_for(|| complete_assistant_count(&core) == 1, "first turn, including failed setup").await;
    services.control_checkout(&core.terminals, &environments, space, &root,
        std::path::Path::new(&worktree.path), Some("database"), "stop").await.unwrap();
    for name in ["service.ready", "service.fail", "check.started"] {
        let _ = std::fs::remove_file(root.join(name));
    }
    send("followup");
    tokio::time::timeout(Duration::from_secs(2), wait_for(
        || complete_assistant_count(&core) == 2, "followup without waiting for services",
    )).await.expect("continuing chat waited for the unavailable test environment");
    wait_for(|| root.join("check.started").exists(), "background recovery check").await;
    assert!(!root.join("service.ready").exists(), "the readiness gate is still closed");
    send("another-followup");
    tokio::time::timeout(Duration::from_secs(2), wait_for(
        || complete_assistant_count(&core) == 3, "another followup while recovery is running",
    )).await.expect("continuing chat joined the background setup queue");
    std::fs::write(root.join("service.ready"), "ready").unwrap();
    core.shutdown().await;
}

async fn check_worktree_setup_and_reuse(use_project_symlink: bool, test_setup: bool) {
    let tmp = tempfile::tempdir().unwrap();
    let tmp_path = tmp.path().canonicalize().unwrap();
    let worktrees_root = tmp_path.join("Worktrees con espacios 日本語");

    let repo_dir = tmp_path.join("repo");
    std::fs::create_dir_all(&repo_dir).unwrap();
    git(&repo_dir, &["init", "-b", "main"]);
    git(&repo_dir, &["config", "user.email", "t@example.com"]);
    git(&repo_dir, &["config", "user.name", "Test"]);
    std::fs::write(repo_dir.join("README.md"), "hello\n").unwrap();
    git(&repo_dir, &["add", "."]);
    git(&repo_dir, &["commit", "-m", "init"]);
    std::fs::write(repo_dir.join("local-only.txt"), "keep my original checkout").unwrap();
    let repo_path = repo_dir.to_string_lossy().to_string();
    #[cfg(unix)]
    let project_dir = if use_project_symlink {
        let project_dir = tmp_path.join("project-link");
        std::os::unix::fs::symlink(&repo_dir, &project_dir).unwrap();
        assert_ne!(project_dir, repo_dir);
        assert_eq!(project_dir.canonicalize().unwrap(), repo_dir);
        project_dir
    } else {
        repo_dir.clone()
    };
    #[cfg(not(unix))]
    let project_dir = {
        assert!(!use_project_symlink);
        repo_dir.clone()
    };

    let cwds: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(RecordingHarness { cwds: cwds.clone() }));
    let core = EngineCore::assemble(
        &tmp_path.join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
    core.workspace
        .create_space(
            "space-worktree-run",
            &core.device_id,
            &project_dir.to_string_lossy(),
            Some("Repo".into()),
            true,
        )
        .expect("create project");
    let client = zeron_rpc::memory_client(core.rpc_service());
    client
        .call(
            zeron_rpc::methods::SET_WORKTREE_LOCATION_SETTINGS,
            serde_json::json!({
                "useCustomDirectory": true,
                "customDirectory": worktrees_root,
            }),
        )
        .await
        .expect("choose initial worktree directory");
    if test_setup {
        client
        .call(
            zeron_rpc::methods::UPSERT_PROJECT_ACTION,
            serde_json::json!({
                "spaceId": "space-worktree-run",
                "action": ProjectActionDraft {
                    name: "Setup".into(),
                    command: "printf '%s' \"$ZERON_PROJECT_ROOT\" > setup-project-root; printf '%s' \"$ZERON_WORKTREE_PATH\" > setup-worktree-path; printf setup > setup-marker".into(),
                    icon: ProjectActionIcon::Configure,
                    run_on_worktree_create: true,
                }
            }),
        )
        .await
        .expect("save setup Action");
    }

    client
        .call(
            zeron_rpc::methods::MUTATE,
            serde_json::json!({
                "op": "createChat",
                "chatId": CHAT,
                "deviceId": core.device_id,
            }),
        )
        .await
        .expect("createChat");
    core.workspace
        .rename_chat(CHAT, "Pre-titled")
        .expect("rename chat");

    let first_command = core
        .doc_host
        .queue_command(
            CHAT,
            run_payload("msg-wt-1", &repo_path, Some("space-worktree-run")),
        )
        .expect("queue run command");
    wait_for(|| complete_assistant_count(&core) == 1, "first turn").await;

    let first_cwd = cwds.lock().unwrap().first().cloned().expect("run recorded");
    assert_ne!(
        first_cwd, repo_path,
        "the run must execute in a fresh worktree, not the repo folder"
    );
    let first = PathBuf::from(&first_cwd);
    assert!(
        first.starts_with(&worktrees_root),
        "worktree lands under the worktrees root: {first_cwd}"
    );
    assert!(
        first.join(".git").is_file(),
        "a linked worktree has a .git FILE"
    );
    let setup = core
        .project_actions
        .take_setup_handoff(&first_command, CHAT)
        .expect("fresh worktree setup handoff");
    assert!(
        setup.setup_error.is_none(),
        "setup failed: {:?}",
        setup.setup_error
    );
    if test_setup {
        assert!(setup.setup_action.is_some());
        wait_for(|| first.join("setup-marker").is_file(), "setup Action").await;
        assert_eq!(
            std::fs::read_to_string(first.join("setup-project-root")).unwrap(),
            repo_path
        );
        assert_eq!(
            std::fs::read_to_string(first.join("setup-worktree-path")).unwrap(),
            first_cwd
        );
        std::fs::remove_file(first.join("setup-marker")).unwrap();
    } else {
        assert!(setup.setup_action.is_none());
    }

    let chat = core
        .workspace
        .chat(CHAT)
        .expect("read chat row")
        .expect("chat row exists");
    assert_eq!(chat.cwd.as_deref(), Some(first_cwd.as_str()));
    let branch = chat.branch.expect("branch stamped");
    assert!(
        branch.starts_with("zeron/"),
        "stamped branch is the worktree's own: {branch}"
    );

    let next_root = tmp_path.join("new-worktree-location");
    client
        .call(
            zeron_rpc::methods::SET_WORKTREE_LOCATION_SETTINGS,
            serde_json::json!({
                "useCustomDirectory": true,
                "customDirectory": next_root,
            }),
        )
        .await
        .expect("change destination while the old chat exists");
    #[cfg(windows)]
    let retry_path = repo_path
        .strip_prefix(r"\\?\")
        .unwrap_or(&repo_path)
        .replace('\\', "/");
    #[cfg(not(windows))]
    let retry_path = format!("{repo_path}/.");
    let second_command = core
        .doc_host
        .queue_command(
            CHAT,
            run_payload("msg-wt-2", &retry_path, Some("space-worktree-run")),
        )
        .expect("queue second run");
    wait_for(|| complete_assistant_count(&core) == 2, "second turn").await;
    let second_cwd = cwds.lock().unwrap().get(1).cloned().expect("second run");
    assert_eq!(
        second_cwd, first_cwd,
        "a second Run with the spec must reuse the chat's worktree"
    );
    let minted = std::fs::read_dir(worktrees_root.join("repo"))
        .map(|entries| entries.count())
        .unwrap_or(0);
    assert_eq!(minted, 1, "exactly one worktree minted for the chat");
    let reused = core
        .project_actions
        .take_setup_handoff(&second_command, CHAT)
        .expect("reuse completion handoff");
    assert!(reused.setup_action.is_none(), "setup must not run on reuse");
    assert!(reused.setup_error.is_none());
    assert!(!first.join("setup-marker").exists());

    assert_eq!(std::fs::read_dir(&next_root).unwrap().count(), 0);
    let nested =
        zeron_proto::device_paths::child_folder(&next_root.to_string_lossy(), "Carpeta 日本語");
    std::fs::create_dir(&nested).unwrap();
    assert!(std::path::Path::new(&nested).is_dir());
    let listing = core.repos.list_folders(Some(nested.clone())).await.unwrap();
    assert!(same_file::is_same_file(&listing.path, &nested).unwrap());
    let parent = zeron_proto::device_paths::parent_folder(&listing.path).unwrap();
    let listing = core.repos.list_folders(Some(parent)).await.unwrap();
    assert!(
        listing
            .entries
            .iter()
            .any(|entry| entry.name == "Carpeta 日本語" && entry.is_dir)
    );

    let next_chat = "chat-after-location-change";
    client
        .call(
            zeron_rpc::methods::MUTATE,
            serde_json::json!({
                "op": "createChat", "chatId": next_chat, "deviceId": core.device_id,
            }),
        )
        .await
        .unwrap();
    core.workspace
        .rename_chat(next_chat, "Another pre-titled chat")
        .unwrap();
    core.doc_host
        .queue_command(
            next_chat,
            run_payload("new-location-message", &repo_path, None),
        )
        .unwrap();
    wait_for(
        || cwds.lock().unwrap().len() == 3,
        "new chat in the new directory",
    )
    .await;
    let next_cwd = cwds.lock().unwrap()[2].clone();
    assert!(PathBuf::from(&next_cwd).starts_with(&next_root));
    assert_eq!(
        core.workspace.chat(CHAT).unwrap().unwrap().cwd.as_deref(),
        Some(first_cwd.as_str())
    );
    assert_eq!(
        core.workspace
            .chat(next_chat)
            .unwrap()
            .unwrap()
            .cwd
            .as_deref(),
        Some(next_cwd.as_str())
    );
    let refs = core.repos.refs(&repo_dir).await.unwrap();
    for cwd in [&first_cwd, &next_cwd] {
        assert!(
            refs.iter().any(|entry| entry
                .worktree_path
                .as_ref()
                .is_some_and(|path| same_file::is_same_file(path, cwd).unwrap_or(false))),
            "Git selector retains {cwd}"
        );
    }
    assert_eq!(
        std::fs::read_to_string(repo_dir.join("local-only.txt")).unwrap(),
        "keep my original checkout"
    );
    assert_eq!(core.repos.current_branch(&repo_dir).await.unwrap(), "main");
    assert_eq!(core.workspace.read_spaces().unwrap().len(), 1);

    // The UI waits for this handoff while it animates worktree preparation.
    // A failed create command must complete it too, rather than leave the
    // composer showing a loading state. The message waits in the queue.
    core.repos
        .worktree_settings()
        .save(
            &repo_dir,
            None,
            Some(zeron_proto::WorktreeSettings {
                create_command: "echo worktree-create-failed >&2; exit 7".into(),
                dependencies: zeron_proto::WorktreeDependencyMode::Skip,
                ..Default::default()
            }),
        )
        .unwrap();
    let failed_chat = "failed-worktree";
    client
        .call(
            zeron_rpc::methods::MUTATE,
            serde_json::json!({
                "op": "createChat",
                "chatId": failed_chat,
                "deviceId": core.device_id,
            }),
        )
        .await
        .unwrap();
    let failed_command = core
        .doc_host
        .queue_command(
            failed_chat,
            run_payload("failed-message", &repo_path, Some("space-worktree-run")),
        )
        .unwrap();
    wait_for(
        || {
            core.doc_host
                .open(failed_chat)
                .unwrap()
                .doc()
                .read_commands()
                .unwrap()
                .iter()
                .any(|command| {
                    command.id == failed_command && command.status == SessionCommandStatus::Applied
                })
        },
        "failed worktree handing its message back",
    )
    .await;
    let queue = core.doc_host.open(failed_chat).unwrap().doc().read_queue().unwrap();
    assert_eq!(queue.iter().map(|row| row.id.as_str()).collect::<Vec<_>>(), ["failed-message"]);
    let failed = core
        .project_actions
        .take_setup_handoff(&failed_command, failed_chat)
        .expect("failed worktree creation completes the UI handoff");
    core.shutdown().await;
    assert!(failed.setup_action.is_none());
    assert!(failed.setup_error.unwrap().contains("status 7"));
    assert_eq!(
        cwds.lock().unwrap().len(),
        3,
        "a failed worktree must not launch the agent"
    );
}

#[cfg(windows)]
#[tokio::test]
async fn worktree_location_supports_long_windows_files() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().canonicalize().unwrap();
    let repo = root.join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-b", "main"]);
    git(&repo, &["config", "user.email", "t@example.com"]);
    git(&repo, &["config", "user.name", "Test"]);
    git(&repo, &["config", "core.longpaths", "true"]);
    let relative = std::iter::repeat_n("nested folder 日本語", 18)
        .collect::<PathBuf>()
        .join("file.txt");
    std::fs::create_dir_all(repo.join(&relative).parent().unwrap()).unwrap();
    std::fs::write(repo.join(&relative), "long file").unwrap();
    std::fs::write(repo.join("README.md"), "hello").unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-m", "init"]);
    std::fs::write(
        repo.join(".git/hooks/post-checkout"),
        "#!/bin/sh\ntest -f README.md || exit 42\nprintf '%s\\n' \"$1\" \"$2\" \"$3\" >> hook-arguments\n",
    )
    .unwrap();
    git(&repo, &["config", "core.longpaths", "false"]);
    let destination = root.join("a".repeat(210 - root.to_string_lossy().encode_utf16().count()));
    let repos = zeron_engine::Repos::with_worktrees_root(
        &root.join("settings"),
        "test-device",
        root.join("default"),
    );
    repos
        .set_worktree_location_settings(zeron_proto::WorktreeLocationSettings {
            use_custom_directory: true,
            custom_directory: Some(destination.to_string_lossy().into_owned()),
        })
        .await
        .unwrap();
    let worktree = repos.create_worktree(&repo, "main").await.unwrap();
    let long_file = PathBuf::from(&worktree.path).join(&relative);
    assert!(long_file.to_string_lossy().encode_utf16().count() > 300);
    assert_eq!(std::fs::read_to_string(long_file).unwrap(), "long file");
    let hook_arguments =
        std::fs::read_to_string(PathBuf::from(&worktree.path).join("hook-arguments")).unwrap();
    let head = Command::new("git")
        .args(["rev-parse", "HEAD"])
        .current_dir(&repo)
        .output()
        .unwrap();
    assert!(head.status.success());
    let head = String::from_utf8(head.stdout).unwrap().trim().to_owned();
    assert_eq!(
        hook_arguments.lines().collect::<Vec<_>>(),
        ["0".repeat(head.len()), head, "1".into()]
    );
    assert!(!repo.join("hook-arguments").exists());
    assert_eq!(
        std::fs::read_to_string(PathBuf::from(&worktree.path).join("README.md")).unwrap(),
        "hello"
    );
    assert_eq!(
        repos
            .current_branch(std::path::Path::new(&worktree.path))
            .await
            .unwrap(),
        worktree.branch
    );
    assert!(repos.refs(&repo).await.unwrap().iter().any(|entry| {
        entry
            .worktree_path
            .as_ref()
            .is_some_and(|path| same_file::is_same_file(path, &worktree.path).unwrap_or(false))
    }));
    let config = Command::new("git")
        .args(["config", "--local", "core.longpaths"])
        .current_dir(&repo)
        .output()
        .unwrap();
    assert!(config.status.success());
    assert_eq!(String::from_utf8_lossy(&config.stdout).trim(), "false");
}

#[cfg(windows)]
#[tokio::test]
async fn worktree_location_rejects_unlaunchable_windows_destinations() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().canonicalize().unwrap();
    let default_root = root.join("default");
    let repos = zeron_engine::Repos::with_worktrees_root(
        &root.join("settings"),
        "test",
        default_root.clone(),
    );
    let mut destination = root.join("other disk");
    while destination.to_string_lossy().encode_utf16().count() < 300 {
        destination.push("long-folder-with-spaces 日本語");
    }
    let previous = repos.worktree_location_settings();
    let error = repos
        .set_worktree_location_settings(zeron_proto::WorktreeLocationSettings {
            use_custom_directory: true,
            custom_directory: Some(destination.to_string_lossy().into_owned()),
        })
        .await
        .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("too long to start tools on Windows"),
        "{error}"
    );
    assert!(!destination.exists(), "reject before creating the folder");
    assert_eq!(repos.worktree_location_settings(), previous);

    let repo = root.join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-b", "main"]);
    git(
        &repo,
        &[
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.com",
            "commit",
            "--allow-empty",
            "-m",
            "init",
        ],
    );
    let near_limit = root.join("a".repeat(250 - root.to_string_lossy().encode_utf16().count()));
    repos
        .set_worktree_location_settings(zeron_proto::WorktreeLocationSettings {
            use_custom_directory: true,
            custom_directory: Some(near_limit.to_string_lossy().into_owned()),
        })
        .await
        .unwrap();
    let error = repos.create_worktree(&repo, "main").await.unwrap_err();
    assert!(
        error
            .to_string()
            .contains("too long to start tools on Windows"),
        "{error}"
    );
    assert_eq!(std::fs::read_dir(&near_limit).unwrap().count(), 0);
    assert!(
        repos
            .branches(&repo)
            .await
            .unwrap()
            .iter()
            .all(|branch| !branch.starts_with("zeron/"))
    );
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn a_new_worktree_is_named_before_its_setup_which_runs_once_and_never_holds_the_agent_back() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.settings(&core, |s| s.setup_command = format!("{WAITS}; exit 3"));
    lab.send(&core, "first", Some(("quiet-harbour", Some("fix/tides"))));
    wait_for(|| lab.root.join("setup.runs").exists(), "setup").await;
    // The chat can already show which worktree is being set up.
    let chat = core.workspace.chat(CHAT).unwrap().unwrap();
    assert!(chat.cwd.unwrap().ends_with("/quiet-harbour"));
    assert_eq!(chat.branch.as_deref(), Some("fix/tides"));
    assert!(lab.ran_in().is_empty(), "the agent waits for its setup");
    std::fs::write(lab.root.join("go"), "").unwrap();
    wait_for(|| complete_assistant_count(&core) == 1, "the agent after a failed setup").await;
    assert_eq!(std::fs::read_to_string(lab.root.join("setup.runs")).unwrap(), "ran\n");

    // Moved to another checkout, the conversation goes with the chat.
    core.workspace.set_chat_cwd(CHAT, &lab.root.to_string_lossy()).unwrap();
    lab.send(&core, "second", None);
    wait_for(|| complete_assistant_count(&core) == 2, "the turn after the move").await;
    assert_eq!(lab.ran_in().last().unwrap(), &*lab.root.to_string_lossy());
    let entries = core.doc_host.open(CHAT).unwrap().doc().read_entries().unwrap();
    let reply = serde_json::to_string(entries.last().unwrap()).unwrap();
    assert!(reply.contains("moved to another checkout") && reply.contains("first"), "{reply}");
    core.shutdown().await;
}

/// A project with one commit, its engine, and a chat whose first message makes a worktree.
struct Lab {
    tmp: tempfile::TempDir,
    root: PathBuf,
    cwds: Arc<Mutex<Vec<String>>>,
}

impl Lab {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap().join("repo");
        std::fs::create_dir(&root).unwrap();
        git(&root, &["init", "-b", "main"]);
        git(&root, &["config", "user.email", "t@example.com"]);
        git(&root, &["config", "user.name", "Test"]);
        std::fs::write(root.join("README.md"), "hello\n").unwrap();
        git(&root, &["add", "."]);
        git(&root, &["commit", "-m", "init"]);
        Self { tmp, root, cwds: Default::default() }
    }

    /// The engine over this lab's data: the same again after a stop.
    async fn start(&self) -> EngineCore {
        let registry = HarnessRegistry::new();
        registry.register(Arc::new(RecordingHarness { cwds: self.cwds.clone() }));
        let core =
            EngineCore::assemble(&self.tmp.path().join("data"), Arc::new(registry), HarnessId::Mock, None).unwrap();
        if core.workspace.chat(CHAT).unwrap().is_none() {
            core.workspace.create_space("p", &core.device_id, &self.root.to_string_lossy(), None, true).unwrap();
            self.call(&core, zeron_rpc::methods::SET_WORKTREE_LOCATION_SETTINGS, serde_json::json!({
                "useCustomDirectory": true, "customDirectory": self.tmp.path().join("worktrees"),
            })).await;
            self.call(&core, zeron_rpc::methods::MUTATE, serde_json::json!({
                "op": "createChat", "chatId": CHAT, "spaceId": "p", "worktree": true,
            })).await;
            core.workspace.rename_chat(CHAT, "Titled").unwrap();
            self.settings(&core, |_| {});
        }
        core
    }

    async fn call(&self, core: &EngineCore, method: &str, params: serde_json::Value) -> serde_json::Value {
        zeron_rpc::memory_client(core.rpc_service()).call(method, params).await.unwrap()
    }

    fn settings(&self, core: &EngineCore, change: impl FnOnce(&mut zeron_proto::WorktreeSettings)) {
        let mut settings = zeron_proto::WorktreeSettings {
            dependencies: zeron_proto::WorktreeDependencyMode::Skip,
            ..Default::default()
        };
        change(&mut settings);
        core.repos.worktree_settings().save(&self.root, None, Some(settings)).unwrap();
    }

    fn send(&self, core: &EngineCore, id: &str, spec: Option<(&str, Option<&str>)>) {
        let mut payload = run_payload(id, &self.root.to_string_lossy(), Some("p"));
        if let SessionCommandPayload::Run { request, .. } = &mut payload {
            request.prompt = id.into();
            match spec {
                Some((name, branch)) => {
                    let wanted = request.worktree.as_mut().unwrap();
                    (wanted.name, wanted.branch) = (Some(name.into()), branch.map(Into::into));
                }
                None => request.worktree = None,
            }
        }
        core.doc_host.queue_command(CHAT, payload).unwrap();
    }

    fn queued(&self, core: &EngineCore) -> Vec<String> {
        let handle = core.doc_host.open(CHAT).unwrap();
        handle.doc().read_queue().unwrap().into_iter().map(|row| row.id).collect()
    }

    fn sent(&self, core: &EngineCore) -> Vec<String> {
        let handle = core.doc_host.open(CHAT).unwrap();
        let entries = handle.doc().read_entries().unwrap();
        entries.into_iter().filter(|e| e.role == MessageRole::User).map(|e| e.id).collect()
    }

    fn ran_in(&self) -> Vec<String> {
        self.cwds.lock().unwrap().clone()
    }

    fn worktrees(&self) -> usize {
        std::fs::read_dir(self.tmp.path().join("worktrees/repo")).map_or(0, Iterator::count)
    }

    fn git(&self, args: &[&str]) -> String {
        let out = Command::new("git").args(args).current_dir(&self.root).output().unwrap();
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_chat_whose_worktree_was_not_made_runs_nowhere_until_it_has_a_place() {
    let lab = Lab::new();
    lab.git(&["branch", "feat/tides"]);
    let core = lab.start().await;
    let chat = || core.workspace.chat(CHAT).unwrap().unwrap();
    assert_eq!((chat().cwd.as_deref(), chat().unplaced()), (None, Some("")), "nothing says main checkout");

    lab.send(&core, "first", Some(("quiet-harbour", Some("feat/tides"))));
    wait_for(|| lab.queued(&core) == ["first"], "the message to come back").await;
    let why = chat().unplaced().unwrap().to_owned();
    assert!(why.contains("feat/tides exists already"), "{why}");
    assert!(chat().cwd.is_none());

    // The bug: the next message ran in the project's own folder.
    lab.send(&core, "second", None);
    wait_for(|| lab.queued(&core).len() == 2, "the second message to come back").await;
    let sent_now = core.doc_host.send_queued_now(CHAT, "first").await;
    assert!(sent_now.is_err_and(|e| e.to_string().contains("Choose where it works")));
    // Nor does a side chat of it get there.
    lab.call(&core, zeron_rpc::methods::MUTATE, serde_json::json!({
        "op": "createChat", "chatId": "side", "spaceId": "p", "parentChatId": CHAT, "childKind": "side",
    })).await;
    assert!(core.workspace.chat("side").unwrap().unwrap().unplaced().is_some());
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(lab.ran_in(), Vec::<String>::new());
    assert_eq!((lab.worktrees(), lab.sent(&core).len()), (0, 0));
    core.shutdown().await;
    drop(core);

    // A restart changes nothing of it.
    let core = lab.start().await;
    assert_eq!(core.workspace.chat(CHAT).unwrap().unwrap().unplaced(), Some(&*why));
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(lab.ran_in(), Vec::<String>::new());

    // Sent again with a free branch, it gets its worktree.
    lab.send(&core, "third", Some(("quiet-harbour", Some("feat/tide-table"))));
    wait_for(|| !lab.ran_in().is_empty(), "the agent").await;
    assert!(lab.ran_in().iter().all(|place| place.ends_with("/quiet-harbour")));
    let chat = core.workspace.chat(CHAT).unwrap().unwrap();
    assert_eq!((chat.unplaced(), chat.branch.as_deref()), (None, Some("feat/tide-table")));
    core.shutdown().await;
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn every_way_a_worktree_can_fail_hands_the_message_back_and_leaves_nothing_behind() {
    use std::os::unix::fs::PermissionsExt;
    let lab = Lab::new();
    let core = lab.start().await;
    let why = || core.workspace.chat(CHAT).unwrap().unwrap().unplaced().unwrap_or_default().to_owned();
    let folder = lab.tmp.path().join("worktrees");
    std::fs::create_dir_all(&folder).unwrap();
    // (A folder of that name that isn't a worktree gives another name, as when it was shown.)
    let cases: [(&str, Option<&str>, &str); 5] = [
        ("full", None, "couldn't be made"), // (First: no folder of the project's there yet.)
        ("invalid", Some("not a branch"), "can't be a branch name"),
        ("base gone", None, "invalid reference"),
        ("create", None, "status 1. It said: no space left here"),
        ("elsewhere", None, "must create a linked worktree"),
    ];
    for (n, (case, branch, said)) in cases.into_iter().enumerate() {
        let id = format!("m{n}");
        let mut payload = run_payload(&id, &lab.root.to_string_lossy(), Some("p"));
        if let SessionCommandPayload::Run { request, .. } = &mut payload {
            let spec = request.worktree.as_mut().unwrap();
            spec.branch = branch.map(Into::into);
            if case == "base gone" {
                spec.base = "gone".into();
            }
        }
        let locked = case == "full";
        std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(if locked { 0o500 } else { 0o700 })).unwrap();
        lab.settings(&core, |s| {
            s.create_command = match case {
                "create" => "echo no space left here >&2; exit 1".into(),
                "elsewhere" => "true".into(),
                _ => String::new(),
            };
        });
        core.doc_host.queue_command(CHAT, payload).unwrap();
        wait_for(|| lab.queued(&core).contains(&id), case).await;
        assert!(why().contains(said), "{case}: {}", why());
        assert_eq!(lab.git(&["branch", "--format=%(refname:short)"]), "main", "{case}");
        assert_eq!(lab.git(&["worktree", "list"]).lines().count(), 1, "{case}");
    }
    assert_eq!(lab.ran_in(), Vec::<String>::new());
    // Given the main checkout by the person, it runs there.
    core.workspace.set_chat_cwd(CHAT, &lab.root.to_string_lossy()).unwrap();
    lab.send(&core, "placed", None);
    // (Those that came back follow it there, at once.)
    wait_for(|| !lab.ran_in().is_empty(), "the chosen place").await;
    assert!(lab.ran_in().iter().all(|place| *place == lab.root.to_string_lossy()));
    core.shutdown().await;
}

#[cfg(unix)]
const WAITS: &str = "echo ran >> \"$projectroot/setup.runs\"; while ! test -f \"$projectroot/go\"; do sleep .02; done";

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn a_message_waiting_for_its_setup_is_sent_once_after_a_restart() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.settings(&core, |s| s.setup_command = WAITS.into());
    lab.send(&core, "first", Some(("quiet-harbour", None)));
    let runs = || std::fs::read_to_string(lab.root.join("setup.runs")).unwrap_or_default().lines().count();
    wait_for(|| runs() == 1, "setup").await;
    core.shutdown().await;
    drop(core);

    // Nobody opens the chat: the engine takes it up by itself.
    let core = lab.start().await;
    wait_for(|| runs() == 2, "setup, again").await;
    assert_eq!(lab.ran_in(), Vec::<String>::new());
    // Sent again by hand meanwhile, it still goes once.
    core.doc_host.retry_delivery(CHAT).unwrap();
    std::fs::write(lab.root.join("go"), "").unwrap();
    wait_for(|| complete_assistant_count(&core) == 1, "the agent after the restart").await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(lab.ran_in().len(), 1);
    assert_eq!((lab.sent(&core), lab.worktrees()), (vec!["first".to_owned()], 1));
    core.shutdown().await;
    drop(core);
    let core = lab.start().await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!((lab.ran_in().len(), runs()), (1, 2), "nothing left to take up");
    core.shutdown().await;
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn a_stop_ends_the_setup_and_keeps_the_worktree_and_the_message() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.settings(&core, |s| s.setup_command = WAITS.into());
    lab.send(&core, "first", Some(("quiet-harbour", None)));
    wait_for(|| lab.root.join("setup.runs").exists(), "setup").await;
    core.doc_host.queue_command(CHAT, SessionCommandPayload::Interrupt {}).unwrap();
    wait_for(|| lab.queued(&core) == ["first"], "the message to come back").await;
    let chat = core.workspace.chat(CHAT).unwrap().unwrap();
    assert!(chat.cwd.as_deref().is_some_and(|cwd| cwd.ends_with("/quiet-harbour") && PathBuf::from(cwd).exists()));
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(lab.ran_in(), Vec::<String>::new(), "it wasn't sent");
    // Its next message prepares it after all: a Stop ends that too, and a
    // restart in the middle takes it up again.
    let runs = || std::fs::read_to_string(lab.root.join("setup.runs")).unwrap_or_default().lines().count();
    lab.send(&core, "second", None);
    wait_for(|| runs() == 2, "setup, again").await;
    core.doc_host.queue_command(CHAT, SessionCommandPayload::Interrupt {}).unwrap();
    wait_for(|| lab.queued(&core).iter().any(|row| row == "second"), "the second to come back").await;
    lab.send(&core, "third", None);
    wait_for(|| runs() == 3, "setup, a third time").await;
    core.shutdown().await;
    drop(core);
    let core = lab.start().await;
    wait_for(|| runs() == 4, "setup, after the restart").await;
    assert_eq!(lab.ran_in(), Vec::<String>::new());
    std::fs::write(lab.root.join("go"), "").unwrap();
    // The two that came back were still in the queue: they follow it, once each.
    wait_for(|| complete_assistant_count(&core) == 3, "the agent").await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(lab.ran_in(), vec![chat.cwd.unwrap(); 3]);
    assert_eq!((lab.sent(&core)[0].as_str(), lab.sent(&core).len(), runs()), ("third", 3, 4));
    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_chat_whose_worktree_is_gone_runs_nowhere_and_its_name_stays_taken() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.send(&core, "first", Some(("quiet-harbour", None)));
    wait_for(|| complete_assistant_count(&core) == 1, "first turn").await;
    let cwd = PathBuf::from(core.workspace.chat(CHAT).unwrap().unwrap().cwd.unwrap());
    core.repos.remove_worktree(&lab.root, &cwd, false, true).await.unwrap();
    assert!(!cwd.exists());
    for (id, folder) in [("second", &cwd), ("third", &lab.root)] {
        let mut payload = run_payload(id, &folder.to_string_lossy(), Some("p"));
        if let SessionCommandPayload::Run { request, .. } = &mut payload {
            request.worktree = None;
        }
        core.doc_host.queue_command(CHAT, payload).unwrap();
        wait_for(|| lab.queued(&core).iter().any(|row| row == id), "the message to come back").await;
    }
    assert_eq!(lab.ran_in().len(), 1);
    // Its branch went too, so only the chat still holds the name.
    let ask = async |name: &str| {
        lab.call(&core, "ProjectWorktrees", serde_json::json!({"spaceId": "p", "op": "propose", "name": name})).await
    };
    assert_eq!(ask("quiet-harbour").await["taken"], true);
    core.workspace.delete_chat(CHAT).unwrap();
    assert_eq!(ask("quiet-harbour").await["taken"], false);
    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_typed_branch_is_checked_before_sending() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.git(&["branch", "loose"]);
    let ask = async |branch: &str| {
        lab.call(&core, "ProjectWorktrees", serde_json::json!({"spaceId": "p", "op": "propose", "branch": branch})).await
            ["branchProblem"].clone()
    };
    assert_eq!(ask("feat/new").await, serde_json::Value::Null);
    assert_eq!(ask("no spaces").await["kind"], "invalid");
    let loose = ask("loose").await;
    assert_eq!((loose["kind"].as_str(), loose["checkout"].as_str()), (Some("exists"), None));
    assert_eq!(ask("main").await["checkout"], &*lab.root.to_string_lossy());
    core.shutdown().await;
}

#[cfg(unix)]
impl Lab {
    async fn pending_setup(&self, core: &EngineCore, message: &str) -> (String, String) {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
        loop {
            assert!(tokio::time::Instant::now() < deadline, "no setup decision");
            if let Some(path) = core.workspace.chat(CHAT).unwrap().unwrap().cwd {
                let snapshot = self.call(core, "GetWorktreeSettings", serde_json::json!({
                    "spaceId": "p", "chatId": CHAT, "checkoutPath": path,
                })).await;
                let pending = &snapshot["pendingSetup"];
                if let Some(id) = pending["attempt"].as_str() {
                    assert_eq!(pending["messageId"], message);
                    assert!(self.ran_in().is_empty() && self.sent(core).is_empty());
                    return (path, id.into());
                }
            }
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    }

    async fn decide(&self, core: &EngineCore, attempt: &str, choice: &str) -> bool {
        zeron_rpc::memory_client(core.rpc_service()).call("ProjectWorktrees", serde_json::json!({
            "spaceId": "p", "op": "resolveSetup", "chatId": CHAT, "attempt": attempt, "choice": choice,
        })).await.is_ok()
    }
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn required_setup_retries_the_original_send_once_in_place() {
    let lab = Lab::new();
    let core = lab.start().await;
    std::fs::write(lab.root.join("package.json"), "{}").unwrap();
    git(&lab.root, &["add", "package.json"]);
    git(&lab.root, &["commit", "-m", "package"]);
    lab.settings(&core, |s| {
        s.dependencies = zeron_proto::WorktreeDependencyMode::Install;
        s.install_command = "echo setup >> runs; test -f go".into();
    });
    lab.call(&core, "SaveWorktreeSettings", serde_json::json!({
        "spaceId": "p", "changes": { "requireSuccessfulSetup": true },
    })).await;
    // Older clients omit the project policy when saving a complete profile.
    let settings = core.repos.worktree_settings();
    let mut profile = settings.defaults(&lab.root).unwrap();
    profile.require_successful_setup = None;
    settings.save(&lab.root, None, Some(profile)).unwrap();
    lab.send(&core, "original prompt", Some(("quiet-harbour", None)));
    let (path, first) = lab.pending_setup(&core, "original prompt").await;
    assert!(lab.decide(&core, &first, "retry").await);
    let (again, second) = lab.pending_setup(&core, "original prompt").await;
    assert_eq!(path, again);
    assert!(!lab.decide(&core, &first, "startAnyway").await);
    std::fs::write(PathBuf::from(&path).join("go"), "").unwrap();
    assert!(lab.decide(&core, &second, "retry").await);
    assert!(!lab.decide(&core, &second, "retry").await);
    wait_for(|| complete_assistant_count(&core) == 1, "agent after successful setup").await;
    assert_eq!(std::fs::read_to_string(PathBuf::from(&path).join("runs")).unwrap(), "setup\nsetup\nsetup\n");
    assert_eq!(lab.ran_in(), [path]);
    assert_eq!(lab.sent(&core), ["original prompt"]);
    assert_eq!(lab.worktrees(), 1);
    core.shutdown().await;
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn required_setup_cancel_keeps_the_prompt_and_start_anyway_works_on_existing_checkout() {
    let lab = Lab::new();
    let core = lab.start().await;
    lab.settings(&core, |s| {
        s.require_successful_setup = Some(true);
        s.setup_command = "exit 1".into();
    });
    lab.send(&core, "first", Some(("quiet-harbour", None)));
    let (path, first) = lab.pending_setup(&core, "first").await;
    assert!(lab.decide(&core, &first, "cancel").await);
    wait_for(|| lab.queued(&core) == ["first"], "prompt handed back").await;
    assert!(lab.ran_in().is_empty());
    let handle = core.doc_host.open(CHAT).unwrap();
    handle.doc().remove_queued("first").unwrap();
    lab.send(&core, "second", None);
    let (again, second) = lab.pending_setup(&core, "second").await;
    assert_eq!(path, again);
    assert!(lab.decide(&core, &second, "startAnyway").await);
    wait_for(|| complete_assistant_count(&core) == 1, "agent after explicit bypass").await;
    assert_eq!(lab.ran_in(), [path]);
    assert_eq!(lab.sent(&core), ["second"]);
    core.shutdown().await;
}
