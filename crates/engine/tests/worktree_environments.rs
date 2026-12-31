#![cfg(unix)]
use std::{
    path::{Path, PathBuf},
    time::Duration,
};
use zeron_engine::{
    Repos, Terminals,
    project_terminals::ProjectTerminals,
    worktree_settings::{WorktreeSettingsStore, normalize},
};
use zeron_proto::*;

struct Fixture {
    temp: tempfile::TempDir,
    root: PathBuf,
    a: PathBuf,
    b: PathBuf,
    store: WorktreeSettingsStore,
}
impl Fixture {
    fn new() -> Self {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("project");
        let a = temp.path().join("a");
        let b = temp.path().join("b");
        for p in [&root, &a, &b] {
            std::fs::create_dir(p).unwrap();
        }
        let store = WorktreeSettingsStore::new(&temp.path().join("state"));
        Self {
            temp,
            root,
            a,
            b,
            store,
        }
    }
    fn settings(&self, mode: WorktreeEnvMode) -> WorktreeSettings {
        std::fs::write(self.root.join(".env.local"), b"TEST_VALUE=source\n").unwrap();
        WorktreeSettings {
            dependencies: WorktreeDependencyMode::Skip,
            env_files: vec![WorktreeEnvFile {
                path: ".env.local".into(),
                mode,
            }],
            ..Default::default()
        }
    }
    fn phase(&self, cwd: &Path) -> WorktreeSetupPhase {
        self.store
            .snapshot(
                &self.root,
                Some(cwd),
                vec![(cwd.to_string_lossy().into_owned(), "test".into())],
            )
            .unwrap()
            .worktrees
            .iter()
            .find(|t| Path::new(&t.path) == cwd)
            .unwrap()
            .state
            .phase
    }
}

fn startup_service(
    f: &Fixture,
    command: &str,
    readiness: &str,
    timeout: u64,
) -> (ProjectTerminals, Terminals) {
    let services = ProjectTerminals::open(&f.temp.path().join("profile")).unwrap();
    let terminals = Terminals::new();
    services
        .save(
            "project",
            &f.root,
            ProjectTerminalConfig {
                services: vec![ProjectTerminalService {
                    depends_on: None,
                    id: "databases".into(),
                    name: "Databases".into(),
                    command: command.into(),
                    directory: ".".into(),
                    restart_on_failure: false,
                    setup_prerequisite: Some(ProjectServiceReadiness {
                        command: readiness.into(),
                        timeout_seconds: timeout,
                    }),
                }],
            },
        )
        .unwrap();
    f.store
        .bind_project_services(services.clone(), terminals.clone());
    let mut settings = f.settings(WorktreeEnvMode::Copy);
    settings.setup_command = "printf setup >> prepared".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    (services, terminals)
}

#[tokio::test]
async fn startup_services_gate_setup_and_stay_shared_across_worktrees() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "echo $$ > database.pid; printf '%s' \"$DATABASE_MARKER\" > database.environment; sleep 0.3; touch database.ready; exec sleep 60",
        "test -f database.ready && test \"$DATABASE_MARKER\" = shared",
        10,
    );
    let mut defaults = f.store.defaults(&f.root).unwrap();
    defaults
        .variables
        .insert("DATABASE_MARKER".into(), "shared".into());
    f.store.save(&f.root, None, Some(defaults.clone())).unwrap();
    defaults
        .variables
        .insert("DATABASE_MARKER".into(), "checkout".into());
    f.store.save(&f.root, Some(&f.a), Some(defaults)).unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let cwd = f.a.clone();
    let prepare = tokio::spawn(async move { store.prepare(&root, &cwd, false).await });
    tokio::time::timeout(Duration::from_secs(5), async {
        while !f.root.join("database.pid").exists() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    assert!(
        !f.a.join(".env.local").exists(),
        "env copying must wait for the database too"
    );
    assert!(!f.a.join("prepared").exists());
    prepare.await.unwrap().unwrap();
    assert_eq!(
        services.snapshot("project", &f.root).unwrap().runs[0].readiness,
        Some(ServiceReadinessState::Ready)
    );
    let first = services.snapshot("project", &f.root).unwrap().runs[0]
        .terminal
        .clone()
        .unwrap()
        .id;
    f.store.prepare(&f.root, &f.b, false).await.unwrap();
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    config.services.push(ProjectTerminalService {
        depends_on: None,
        id: "backend".into(),
        name: "Backend".into(),
        command: "test -f \"$ZERON_PROJECT_ROOT/database.ready\" && exec sleep 60".into(),
        directory: ".".into(),
        restart_on_failure: false,
        setup_prerequisite: None,
    });
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    services
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.a, None, "start",
        )
        .await
        .unwrap();
    let second = services
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.b, None, "activate",
        )
        .await
        .unwrap();
    assert_eq!(
        second
            .runs
            .iter()
            .find(|r| r.service_id == "databases")
            .unwrap()
            .terminal
            .as_ref()
            .unwrap()
            .id,
        first
    );
    assert!(
        second
            .runs
            .iter()
            .any(|r| r.service_id == "backend" && r.status == ProjectTerminalStatus::Running)
    );
    assert!(!f.b.join("database.pid").exists());
    assert_eq!(
        std::fs::read_to_string(f.root.join("database.environment")).unwrap(),
        "shared"
    );
    assert_eq!(
        std::fs::read_to_string(f.a.join("prepared")).unwrap(),
        "setup"
    );
    assert_eq!(
        std::fs::read_to_string(f.b.join("prepared")).unwrap(),
        "setup"
    );
    let worktree_stopped = services
        .control_checkout(&terminals, &f.store, "project", &f.root, &f.b, None, "stop-worktree")
        .await.unwrap();
    let database = worktree_stopped.runs.iter().find(|r| r.service_id == "databases").unwrap();
    assert_eq!(database.status, ProjectTerminalStatus::Running);
    assert_eq!(database.terminal.as_ref().unwrap().id, first);
    assert_eq!(worktree_stopped.runs.iter().find(|r| r.service_id == "backend").unwrap().status,
        ProjectTerminalStatus::Stopped);
    // Removing a worktree stops only that worktree's processes.
    services.stop_checkout(&f.root, &f.b).unwrap();
    let database = services
        .snapshot("project", &f.root)
        .unwrap()
        .runs
        .into_iter()
        .find(|r| r.service_id == "databases")
        .unwrap();
    assert_eq!(database.status, ProjectTerminalStatus::Running);
    assert_eq!(database.terminal.unwrap().id, first);
    assert_eq!(database.readiness, Some(ServiceReadinessState::Ready));
    let restarted = services.control_checkout(
        &terminals, &f.store, "project", &f.root, &f.b, None, "start",
    ).await.unwrap();
    assert_eq!(restarted.runs.iter().find(|r| r.service_id == "databases").unwrap()
        .terminal.as_ref().unwrap().id, first);
    assert_eq!(restarted.runs.iter().find(|r| r.service_id == "backend").unwrap().status,
        ProjectTerminalStatus::Running);
    let stopped = services
        .control_checkout(&terminals, &f.store, "project", &f.root, &f.b, None, "stop")
        .await
        .unwrap();
    assert!(
        stopped
            .runs
            .iter()
            .all(|r| r.status == ProjectTerminalStatus::Stopped)
    );
    let main = services
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.root, None, "activate",
        )
        .await
        .unwrap();
    assert!(
        main.runs
            .iter()
            .any(|r| r.service_id == "databases" && r.status == ProjectTerminalStatus::Running)
    );
    services.shutdown();
}

#[tokio::test]
async fn startup_service_failure_and_timeout_block_worktree_setup() {
    for (command, timeout) in [("exit 23", 5), ("exec sleep 60", 1)] {
        let f = Fixture::new();
        let (services, _) = startup_service(&f, command, "false", timeout);
        let error = f
            .store
            .prepare(&f.root, &f.a, false)
            .await
            .unwrap_err()
            .to_string();
        assert!(error.contains("Databases"), "{error}");
        assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Failed);
        let run = services
            .snapshot("project", &f.root)
            .unwrap()
            .runs
            .remove(0);
        if timeout == 1 {
            assert_eq!(run.status, ProjectTerminalStatus::Running);
            assert_eq!(run.readiness, Some(ServiceReadinessState::NotReady));
            assert!(run.message.unwrap().contains("not ready after 1 seconds"));
        } else {
            assert_eq!(run.status, ProjectTerminalStatus::Failed);
            assert_eq!(run.readiness, None);
        }
        assert!(!f.a.join("prepared").exists());
        assert!(!f.a.join(".env.local").exists());
        services.shutdown();
    }
}

#[tokio::test]
async fn cancelling_startup_readiness_stops_its_check_and_blocks_setup() {
    let f = Fixture::new();
    let (services, _) = startup_service(
        &f,
        "exec sleep 60",
        "echo $$ > readiness.pid; exec sleep 60",
        120,
    );
    let store = f.store.clone();
    let root = f.root.clone();
    let cwd = f.a.clone();
    let prepare = tokio::spawn(async move { store.prepare(&root, &cwd, false).await });
    tokio::time::timeout(Duration::from_secs(5), async {
        while !f.root.join("readiness.pid").exists() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    f.store.cancel(&f.a).unwrap();
    assert!(
        prepare
            .await
            .unwrap()
            .unwrap_err()
            .to_string()
            .contains("cancelled")
    );
    assert!(!f.a.join("prepared").exists());
    let pid = std::fs::read_to_string(f.root.join("readiness.pid")).unwrap();
    #[cfg(target_os = "linux")]
    assert!(
        !Path::new(&format!("/proc/{}", pid.trim())).exists(),
        "readiness processes must stop on cancellation"
    );
    services.shutdown();
}

#[tokio::test]
async fn sending_again_reuses_prepared_worktree_but_recovers_stopped_infrastructure() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "touch database.ready; exec sleep 60",
        "printf x >> database.checks; test -f database.ready",
        10,
    );
    f.store.remember(&f.root, &f.a, "zeron/test", "zeron/").unwrap();
    f.store.prepare_managed(&f.root, &f.a).await.unwrap();
    let checks = std::fs::read(f.root.join("database.checks")).unwrap();
    let log = f.store.log(&f.root, &f.a).unwrap();
    for _ in 0..3 {
        f.store.prepare_managed(&f.root, &f.a).await.unwrap();
        assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Ready);
    }
    assert_eq!(std::fs::read(f.root.join("database.checks")).unwrap(), checks);
    assert_eq!(f.store.log(&f.root, &f.a).unwrap(), log);
    services.control_checkout(&terminals, &f.store, "project", &f.root, &f.a,
        Some("databases"), "stop").await.unwrap();
    std::fs::remove_file(f.root.join("database.ready")).unwrap();
    f.store.prepare_managed(&f.root, &f.a).await.unwrap();
    assert!(std::fs::read(f.root.join("database.checks")).unwrap().len() > checks.len());
    assert_eq!(std::fs::read_to_string(f.a.join("prepared")).unwrap(), "setup");
    services.shutdown();
}

#[tokio::test]
async fn a_ready_chat_does_not_wait_for_another_worktrees_setup() {
    let f = Fixture::new();
    let (services, _) = startup_service(&f, "exec sleep 60", "true", 10);
    for (path, branch) in [(&f.a, "zeron/a"), (&f.b, "zeron/b")] {
        f.store.remember(&f.root, path, branch, "zeron/").unwrap();
    }
    f.store.prepare_managed(&f.root, &f.a).await.unwrap();
    let mut settings = f.store.defaults(&f.root).unwrap();
    settings.setup_command = r#"touch "$ZERON_PROJECT_ROOT/other.started"; while ! test -f "$ZERON_PROJECT_ROOT/other.release"; do sleep .02; done"#.into();
    f.store.save(&f.root, Some(&f.b), Some(settings)).unwrap();
    let store = f.store.clone();
    let (root, checkout) = (f.root.clone(), f.b.clone());
    let preparing = tokio::spawn(async move { store.prepare_managed(&root, &checkout).await });
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while !f.root.join("other.started").exists() {
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let ready = tokio::time::timeout(Duration::from_secs(2), f.store.prepare_managed(&f.root, &f.a)).await;
    std::fs::write(f.root.join("other.release"), "continue").unwrap();
    preparing.await.unwrap().unwrap();
    services.shutdown();
    ready.expect("the ready chat joined another checkout's setup queue").unwrap();
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Ready);
}

#[tokio::test]
async fn returning_to_the_selected_checkout_reuses_ready_services() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "touch database.ready; exec sleep 60",
        "printf x >> database.checks; test -f database.ready",
        10,
    );
    for checkout in [&f.a, &f.b] {
        services.control_checkout(&terminals, &f.store, "project", &f.root, checkout,
            None, "activate").await.unwrap();
        let checks = std::fs::read(f.root.join("database.checks")).unwrap();
        services.control_checkout(&terminals, &f.store, "project", &f.root, checkout,
            None, "activate").await.unwrap();
        assert_eq!(std::fs::read(f.root.join("database.checks")).unwrap(), checks);
        assert_eq!(f.phase(checkout), WorktreeSetupPhase::Ready);
    }
    let before = std::fs::read(f.root.join("database.checks")).unwrap().len();
    let mut settings = f.store.defaults(&f.root).unwrap();
    settings.variables.insert("CHANGED".into(), "yes".into());
    f.store.save(&f.root, None, Some(settings)).unwrap();
    services.control_checkout(&terminals, &f.store, "project", &f.root, &f.b,
        None, "activate").await.unwrap();
    assert!(std::fs::read(f.root.join("database.checks")).unwrap().len() > before);
    services.shutdown();
}

#[tokio::test]
async fn changing_a_database_check_invalidates_prepared_dispatch_readiness() {
    let f = Fixture::new();
    let (services, _) = startup_service(&f, "exec sleep 60", "true", 1);
    f.store.remember(&f.root, &f.a, "zeron/test", "zeron/").unwrap();
    f.store.prepare_managed(&f.root, &f.a).await.unwrap();
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    config.services[0].setup_prerequisite.as_mut().unwrap().command = "false".into();
    services.save("project", &f.root, config).unwrap();
    assert!(f.store.prepare_managed(&f.root, &f.a).await.is_err());
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Failed);
    services.shutdown();
}

#[tokio::test]
async fn prepared_worktree_restarts_stopped_infrastructure_without_rerunning_setup() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "touch database.ready; exec sleep 60",
        "test -f database.ready",
        10,
    );
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    let before = services.snapshot("project", &f.root).unwrap().runs[0]
        .terminal
        .clone()
        .unwrap()
        .id;
    services
        .control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.a,
            Some("databases"),
            "stop",
        )
        .await
        .unwrap();
    std::fs::remove_file(f.root.join("database.ready")).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    let after = services.snapshot("project", &f.root).unwrap().runs[0]
        .terminal
        .clone()
        .unwrap()
        .id;
    assert_ne!(before, after);
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    config.services[0].setup_prerequisite = Some(ProjectServiceReadiness {
        command: "false".into(),
        timeout_seconds: 1,
    });
    services.save("project", &f.root, config).unwrap();
    assert!(f.store.prepare(&f.root, &f.a, false).await.is_err());
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Failed);
    services.save("project", &f.root, ProjectTerminalConfig::default()).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Ready);
    assert_eq!(
        std::fs::read_to_string(f.a.join("prepared")).unwrap(),
        "setup"
    );
    services.shutdown();
}

#[tokio::test]
async fn independent_env_copies_preserve_edits_and_settings_survive_restart() {
    let f = Fixture::new();
    f.store
        .save(&f.root, None, Some(f.settings(WorktreeEnvMode::Copy)))
        .unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    f.store.prepare(&f.root, &f.b, false).await.unwrap();
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=edited\n").unwrap();
    std::fs::write(f.root.join(".env.local"), b"TEST_VALUE=source_changed\n").unwrap();
    f.store.prepare(&f.root, &f.a, true).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join(".env.local")).unwrap(),
        b"TEST_VALUE=edited\n"
    );
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=source\n"
    );
    let reopened = WorktreeSettingsStore::new(&f.temp.path().join("state"));
    assert!(reopened.is_prepared(&f.root, &f.a).unwrap());
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(
        std::fs::metadata(f.a.join(".env.local"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
}

#[tokio::test]
async fn follow_moves_latest_edits_both_directions_and_keeps_a_destination_backup() {
    let f = Fixture::new();
    f.store
        .save(&f.root, None, Some(f.settings(WorktreeEnvMode::Follow)))
        .unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=from_a\n").unwrap();
    std::fs::write(f.b.join(".env.local"), b"TEST_VALUE=old_b\n").unwrap();
    f.store.activate(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=from_a\n"
    );
    std::fs::write(f.b.join(".env.local"), b"TEST_VALUE=from_b\n").unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join(".env.local")).unwrap(),
        b"TEST_VALUE=from_b\n"
    );
    f.store.cleanup(&f.root, &f.b).await.unwrap(); // inactive cleanup cannot overwrite latest active edits
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=latest_a\n").unwrap();
    f.store.activate(&f.root, &f.root).await.unwrap();
    assert_eq!(
        std::fs::read(f.root.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest_a\n"
    );
    let backups = f
        .temp
        .path()
        .join("state/worktree-environments/env-backups");
    assert!(std::fs::read_dir(backups).unwrap().count() >= 2);
}

#[tokio::test]
async fn named_follow_profiles_do_not_mix_env_edits() {
    let f = Fixture::new();
    let config = f.settings(WorktreeEnvMode::Follow);
    f.store.save(&f.root, None, Some(config.clone())).unwrap();
    let mut other = config;
    other.env_profile = "other".into();
    f.store.save(&f.root, Some(&f.b), Some(other)).unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=first_profile\n").unwrap();
    f.store.activate(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=source\n"
    );
    f.store.activate(&f.root, &f.a).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join(".env.local")).unwrap(),
        b"TEST_VALUE=first_profile\n"
    );
}

#[tokio::test]
async fn link_shares_env_and_install_hook_receives_the_right_checkout() {
    let f = Fixture::new();
    let mut settings = f.settings(WorktreeEnvMode::Link);
    settings.dependencies = WorktreeDependencyMode::Install;
    settings.install_command = "printf '%s' \"$ZERON_CHECKOUT_ROOT\" > install.marker".into();
    settings.setup_command =
        "test -f install.marker && printf '%s' \"$APP_NAME\" > setup.marker".into();
    settings
        .variables
        .insert("APP_NAME".into(), "test_app".into());
    std::fs::write(f.a.join("package.json"), "{}").unwrap();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert!(
        std::fs::symlink_metadata(f.a.join(".env.local"))
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert_eq!(
        std::fs::read_to_string(f.a.join("install.marker")).unwrap(),
        f.a.to_string_lossy()
    );
    assert_eq!(
        std::fs::read(f.a.join("setup.marker")).unwrap(),
        b"test_app"
    );
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=linked\n").unwrap();
    assert_eq!(
        std::fs::read(f.root.join(".env.local")).unwrap(),
        b"TEST_VALUE=linked\n"
    );
    f.store.prepare(&f.root, &f.a, true).await.unwrap();
}

#[tokio::test]
async fn dependency_copy_keeps_relative_executable_links_and_is_independent() {
    let f = Fixture::new();
    let nm = f.root.join("node_modules");
    std::fs::create_dir_all(nm.join(".bin")).unwrap();
    std::fs::create_dir(nm.join("package")).unwrap();
    std::fs::write(nm.join("package/cli"), "first").unwrap();
    std::os::unix::fs::symlink("../package/cli", nm.join(".bin/tool")).unwrap();
    let settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Copy,
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings)).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    std::fs::write(nm.join("package/cli"), "second").unwrap();
    assert_eq!(
        std::fs::read_to_string(f.a.join("node_modules/.bin/tool")).unwrap(),
        "first"
    );
}

#[tokio::test]
async fn overrides_and_inheritance_change_only_the_selected_worktree() {
    let f = Fixture::new();
    let defaults = f.settings(WorktreeEnvMode::Copy);
    f.store.save(&f.root, None, Some(defaults.clone())).unwrap();
    let mut override_ = defaults.clone();
    override_.variables.insert("APP_PORT".into(), "4101".into());
    f.store
        .save(&f.root, Some(&f.a), Some(override_.clone()))
        .unwrap();
    assert_eq!(f.store.effective(&f.root, &f.a).unwrap(), override_);
    assert_eq!(f.store.effective(&f.root, &f.b).unwrap(), defaults);
    f.store.save(&f.root, Some(&f.a), None).unwrap();
    assert_eq!(f.store.effective(&f.root, &f.a).unwrap(), defaults);
    let mut parallel = defaults;
    parallel.service_mode = WorktreeServiceMode::Parallel;
    f.store.save(&f.root, None, Some(parallel)).unwrap();
    assert!(
        f.store
            .save(
                &f.root,
                Some(&f.a),
                Some(f.settings(WorktreeEnvMode::Follow))
            )
            .is_err()
    );
}

#[tokio::test]
async fn failed_setup_is_visible_retryable_and_success_is_idempotent() {
    let f = Fixture::new();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        setup_command: "test -f allow.setup && printf 'done\\n' >> setup.count".into(),
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    assert!(f.store.prepare(&f.root, &f.a, false).await.is_err());
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Failed);
    std::fs::write(f.a.join("allow.setup"), "").unwrap();
    f.store.prepare(&f.root, &f.a, true).await.unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert_eq!(
        std::fs::read_to_string(f.a.join("setup.count"))
            .unwrap()
            .lines()
            .count(),
        1
    );
    settings.branch_prefix = "custom/".into();
    settings.service_mode = WorktreeServiceMode::Parallel;
    f.store.save(&f.root, None, Some(settings)).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert_eq!(
        std::fs::read_to_string(f.a.join("setup.count"))
            .unwrap()
            .lines()
            .count(),
        1,
        "cosmetic and service settings must not reinstall dependencies"
    );
}

#[tokio::test]
async fn setup_output_keeps_recent_errors_and_retry_output_after_reaching_the_limit() {
    let f = Fixture::new();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        setup_command: "head -c 300000 /dev/zero | tr '\\000' x; printf '\\nLATEST_SETUP_ERROR\\n'; exit 7".into(),
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    assert!(f.store.prepare(&f.root, &f.a, false).await.is_err());
    let output = f.store.log(&f.root, &f.a).unwrap();
    assert!(output.contains("LATEST_SETUP_ERROR"));
    assert!(output.len() <= 256 * 1024);
    settings.setup_command = "printf 'RETRY_SUCCEEDED\\n'".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    f.store.prepare(&f.root, &f.a, true).await.unwrap();
    assert!(f.store.log(&f.root, &f.a).unwrap().contains("RETRY_SUCCEEDED"));
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Ready);
}

#[tokio::test]
async fn cancelling_setup_terminates_its_child_and_records_interruption() {
    let f = Fixture::new();
    let settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        setup_command: "/bin/sh -c 'echo $$ > setup.pid; exec sleep 60'".into(),
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings)).unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let cwd = f.a.clone();
    let setup = tokio::spawn(async move { store.prepare(&root, &cwd, false).await });
    let pid = wait_pid(&f.a.join("setup.pid")).await;
    f.store.cancel(&f.a).unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(8), setup)
            .await
            .unwrap()
            .unwrap()
            .is_err()
    );
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Interrupted);
    assert_dead(pid).await;
}

#[tokio::test]
async fn timeout_stops_workflow_processes_and_does_not_claim_ready() {
    let f = Fixture::new();
    let settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        setup_command: "/bin/sh -c 'echo $$ > setup.pid; exec sleep 60'".into(),
        command_timeout_seconds: 1,
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings)).unwrap();
    assert!(f.store.prepare(&f.root, &f.a, false).await.is_err());
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Failed);
    assert_dead(wait_pid(&f.a.join("setup.pid")).await).await;
}

#[tokio::test]
async fn unsafe_paths_and_existing_symlinks_are_preserved() {
    let f = Fixture::new();
    let mut config = f.settings(WorktreeEnvMode::Copy);
    config.env_files[0].path = "../outside.env".into();
    assert!(normalize(config).is_err());
    let outside = f.temp.path().join("outside.env");
    std::fs::write(&outside, "preserve").unwrap();
    std::os::unix::fs::symlink(&outside, f.a.join(".env.local")).unwrap();
    f.store
        .save(&f.root, None, Some(f.settings(WorktreeEnvMode::Copy)))
        .unwrap();
    assert!(f.store.prepare(&f.root, &f.a, false).await.is_err());
    assert_eq!(std::fs::read_to_string(outside).unwrap(), "preserve");
}

fn git(root: &Path, args: &[&str]) -> String {
    let out = std::process::Command::new("git")
        .arg("-C")
        .arg(root)
        .args(["-c", "commit.gpgsign=false"])
        .args(args)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).trim().into()
}

#[tokio::test]
async fn custom_prefix_survives_title_rename_and_delete_preserves_a_user_branch() {
    let f = Fixture::new();
    git(&f.root, &["init", "-b", "main"]);
    git(&f.root, &["config", "user.name", "Test"]);
    git(&f.root, &["config", "user.email", "test@example.invalid"]);
    std::fs::write(f.root.join("README"), "test").unwrap();
    git(&f.root, &["add", "README"]);
    git(&f.root, &["commit", "-m", "initial"]);
    let repos = Repos::with_worktrees_root(
        &f.temp.path().join("repos"),
        "test-device",
        f.temp.path().join("worktrees"),
    );
    repos
        .worktree_settings()
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                branch_prefix: "iiroan/".into(),
                dependencies: WorktreeDependencyMode::Skip,
                ..Default::default()
            }),
        )
        .unwrap();
    let wt = repos.create_worktree(&f.root, "main").await.unwrap();
    assert!(wt.branch.starts_with("iiroan/"));
    let renamed = repos
        .rename_worktree_branch(Path::new(&wt.path), &wt.branch, "Improve setup")
        .await
        .unwrap();
    assert_eq!(renamed, "iiroan/improve-setup");
    git(Path::new(&wt.path), &["switch", "-c", "my-own-branch"]);
    repos
        .delete_worktree(&f.root, Path::new(&wt.path))
        .await
        .unwrap();
    assert_eq!(
        git(&f.root, &["branch", "--list", "my-own-branch"]),
        "my-own-branch"
    );
    assert!(repos.delete_worktree(&f.root, &f.root).await.is_err());
}

fn svc() -> ProjectTerminalConfig {
    ProjectTerminalConfig{services:vec![ProjectTerminalService{depends_on:None,id:"backend".into(),name:"Backend".into(),command:"/bin/sh -c 'echo $$ > service.pid; echo \"$TEST_PORT\" > port.marker; exec sleep 60'".into(),directory:".".into(),restart_on_failure:false,setup_prerequisite:None}]}
}

#[tokio::test]
async fn exclusive_handoff_stops_old_process_before_start_and_parallel_keeps_separate_groups() {
    let f = Fixture::new();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        ..Default::default()
    };
    settings.variables.insert("TEST_PORT".into(), "4100".into());
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    let profiles = ProjectTerminals::open(&f.temp.path().join("services")).unwrap();
    let terminals = Terminals::new();
    profiles.save("project", &f.root, svc()).unwrap();
    let a = profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.a, None, "start",
        )
        .await
        .unwrap();
    let first = wait_pid(&f.a.join("service.pid")).await;
    let same = profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.a, None, "start",
        )
        .await
        .unwrap();
    assert_eq!(
        a.runs, same.runs,
        "two sessions in the same checkout reuse services"
    );
    let b = profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.b, None, "activate",
        )
        .await
        .unwrap();
    assert!(
        b.runs
            .iter()
            .any(|r| r.status == ProjectTerminalStatus::Running)
    );
    assert_dead(first).await;
    let second = wait_pid(&f.b.join("service.pid")).await;
    assert_eq!(
        std::fs::read_to_string(f.b.join("port.marker"))
            .unwrap()
            .trim(),
        "4100"
    );
    settings.service_mode = WorktreeServiceMode::Parallel;
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    let mut a_settings = settings;
    a_settings
        .variables
        .insert("TEST_PORT".into(), "4101".into());
    f.store.save(&f.root, Some(&f.a), Some(a_settings)).unwrap();
    profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.a, None, "start",
        )
        .await
        .unwrap();
    let parallel = wait_new_pid(&f.a.join("service.pid"), first).await;
    assert!(process_alive(second));
    assert_ne!(parallel, second);
    assert_eq!(
        std::fs::read_to_string(f.a.join("port.marker"))
            .unwrap()
            .trim(),
        "4101"
    );
    profiles
        .control_checkout(&terminals, &f.store, "project", &f.root, &f.a, None, "stop")
        .await
        .unwrap();
    assert_dead(parallel).await;
    assert!(process_alive(second));
    profiles.shutdown();
    assert_dead(second).await;
}

async fn wait_pid(path: &Path) -> i32 {
    wait_new_pid(path, 0).await
}
async fn wait_new_pid(path: &Path, old: i32) -> i32 {
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if let Some(pid) = std::fs::read_to_string(path)
                .ok()
                .and_then(|s| s.trim().parse::<i32>().ok())
                && pid != old
            {
                break pid;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap()
}
fn process_alive(pid: i32) -> bool {
    std::fs::read_to_string(format!("/proc/{pid}/stat"))
        .is_ok_and(|s| !s.rsplit_once(')').unwrap().1.trim().starts_with('Z'))
}
async fn assert_dead(pid: i32) {
    tokio::time::timeout(Duration::from_secs(7), async {
        while process_alive(pid) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("child terminated and released its resources");
}

#[tokio::test]
async fn dropped_setup_recovers_as_interrupted_and_can_be_retried() {
    let f = Fixture::new();
    f.store
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                setup_command: "/bin/sh -c 'echo $$ > setup.pid; exec sleep 60'".into(),
                ..Default::default()
            }),
        )
        .unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let checkout = f.a.clone();
    let task = tokio::spawn(async move { store.prepare(&root, &checkout, false).await });
    let pid = wait_pid(&f.a.join("setup.pid")).await;
    task.abort();
    let _ = task.await;
    assert_dead(pid).await;
    let reopened = WorktreeSettingsStore::new(&f.temp.path().join("state"));
    let snapshot = reopened.snapshot(&f.root, Some(&f.a), vec![]).unwrap();
    assert!(
        snapshot
            .worktrees
            .iter()
            .any(|t| t.state.phase == WorktreeSetupPhase::Interrupted)
    );
    reopened
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                setup_command: "printf 'recovered' > setup.marker".into(),
                ..Default::default()
            }),
        )
        .unwrap();
    reopened.prepare(&f.root, &f.a, true).await.unwrap();
    assert_eq!(
        std::fs::read_to_string(f.a.join("setup.marker")).unwrap(),
        "recovered"
    );
}

#[tokio::test]
async fn project_root_workflows_get_checkout_context_and_activation_only_runs_on_switch() {
    let f = Fixture::new();
    f.store.save(&f.root,None,Some(WorktreeSettings{dependencies:WorktreeDependencyMode::Skip,commands_in_project:true,setup_command:"test \"$PWD\" = \"$ZERON_PROJECT_ROOT\" && test \"$CODEX_WORKTREE_PATH\" = \"$ZERON_CHECKOUT_ROOT\" && printf 'prepared' > \"$ZERON_CHECKOUT_ROOT/setup.marker\"".into(),activate_command:"printf '%s\\n' \"$ZERON_CHECKOUT_ROOT\" >> activations.log".into(),cleanup_command:"test -d \"$ZERON_CHECKOUT_ROOT\" && printf 'cleaned' > \"$ZERON_CHECKOUT_ROOT/cleanup.marker\"".into(),..Default::default()})).unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    f.store.activate(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read_to_string(f.root.join("activations.log"))
            .unwrap()
            .lines()
            .count(),
        2
    );
    f.store.cleanup(&f.root, &f.a).await.unwrap();
    assert_eq!(
        std::fs::read_to_string(f.a.join("cleanup.marker")).unwrap(),
        "cleaned"
    );
}

#[tokio::test]
async fn rpc_worktree_settings_are_project_scoped_and_service_polls_do_not_activate() {
    use std::sync::Arc;
    use zeron_rpc::methods;
    let f = Fixture::new();
    git(&f.root, &["init", "-b", "main"]);
    std::fs::write(f.root.join("README"), "test").unwrap();
    git(&f.root, &["add", "README"]);
    git(
        &f.root,
        &[
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "commit",
            "-m",
            "initial",
        ],
    );
    std::fs::remove_dir(&f.a).unwrap();
    git(
        &f.root,
        &["worktree", "add", "--detach", f.a.to_str().unwrap(), "HEAD"],
    );
    let core = zeron_engine::EngineCore::assemble_with_profile(
        zeron_engine::EngineProfile::local(&f.temp.path().join("engine")).unwrap(),
        Arc::new(zeron_engine::HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_space(
            "project",
            &core.device_id,
            f.root.to_str().unwrap(),
            None,
            true,
        )
        .unwrap();
    core.workspace
        .create_chat(
            "agent",
            Some("project"),
            Some(&core.device_id),
            None,
            Some(f.a.to_string_lossy().into_owned()),
        )
        .unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    let config = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        ..Default::default()
    };
    let saved: WorktreeSettingsSnapshot = client
        .call_as(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","settings":config}),
        )
        .await
        .unwrap();
    assert!(saved.checkout.is_none());
    assert!(saved.worktrees.iter().any(|t| Path::new(&t.path) == f.a));
    assert!(
        client
            .call(
                methods::SAVE_WORKTREE_SETTINGS,
                serde_json::json!({"spaceId":"project","checkoutPath":f.b,"settings":config})
            )
            .await
            .is_err()
    );
    let local: WorktreeSettingsSnapshot = client
        .call_as(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","checkoutPath":f.a,"settings":config}),
        )
        .await
        .unwrap();
    assert!(local.has_overrides);
    let cfg = svc();
    client
        .call(
            methods::SAVE_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project","config":cfg}),
        )
        .await
        .unwrap();
    let root: ProjectTerminalsSnapshot = client
        .call_as(
            methods::GET_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project"}),
        )
        .await
        .unwrap();
    assert_eq!(root.config, cfg);
    let poll: ProjectTerminalsSnapshot = client
        .call_as(
            methods::GET_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project","chatId":"agent"}),
        )
        .await
        .unwrap();
    assert_eq!(poll.checkout.as_deref(), f.a.to_str());
    assert!(poll.runs.is_empty());
    assert!(
        !core
            .repos
            .worktree_settings()
            .is_prepared(&f.root, &f.a)
            .unwrap(),
        "polling must not prepare or activate a checkout"
    );
    let prepared: WorktreeSettingsSnapshot = client
        .call_as(
            methods::PREPARE_WORKTREE,
            serde_json::json!({"spaceId":"project","checkoutPath":f.a}),
        )
        .await
        .unwrap();
    assert!(
        prepared
            .worktrees
            .iter()
            .any(|t| t.state.phase == WorktreeSetupPhase::Ready)
    );
    core.shutdown().await;
}

#[tokio::test]
async fn preparing_again_preserves_the_active_follow_environment() {
    let f = Fixture::new();
    let mut settings = f.settings(WorktreeEnvMode::Follow);
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=latest\n").unwrap();
    settings.setup_command = "printf done > setup.marker".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    f.store.prepare(&f.root, &f.a, true).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest\n"
    );
    f.store.prepare(&f.root, &f.b, false).await.unwrap();
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest\n"
    );
}

#[tokio::test]
async fn independent_install_rejects_a_previously_shared_dependency_link() {
    let f = Fixture::new();
    std::fs::create_dir(f.root.join("node_modules")).unwrap();
    std::fs::write(f.root.join("node_modules/sentinel"), "preserve").unwrap();
    std::fs::write(f.a.join("package.json"), "{}").unwrap();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Link,
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    settings.dependencies = WorktreeDependencyMode::Install;
    settings.install_command = "printf changed > node_modules/sentinel".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    assert!(f.store.prepare(&f.root, &f.a, true).await.is_err());
    assert_eq!(
        std::fs::read_to_string(f.root.join("node_modules/sentinel")).unwrap(),
        "preserve"
    );
}

#[tokio::test]
async fn engine_shutdown_cancels_an_activation_workflow_and_rejects_new_setup() {
    let f = Fixture::new();
    f.store
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                activate_command: "/bin/sh -c 'echo $$ > activate.pid; exec sleep 60'".into(),
                ..Default::default()
            }),
        )
        .unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let checkout = f.a.clone();
    let task = tokio::spawn(async move { store.activate(&root, &checkout).await });
    let pid = wait_pid(&f.a.join("activate.pid")).await;
    f.store.shutdown();
    assert!(
        tokio::time::timeout(Duration::from_secs(8), task)
            .await
            .unwrap()
            .unwrap()
            .is_err()
    );
    assert_dead(pid).await;
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Interrupted);
    assert!(f.store.prepare(&f.root, &f.b, false).await.is_err());
}

#[tokio::test]
async fn removing_a_default_service_stops_inheriting_groups_but_keeps_worktree_overrides() {
    let f = Fixture::new();
    f.store
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                service_mode: WorktreeServiceMode::Parallel,
                ..Default::default()
            }),
        )
        .unwrap();
    let profiles = ProjectTerminals::open(&f.temp.path().join("services")).unwrap();
    let terminals = Terminals::new();
    profiles
        .save_defaults(&f.store, "project", &f.root, svc())
        .await
        .unwrap();
    profiles
        .save_checkout_services(&f.store, "project", &f.root, &f.b, Some(svc()))
        .await
        .unwrap();
    profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.a, None, "start",
        )
        .await
        .unwrap();
    profiles
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.b, None, "start",
        )
        .await
        .unwrap();
    let a = wait_pid(&f.a.join("service.pid")).await;
    let b = wait_pid(&f.b.join("service.pid")).await;
    profiles
        .save_defaults(
            &f.store,
            "project",
            &f.root,
            ProjectTerminalConfig::default(),
        )
        .await
        .unwrap();
    assert_dead(a).await;
    assert!(process_alive(b));
    profiles.shutdown();
    assert_dead(b).await;
}

#[tokio::test]
async fn discovery_defaults_to_copying_existing_modules_and_keeps_saved_install_choices() {
    let f = Fixture::new();
    std::fs::create_dir_all(f.root.join("node_modules/example")).unwrap();
    std::fs::write(
        f.root.join("node_modules/example/index.js"),
        "module.exports = 1;",
    )
    .unwrap();
    let initial = f.store.defaults(&f.root).unwrap();
    assert_eq!(initial.dependencies, WorktreeDependencyMode::Copy);
    assert!(initial.dependency_paths.contains(&"node_modules".into()));
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join("node_modules/example/index.js")).unwrap(),
        b"module.exports = 1;"
    );
    let mut installed = initial;
    installed.dependencies = WorktreeDependencyMode::Install;
    f.store.save(&f.root, None, Some(installed)).unwrap();
    let reopened = WorktreeSettingsStore::new(&f.temp.path().join("state"));
    assert_eq!(
        reopened.defaults(&f.root).unwrap().dependencies,
        WorktreeDependencyMode::Install
    );
    let empty = Fixture::new();
    assert_eq!(
        empty.store.defaults(&empty.root).unwrap().dependencies,
        WorktreeDependencyMode::Install
    );
}

fn workflow_repository() -> (Fixture, Repos) {
    let f = Fixture::new();
    git(&f.root, &["init", "-b", "main"]);
    git(&f.root, &["config", "user.name", "Test"]);
    git(&f.root, &["config", "user.email", "test@example.invalid"]);
    std::fs::write(f.root.join("README"), "test").unwrap();
    git(&f.root, &["add", "README"]);
    git(&f.root, &["commit", "-m", "initial"]);
    let repos = Repos::with_worktrees_root(
        &f.temp.path().join("repos"),
        "test-device",
        f.temp.path().join("worktrees with spaces"),
    );
    (f, repos)
}

#[tokio::test]
async fn settings_removal_preserves_commits_and_rejects_dirty_trees_before_cleanup() {
    let (f, repos) = workflow_repository();
    repos.worktree_settings().save(&f.root, None, Some(WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        cleanup_command: "printf done > \"$projectroot/cleanup.done\"".into(),
        ..Default::default()
    })).unwrap();
    let wt = repos.create_worktree(&f.root, "main").await.unwrap();
    let path = Path::new(&wt.path);
    std::fs::write(path.join("README"), "committed only on the worktree branch").unwrap();
    git(path, &["add", "README"]);
    git(path, &["commit", "-m", "worktree commit"]);
    let commit = git(path, &["rev-parse", "HEAD"]);
    std::fs::write(path.join("README"), "unsaved work").unwrap();
    std::fs::write(path.join("notes.txt"), "untracked work").unwrap();
    let error = repos.remove_worktree(&f.root, path, false, false).await.unwrap_err();
    assert!(error.to_string().contains("uncommitted changes"));
    assert!(path.exists());
    assert!(!f.root.join("cleanup.done").exists());
    assert_eq!(std::fs::read_to_string(path.join("README")).unwrap(), "unsaved work");
    assert!(repos.remove_worktree(path, &f.root, true, false).await.is_err());
    assert!(repos.remove_worktree(&f.root, &f.a, true, false).await.is_err());
    repos.remove_worktree(&f.root, path, true, false).await.unwrap();
    assert!(!path.exists());
    assert!(f.root.join("cleanup.done").exists());
    assert_eq!(git(&f.root, &["rev-parse", &wt.branch]), commit);
    assert_eq!(git(&f.root, &["branch", "--show-current"]), "main");
    repos.remove_worktree(&f.root, path, false, false).await.unwrap();
    let clean = repos.create_worktree(&f.root, "main").await.unwrap();
    repos.remove_worktree(&f.root, Path::new(&clean.path), false, false).await.unwrap();
    assert!(!Path::new(&clean.path).exists());
    assert!(!git(&f.root, &["branch", "--list", &clean.branch]).is_empty());
}

#[tokio::test]
async fn settings_removal_checks_submodule_edits_and_removes_clean_initialized_submodules() {
    let (f, repos) = workflow_repository();
    git(&f.a, &["init", "-b", "main"]);
    git(&f.a, &["config", "user.name", "Fixture"]);
    git(&f.a, &["config", "user.email", "fixture@example.invalid"]);
    std::fs::write(f.a.join("README"), "module fixture").unwrap();
    git(&f.a, &["add", "README"]);
    git(&f.a, &["commit", "-m", "module fixture"]);
    git(&f.root, &["-c", "protocol.file.allow=always", "submodule", "add", f.a.to_str().unwrap(), "module"]);
    git(&f.root, &["commit", "-am", "add module"]);
    let wt = repos.create_worktree(&f.root, "main").await.unwrap();
    let path = Path::new(&wt.path);
    git(path, &["-c", "protocol.file.allow=always", "submodule", "update", "--init"]);
    std::fs::write(path.join("module/README"), "keep module edits").unwrap();
    assert!(repos.remove_worktree(&f.root, path, false, false).await.is_err());
    assert_eq!(std::fs::read_to_string(path.join("module/README")).unwrap(), "keep module edits");
    std::fs::write(path.join("module/README"), "module fixture").unwrap();
    std::fs::write(path.join("module/untracked.txt"), "keep this too").unwrap();
    assert!(repos.remove_worktree(&f.root, path, false, false).await.is_err());
    std::fs::remove_file(path.join("module/untracked.txt")).unwrap();
    repos.remove_worktree(&f.root, path, false, false).await.unwrap();
    assert!(!path.exists());
    assert!(!git(&f.root, &["branch", "--list", &wt.branch]).is_empty());
}

#[tokio::test]
async fn removing_a_worktree_never_loses_submodule_commits_that_are_nowhere_else() {
    let (f, repos) = workflow_repository();
    let allow = ["-c", "protocol.file.allow=always", "submodule"];
    let identity = |at: &Path| {
        git(at, &["config", "user.name", "Test"]);
        git(at, &["config", "user.email", "test@example.invalid"]);
    };
    for repository in [&f.a, &f.b] {
        git(repository, &["init", "-b", "main"]);
        identity(repository);
        commit(repository, "README", "module");
    }
    for (into, from, name) in [(&f.a, &f.b, "libs/inner"), (&f.root, &f.a, "libs/module")] {
        git(
            into,
            &[&allow[..], &["add", from.to_str().unwrap(), name][..]].concat(),
        );
        git(into, &["commit", "-m", "add a submodule"]);
    }
    let worktree = async || {
        let path = PathBuf::from(repos.create_worktree(&f.root, "main").await.unwrap().path);
        git(
            &path,
            &[&allow[..], &["update", "--init", "--recursive"][..]].concat(),
        );
        let (module, inner) = (
            path.join("libs/module"),
            path.join("libs/module/libs/inner"),
        );
        identity(&module);
        identity(&inner);
        (path, module, inner)
    };
    // Whatever was chosen, and with nothing uncommitted to see.
    let refused = async |path: &Path, submodule: &str| {
        for force in [false, true] {
            let error = repos
                .remove_worktree(&f.root, path, force, true)
                .await
                .unwrap_err()
                .to_string();
            assert!(
                error.contains(&format!("The submodule {submodule} has commits")),
                "{error}"
            );
        }
    };

    let (untouched, ..) = worktree().await;
    repos
        .remove_worktree(&f.root, &untouched, false, false)
        .await
        .unwrap();
    assert!(!untouched.exists());

    // A clean checkout can still be the only home of a commit held by a tag.
    let (tagged, module, _) = worktree().await;
    let original = git(&module, &["rev-parse", "HEAD"]);
    let local = commit(&module, "tagged.txt", "only here");
    git(&module, &["tag", "-a", "local", "-m", "local"]);
    git(&module, &["switch", "--detach", &original]);
    assert_eq!(git(&tagged, &["status", "--porcelain"]), "");
    refused(&tagged, "libs/module").await;
    assert_eq!(git(&module, &["rev-parse", "local^{commit}"]), local);
    git(&module, &["push", "origin", "local^{commit}:refs/heads/saved"]);
    repos.remove_worktree(&f.root, &tagged, false, false).await.unwrap();

    // On no branch, as `git submodule update` leaves it.
    let (path, module, inner) = worktree().await;
    commit(&module, "detached.txt", "only here");
    git(&path, &["commit", "-am", "move the submodule"]);
    refused(&path, "libs/module").await;
    git(&module, &["push", "origin", "HEAD:refs/heads/pushed"]);
    // On a branch that isn't checked out, one level deeper.
    git(&inner, &["switch", "-c", "side"]);
    commit(&inner, "side.txt", "only here");
    git(&inner, &["switch", "--detach", "origin/main"]);
    refused(&path, "libs/module/libs/inner").await;
    git(&inner, &["push", "origin", "side"]);
    std::fs::write(module.join("README"), "stashed").unwrap();
    git(&module, &["stash"]);
    refused(&path, "libs/module").await;
    git(&module, &["stash", "drop"]);
    // A check that can't be done lets nothing through.
    let head = PathBuf::from(git(&inner, &["rev-parse", "--absolute-git-dir"])).join("HEAD");
    let kept = std::fs::read(&head).unwrap();
    std::fs::write(&head, "broken").unwrap();
    assert!(
        repos
            .remove_worktree(&f.root, &path, true, false)
            .await
            .is_err()
    );
    std::fs::write(&head, kept).unwrap();
    // Pushed, all of it.
    assert!(inner.exists());
    repos
        .remove_worktree(&f.root, &path, false, false)
        .await
        .unwrap();
    assert!(!path.exists());

    // At a commit whose branch was merged and deleted, with nothing changed: it
    // came from the remote, so it goes, also with the remote out of reach.
    let (path, module, _) = worktree().await;
    let merged = commit(&f.a, "merged.txt", "squashed since");
    git(&f.a, &["reset", "--hard", "HEAD~1"]);
    let recorded = format!("160000,{merged},libs/module");
    git(&path, &["update-index", "--cacheinfo", &recorded]);
    git(&path, &["commit", "-m", "the submodule before its merge"]);
    git(&path, &[&allow[..], &["update"][..]].concat());
    assert_eq!(git(&module, &["rev-parse", "HEAD"]), merged);
    git(&module, &["fetch", "--prune"]); // (Git's note of the fetch before is gone with this.)
    let away = f.temp.path().join("offline");
    std::fs::rename(&f.a, &away).unwrap();
    repos
        .remove_worktree(&f.root, &path, false, false)
        .await
        .unwrap();
    assert!(!path.exists());
    std::fs::rename(&away, &f.a).unwrap();

    // They are in the project's Git folder, so still there without the checkout.
    let (path, module, _) = worktree().await;
    commit(&module, "own.txt", "only here");
    let git_dir = git(&module, &["rev-parse", "--absolute-git-dir"]);
    std::fs::remove_dir_all(&path).unwrap();
    refused(&path, "libs/module").await;
    // The project folder's copy having them is as good as a push.
    let copy = f.root.join(".git/modules/libs/module");
    git(
        &f.root,
        &[
            "--git-dir",
            &git_dir,
            "--work-tree=.",
            "push",
            copy.to_str().unwrap(),
            "HEAD:refs/heads/kept",
        ],
    );
    repos
        .remove_worktree(&f.root, &path, false, false)
        .await
        .unwrap();
    assert!(!Path::new(&git_dir).exists());
}

#[tokio::test]
async fn settings_removal_rpc_stops_services_before_cleanup_and_archives_sessions() {
    let (f, _) = workflow_repository();
    std::fs::write(f.root.join(".gitignore"), "service.pid\n").unwrap();
    git(&f.root, &["add", ".gitignore"]);
    git(&f.root, &["commit", "-m", "ignore service state"]);
    let path = f.temp.path().join("linked-worktree");
    git(&f.root, &["worktree", "add", "-b", "iiroan/removal", path.to_str().unwrap(), "main"]);
    let core = zeron_engine::EngineCore::assemble(
        &f.temp.path().join("engine"), std::sync::Arc::new(zeron_engine::HarnessRegistry::new()),
        HarnessId::Mock, None,
    ).unwrap();
    core.workspace.create_space("project", &core.device_id, f.root.to_str().unwrap(), None, true).unwrap();
    core.workspace.create_chat("session", Some("project"), Some(&core.device_id), None, None).unwrap();
    core.workspace.set_chat_cwd("session", path.to_str().unwrap()).unwrap();
    core.repos.worktree_settings().save(&f.root, None, Some(WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        cleanup_command: "if kill -0 \"$(cat \"$worktreepath/service.pid\")\" 2>/dev/null; then exit 9; fi; printf done > \"$projectroot/cleanup.done\"".into(),
        ..Default::default()
    })).unwrap();
    core.repos.worktree_settings().remember(&f.root, &path, "iiroan/removal", "iiroan/").unwrap();
    core.project_actions.project_terminals.save("project", &f.root, ProjectTerminalConfig {
        services: svc().services,
    }).unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    client.call(zeron_rpc::methods::CONTROL_PROJECT_TERMINALS, serde_json::json!({
        "spaceId":"project", "checkoutPath":path,"action":"start"
    })).await.unwrap();
    let pid = wait_pid(&path.join("service.pid")).await;
    std::fs::write(path.join("notes.txt"), "keep this until explicitly discarded").unwrap();
    let mut params = serde_json::json!({
        "repoPath":f.root,"worktreePath":path,"force":false,"deleteBranch":false,"archiveSessions":true,
    });
    assert!(client.call(zeron_rpc::methods::DELETE_WORKTREE, params.clone()).await.is_err());
    assert!(process_alive(pid));
    assert!(!core.workspace.chat("session").unwrap().unwrap().archived);
    assert!(!f.root.join("cleanup.done").exists());
    params["force"] = true.into();
    client.call(zeron_rpc::methods::DELETE_WORKTREE, params.clone()).await.unwrap();
    assert_dead(pid).await;
    assert!(!path.exists());
    assert!(f.root.join("cleanup.done").exists());
    assert!(core.workspace.chat("session").unwrap().unwrap().archived);
    assert!(git(&f.root, &["branch", "--list", "iiroan/removal"]).contains("iiroan/removal"));
    client.call(zeron_rpc::methods::DELETE_WORKTREE, params).await.unwrap();
    assert!(core.workspace.chat("session").unwrap().unwrap().archived);
    core.shutdown().await;
}

#[tokio::test]
async fn custom_creation_cleanup_and_removal_receive_real_refs_in_lifecycle_order() {
    let (f, repos) = workflow_repository();
    let config = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        branch_prefix: "iiroan/".into(),
        create_command: r#"printf '%s\n' "$branchname" "$basebranch" "$worktreename" "$worktreepath" > "$projectroot/create-context"; git worktree add -b "$branchname" "$worktreepath" "$basebranch""#.into(),
        setup_command: r#"printf '%s\n' "$branchname" "$ZERON_BRANCH_NAME" "$worktreepath" > setup-context"#.into(),
        cleanup_command: r#"printf '%s\n' "$branchname" > "$projectroot/cleanup-context"; test -f "$worktreepath/setup-context""#.into(),
        remove_command: r#"test -f "$projectroot/cleanup-context" && printf '%s\n' "$branchname" "$worktreename" > "$projectroot/remove-context" && git worktree remove --force "$worktreepath""#.into(),
        ..Default::default()
    };
    let store = repos.worktree_settings();
    store.save(&f.root, None, Some(config)).unwrap();
    let wt = repos.create_worktree(&f.root, "main").await.unwrap();
    let path = Path::new(&wt.path);
    assert!(store.is_prepared(&f.root, path).unwrap());
    assert_eq!(
        std::fs::read_to_string(f.root.join("create-context"))
            .unwrap()
            .lines()
            .collect::<Vec<_>>(),
        vec![
            wt.branch.as_str(),
            "main",
            wt.name.as_str(),
            wt.path.as_str()
        ]
    );
    assert_eq!(
        std::fs::read_to_string(path.join("setup-context"))
            .unwrap()
            .lines()
            .collect::<Vec<_>>(),
        vec![wt.branch.as_str(), wt.branch.as_str(), wt.path.as_str()]
    );
    // Shell metacharacters in branch names must remain data in env expansion.
    let user_branch = "user/quote'$(false)";
    git(path, &["switch", "-c", user_branch]);
    repos.delete_worktree(&f.root, path).await.unwrap();
    assert!(!path.exists());
    assert_eq!(
        std::fs::read_to_string(f.root.join("cleanup-context"))
            .unwrap()
            .trim(),
        user_branch
    );
    assert_eq!(
        std::fs::read_to_string(f.root.join("remove-context"))
            .unwrap()
            .lines()
            .collect::<Vec<_>>(),
        vec![user_branch, wt.name.as_str()]
    );
    assert_eq!(
        git(&f.root, &["branch", "--list", user_branch]),
        user_branch
    );
    assert_eq!(git(&f.root, &["branch", "--show-current"]), "main");
}

#[tokio::test]
async fn lifecycle_commands_must_actually_create_and_remove_the_selected_worktree() {
    let (f, repos) = workflow_repository();
    let store = repos.worktree_settings();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        create_command: "true".into(),
        ..Default::default()
    };
    store.save(&f.root, None, Some(settings.clone())).unwrap();
    let error = repos.create_worktree(&f.root, "main").await.unwrap_err();
    assert!(error.to_string().contains("create a linked worktree"));
    assert!(
        store
            .snapshot(&f.root, None, vec![])
            .unwrap()
            .worktrees
            .is_empty(),
        "A command that creates nothing must not leave a phantom worktree in settings"
    );
    settings.create_command = "exit 7".into();
    store.save(&f.root, None, Some(settings.clone())).unwrap();
    assert!(
        repos
            .create_worktree(&f.root, "main")
            .await
            .unwrap_err()
            .to_string()
            .contains("status 7")
    );
    settings.create_command.clear();
    settings.remove_command = "true".into();
    store.save(&f.root, None, Some(settings.clone())).unwrap();
    let wt = repos.create_worktree(&f.root, "main").await.unwrap();
    let error = repos
        .delete_worktree(&f.root, Path::new(&wt.path))
        .await
        .unwrap_err();
    assert!(error.to_string().contains("still exists"));
    assert!(Path::new(&wt.path).exists());
    assert!(git(&f.root, &["branch", "--list", &wt.branch]).contains(&wt.branch));
    settings.remove_command.clear();
    store.save(&f.root, None, Some(settings)).unwrap();
    repos
        .delete_worktree(&f.root, Path::new(&wt.path))
        .await
        .unwrap();
    assert!(!Path::new(&wt.path).exists());
}

#[test]
fn workflow_context_variables_cannot_be_overridden_by_extra_variables() {
    for key in [
        "branchname",
        "basebranch",
        "worktreename",
        "worktreepath",
        "projectroot",
        "ZERON_BRANCH_NAME",
    ] {
        let mut config = WorktreeSettings::default();
        config.variables.insert(key.into(), "override".into());
        assert!(normalize(config).is_err(), "{key}");
    }
}

#[tokio::test]
async fn shutdown_cancels_cleanup_without_removing_the_worktree() {
    let f = Fixture::new();
    f.store
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                cleanup_command: "echo $$ > cleanup.pid; exec sleep 60".into(),
                ..Default::default()
            }),
        )
        .unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let checkout = f.a.clone();
    let cleanup = tokio::spawn(async move { store.cleanup(&root, &checkout).await });
    let pid = wait_pid(&f.a.join("cleanup.pid")).await;
    f.store.shutdown();
    let result = tokio::time::timeout(Duration::from_secs(5), cleanup)
        .await
        .unwrap()
        .unwrap();
    assert!(result.unwrap_err().to_string().contains("cancelled"));
    assert_dead(pid).await;
    assert!(f.a.is_dir());
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Interrupted);
}

fn completed_turns(core: &zeron_engine::EngineCore, chat: &str) -> usize {
    core.doc_host
        .open(chat)
        .ok()
        .and_then(|h| h.doc().read_entries().ok())
        .unwrap_or_default()
        .iter()
        .filter(|e| {
            e.role == zeron_doc::MessageRole::Assistant
                && e.status == Some(zeron_doc::MessageStatus::Complete)
        })
        .count()
}

#[tokio::test(flavor = "multi_thread")]
async fn agent_dispatch_prepares_only_worktrees_zeron_created() {
    let (f, _) = workflow_repository();
    let manual = f.temp.path().join("manual-worktree");
    let managed = f.temp.path().join("managed-worktree");
    git(
        &f.root,
        &[
            "worktree",
            "add",
            "-b",
            "manual",
            manual.to_str().unwrap(),
            "main",
        ],
    );
    git(
        &f.root,
        &[
            "worktree",
            "add",
            "-b",
            "iiroan/managed",
            managed.to_str().unwrap(),
            "main",
        ],
    );
    let registry = zeron_engine::HarnessRegistry::new();
    registry.register(std::sync::Arc::new(zeron_harness::mock::MockHarness {
        script: vec![
            AgentEvent::SessionStarted {
                harness: HarnessId::Mock,
                model: "mock-1".into(),
                tools: vec![],
                cwd: String::new(),
                session_id: "session".into(),
                assistant_message_id: "assistant".into(),
            },
            AgentEvent::TextDelta {
                text: "done".into(),
            },
            AgentEvent::Done {
                status: DoneStatus::Completed,
                result: None,
                error: None,
                session_id: Some("session".into()),
            },
        ],
    }));
    let core = zeron_engine::EngineCore::assemble(
        &f.temp.path().join("engine"),
        std::sync::Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_space(
            "project",
            &core.device_id,
            f.root.to_str().unwrap(),
            None,
            true,
        )
        .unwrap();
    let mut settings = f.settings(WorktreeEnvMode::Copy);
    settings.setup_command = "printf done > setup.marker".into();
    let store = core.repos.worktree_settings();
    store.save(&f.root, None, Some(settings)).unwrap();
    store
        .remember(&f.root, &managed, "iiroan/managed", "iiroan/")
        .unwrap();
    for (chat, cwd) in [("manual-chat", &manual), ("managed-chat", &managed)] {
        core.workspace
            .create_chat(chat, Some("project"), Some(&core.device_id), None, None)
            .unwrap();
        core.workspace
            .set_chat_cwd(chat, cwd.to_str().unwrap())
            .unwrap();
        core.workspace.rename_chat(chat, "Pre-titled").unwrap();
        core.doc_host
            .queue_command(
                chat,
                zeron_doc::SessionCommandPayload::Run {
                    request: RunRequest {
                        mcp: None,
                        extra_mcp: Vec::new(),
                        prompt: "hello".into(),
                        harness: None,
                        model: None,
                        reasoning: None,
                        model_options: Default::default(),
                        cwd: cwd.to_string_lossy().into_owned(),
                        sandbox: SandboxLevel::WorkspaceWrite,
                        auto_approve: true,
                        access: Default::default(),
                        plan: false,
                        env: Default::default(),
                        attachments: Vec::new(),
                        resume: None,
                        worktree: None,
                        code_mode: false,
                        zeron_mcp_only: false,
                        system_instructions: None,
                        disable_native_subagents: false,
                    },
                    message_id: format!("{chat}-message"),
                },
            )
            .unwrap();
    }
    tokio::time::timeout(Duration::from_secs(20), async {
        while completed_turns(&core, "manual-chat") == 0
            || completed_turns(&core, "managed-chat") == 0
        {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("both turns complete");
    assert!(managed.join("setup.marker").is_file());
    assert!(managed.join(".env.local").is_file());
    assert!(
        !manual.join("setup.marker").exists() && !manual.join(".env.local").exists(),
        "a worktree made outside Zeron keeps its files until the user prepares it"
    );
    assert!(!store.is_prepared(&f.root, &manual).unwrap());
    core.shutdown().await;
}

#[tokio::test]
async fn project_edits_follow_into_the_first_worktree_and_missing_files_do_not_block() {
    let f = Fixture::new();
    f.store
        .save(&f.root, None, Some(f.settings(WorktreeEnvMode::Follow)))
        .unwrap();
    // Preparing seeds the followed copy before any checkout is active.
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    std::fs::write(f.root.join(".env.local"), b"TEST_VALUE=edited_in_project\n").unwrap();
    f.store.activate(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=edited_in_project\n",
        "the project folder is the active checkout until another one is activated"
    );
    std::fs::remove_file(f.b.join(".env.local")).unwrap();
    f.store.activate(&f.root, &f.a).await.unwrap();
    assert_eq!(
        std::fs::read(f.a.join(".env.local")).unwrap(),
        b"TEST_VALUE=edited_in_project\n"
    );
    std::fs::write(f.a.join(".env.local"), b"TEST_VALUE=latest_a\n").unwrap();
    f.store.cleanup(&f.root, &f.a).await.unwrap();
    assert_eq!(
        std::fs::read(f.root.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest_a\n",
        "removing the active worktree hands its followed files back to the project"
    );
    f.store.activate(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read(f.b.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest_a\n"
    );
    std::fs::remove_file(f.b.join(".env.local")).unwrap();
    f.store.cleanup(&f.root, &f.b).await.unwrap();
    assert_eq!(
        std::fs::read(f.root.join(".env.local")).unwrap(),
        b"TEST_VALUE=latest_a\n"
    );
}

#[tokio::test]
async fn setup_queued_behind_a_removal_does_not_recreate_files() {
    let f = Fixture::new();
    let mut settings = f.settings(WorktreeEnvMode::Copy);
    settings.cleanup_command = "touch cleanup.started; sleep 1".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    let store = f.store.clone();
    let root = f.root.clone();
    let checkout = f.a.clone();
    let cleanup = tokio::spawn(async move { store.cleanup(&root, &checkout).await });
    tokio::time::timeout(Duration::from_secs(10), async {
        while !f.a.join("cleanup.started").exists() {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    let error = f.store.prepare(&f.root, &f.a, false).await.unwrap_err();
    assert!(error.to_string().contains("being removed"));
    cleanup.await.unwrap().unwrap();
    assert!(!f.a.join(".env.local").exists());
    f.store.finish_removal(&f.a);
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    assert!(f.a.join(".env.local").exists());
}

#[tokio::test]
async fn changing_only_the_command_timeout_keeps_a_worktree_prepared() {
    let f = Fixture::new();
    let mut settings = f.settings(WorktreeEnvMode::Copy);
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    settings.command_timeout_seconds = 60;
    f.store.save(&f.root, None, Some(settings.clone())).unwrap();
    assert!(f.store.is_prepared(&f.root, &f.a).unwrap());
    settings.setup_command = "true".into();
    f.store.save(&f.root, None, Some(settings)).unwrap();
    assert!(!f.store.is_prepared(&f.root, &f.a).unwrap());
}

#[test]
fn npm_without_a_lockfile_does_not_create_one() {
    let f = Fixture::new();
    assert_eq!(
        zeron_engine::worktree_settings::detect_install(&f.root),
        "npm install --no-package-lock"
    );
}

#[test]
fn a_project_without_packages_has_no_install_command() {
    let f = Fixture::new();
    let detected = || f.store.snapshot(&f.root, None, vec![]).unwrap().detected_install_command;
    assert_eq!(detected(), "");
    std::fs::write(f.root.join("package.json"), "{}").unwrap();
    assert_eq!(detected(), "npm install --no-package-lock");
}

#[tokio::test]
async fn deleted_worktree_folders_leave_the_environment_list() {
    let f = Fixture::new();
    f.store
        .save(&f.root, None, Some(f.settings(WorktreeEnvMode::Copy)))
        .unwrap();
    f.store.prepare(&f.root, &f.a, false).await.unwrap();
    f.store.prepare(&f.root, &f.b, false).await.unwrap();
    let a = f.a.canonicalize().unwrap().to_string_lossy().into_owned();
    std::fs::remove_dir_all(&f.a).unwrap();
    let listed = |store: &WorktreeSettingsStore| {
        store
            .snapshot(&f.root, None, vec![])
            .unwrap()
            .worktrees
            .into_iter()
            .map(|t| t.path)
            .collect::<Vec<_>>()
    };
    let paths = listed(&f.store);
    assert!(!paths.contains(&a));
    assert_eq!(paths.len(), 1);
    let reopened = WorktreeSettingsStore::new(&f.temp.path().join("state"));
    assert!(!listed(&reopened).contains(&a));
}

#[tokio::test]
async fn failed_custom_creation_removes_what_the_command_registered() {
    let (f, repos) = workflow_repository();
    repos
        .worktree_settings()
        .save(
            &f.root,
            None,
            Some(WorktreeSettings {
                dependencies: WorktreeDependencyMode::Skip,
                create_command:
                    r#"git worktree add -b "$branchname" "$worktreepath" "$basebranch" && exit 5"#
                        .into(),
                ..Default::default()
            }),
        )
        .unwrap();
    let error = repos.create_worktree(&f.root, "main").await.unwrap_err();
    assert!(error.to_string().contains("status 5"));
    let registered = git(&f.root, &["worktree", "list", "--porcelain"]);
    assert_eq!(
        registered
            .lines()
            .filter(|l| l.starts_with("worktree "))
            .count(),
        1,
        "only the project checkout remains: {registered}"
    );
    assert_eq!(git(&f.root, &["branch", "--list"]), "* main");
    let base = f.temp.path().join("worktrees with spaces/project");
    assert_eq!(std::fs::read_dir(base).map(|d| d.count()).unwrap_or(0), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn terminals_opened_in_a_worktree_subfolder_get_its_variables() {
    let (f, _) = workflow_repository();
    let path = f.temp.path().join("linked-worktree");
    git(
        &f.root,
        &[
            "worktree",
            "add",
            "-b",
            "linked",
            path.to_str().unwrap(),
            "main",
        ],
    );
    let subfolder = path.join("nested/deeper");
    std::fs::create_dir_all(&subfolder).unwrap();
    let core = zeron_engine::EngineCore::assemble(
        &f.temp.path().join("engine"),
        std::sync::Arc::new(zeron_engine::HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_space(
            "project",
            &core.device_id,
            f.root.to_str().unwrap(),
            None,
            true,
        )
        .unwrap();
    core.workspace
        .create_chat(
            "session",
            Some("project"),
            Some(&core.device_id),
            None,
            None,
        )
        .unwrap();
    let mut settings = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        ..Default::default()
    };
    settings
        .variables
        .insert("TEST_WORKTREE_VALUE".into(), "from-settings".into());
    core.repos
        .worktree_settings()
        .save(&f.root, Some(&path), Some(settings))
        .unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    let session = client
        .call(
            zeron_rpc::methods::OPEN_TERMINAL,
            serde_json::json!({"chatId":"session","cols":80,"rows":24,"cwd":subfolder}),
        )
        .await
        .unwrap();
    let output = f.temp.path().join("terminal-variable");
    let input = {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD.encode(format!(
            "printf '%s' \"$TEST_WORKTREE_VALUE\" > '{}'\r",
            output.display()
        ))
    };
    client
        .call(
            zeron_rpc::methods::WRITE_TERMINAL,
            serde_json::json!({
                "terminalId": session["id"],
                "data": input,
            }),
        )
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(15), async {
        while std::fs::read_to_string(&output).ok().as_deref() != Some("from-settings") {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("the terminal receives the containing worktree's variables");
    core.shutdown().await;
}

fn app(id: &str, name: &str) -> ProjectTerminalService {
    ProjectTerminalService {
        depends_on: None,
        id: id.into(),
        name: name.into(),
        command: format!("echo {name}; exec sleep 60"),
        directory: ".".into(),
        restart_on_failure: false,
        setup_prerequisite: None,
    }
}

fn database(id: &str, name: &str) -> ProjectTerminalService {
    ProjectTerminalService {
        setup_prerequisite: Some(ProjectServiceReadiness {
            command: "true".into(),
            timeout_seconds: 120,
        }),
        ..app(id, name)
    }
}

async fn service_marker(path: &Path) {
    tokio::time::timeout(Duration::from_secs(10), async {
        while !path.exists() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("service marker did not appear: {}", path.display()));
}

#[tokio::test]
async fn service_dependencies_start_only_required_database_and_report_waiting() {
    for main in [true, false] {
        let f = Fixture::new();
        let (services, terminals) = startup_service(
            &f,
            "echo $$ > database.pid; exec sleep 60",
            "test -f database.ready",
            30,
        );
        let mut config = services.snapshot("project", &f.root).unwrap().config;
        let mut unrelated = database("unused-db", "Unused database");
        unrelated.command = "touch unused-database; exec sleep 60".into();
        config.services.push(unrelated);
        // Databases are saved on their own: `save_defaults` keeps app services only.
        services.save("project", &f.root, config.clone()).unwrap();
        let mut backend = app("backend", "Backend");
        backend.depends_on = Some(vec!["databases".into()]);
        backend.command = "test -f \"$ZERON_PROJECT_ROOT/database.ready\" && touch backend.started; exec sleep 60".into();
        config.services.push(backend);
        config.services.push(app("unused-app", "Unused app"));
        services
            .save_defaults(&f.store, "project", &f.root, config)
            .await
            .unwrap();
        let cwd = if main { &f.root } else { &f.a };
        let task = {
            let (services, terminals, store, root, cwd) = (
                services.clone(),
                terminals.clone(),
                f.store.clone(),
                f.root.clone(),
                cwd.clone(),
            );
            tokio::spawn(async move {
                services
                    .control_checkout(
                        &terminals,
                        &store,
                        "project",
                        &root,
                        &cwd,
                        Some("backend"),
                        "start",
                    )
                    .await
            })
        };
        service_marker(&f.root.join("database.pid")).await;
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let snapshot = services
                    .checkout_snapshot(
                        "project",
                        &f.root,
                        cwd,
                        &f.store.effective(&f.root, cwd).unwrap(),
                    )
                    .unwrap();
                if snapshot
                    .startups
                    .iter()
                    .any(|p| p.service_id == "backend" && p.message == "Waiting for Databases")
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        assert!(!cwd.join("backend.started").exists());
        assert!(!f.root.join("unused-database").exists());
        std::fs::write(f.root.join("database.ready"), b"ready").unwrap();
        let snapshot = task.await.unwrap().unwrap();
        service_marker(&cwd.join("backend.started")).await;
        assert!(snapshot.startups.is_empty());
        // The main folder starts only what the backend needs. A worktree
        // that is new runs its setup first, and that needs every database.
        let ran = |id: &str| snapshot.runs.iter().any(|r| r.service_id == id);
        assert_eq!(ran("unused-db"), !main, "{:?}", snapshot.runs);
        assert!(!ran("unused-app"));
        services.shutdown();
    }
}

#[tokio::test]
async fn service_dependencies_stop_cancels_readiness_without_starting_backend() {
    for main in [true, false] {
        let f = Fixture::new();
        let (services, terminals) = startup_service(
            &f,
            "exec sleep 60",
            "echo $$ > readiness.pid; exec sleep 60",
            120,
        );
        let mut config = services.snapshot("project", &f.root).unwrap().config;
        let mut backend = app("backend", "Backend");
        backend.depends_on = Some(vec!["databases".into()]);
        backend.command = "touch backend.started; exec sleep 60".into();
        config.services.push(backend);
        services
            .save_defaults(&f.store, "project", &f.root, config)
            .await
            .unwrap();
        let cwd = if main { &f.root } else { &f.a };
        let task = {
            let (services, terminals, store, root, cwd) = (
                services.clone(),
                terminals.clone(),
                f.store.clone(),
                f.root.clone(),
                cwd.clone(),
            );
            tokio::spawn(async move {
                services
                    .control_checkout(
                        &terminals,
                        &store,
                        "project",
                        &root,
                        &cwd,
                        Some("backend"),
                        "start",
                    )
                    .await
            })
        };
        service_marker(&f.root.join("readiness.pid")).await;
        let stopped = tokio::time::timeout(
            Duration::from_secs(8),
            services.control_checkout(
                &terminals,
                &f.store,
                "project",
                &f.root,
                cwd,
                Some("backend"),
                "stop",
            ),
        )
        .await
        .expect("Stop must cancel the 120-second wait")
        .unwrap();
        task.await.unwrap().unwrap();
        assert!(stopped.startups.is_empty());
        assert_eq!(
            stopped
                .runs
                .iter()
                .find(|r| r.service_id == "backend")
                .unwrap()
                .status,
            ProjectTerminalStatus::Stopped
        );
        assert!(!cwd.join("backend.started").exists());
        assert!(!cwd.join("prepared").exists());
        let pid = std::fs::read_to_string(f.root.join("readiness.pid")).unwrap();
        #[cfg(target_os = "linux")]
        assert!(
            !Path::new(&format!("/proc/{}", pid.trim())).exists(),
            "the cancelled ready check must be reaped"
        );
        services.shutdown();
    }
}

#[tokio::test]
async fn service_dependencies_empty_list_skips_unrelated_infrastructure() {
    let f = Fixture::new();
    let (services, terminals) =
        startup_service(&f, "touch database.started; exec sleep 60", "false", 1);
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(Vec::new());
    config.services.push(backend);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    let snapshot = services
        .control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.root,
            Some("backend"),
            "start",
        )
        .await
        .unwrap();
    assert_eq!(
        snapshot
            .runs
            .iter()
            .find(|r| r.service_id == "backend")
            .unwrap()
            .status,
        ProjectTerminalStatus::Running
    );
    assert!(!f.root.join("database.started").exists());
    services.shutdown();
}

#[tokio::test]
async fn a_new_worktrees_setup_gets_every_database_whatever_the_started_service_needs() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "touch database.started; exec sleep 60",
        "test -f database.started",
        30,
    );
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(Vec::new());
    config.services.push(backend);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    let control = |id: &'static str, action: &'static str| {
        services.control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.a,
            Some(id),
            action,
        )
    };
    // Setup (migrations, say) runs before the backend's first start here.
    control("backend", "start").await.unwrap();
    assert!(f.root.join("database.started").exists());
    assert_eq!(
        std::fs::read_to_string(f.a.join("prepared")).unwrap(),
        "setup"
    );
    // Prepared: from now on a start brings up only what the service needs.
    control("backend", "stop").await.unwrap();
    control("databases", "stop").await.unwrap();
    std::fs::remove_file(f.root.join("database.started")).unwrap();
    control("backend", "start").await.unwrap();
    assert!(!f.root.join("database.started").exists());
    assert_eq!(
        std::fs::read_to_string(f.a.join("prepared")).unwrap(),
        "setup"
    );
    services.shutdown();
}

#[tokio::test]
async fn stopping_one_service_of_a_batch_leaves_the_others_starting() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(&f, "exec sleep 60", "test -f database.ready", 30);
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(vec!["databases".into()]);
    backend.command = "touch backend.started; exec sleep 60".into();
    let mut worker = app("worker", "Worker");
    worker.depends_on = Some(Vec::new());
    worker.command = "touch worker.started; exec sleep 60".into();
    config.services.extend([backend, worker]);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    let start_all = {
        let (services, terminals, store, root) = (
            services.clone(),
            terminals.clone(),
            f.store.clone(),
            f.root.clone(),
        );
        tokio::spawn(async move {
            services
                .control_checkout(&terminals, &store, "project", &root, &root, None, "start")
                .await
        })
    };
    let snapshot = || {
        services
            .checkout_snapshot(
                "project",
                &f.root,
                &f.root,
                &f.store.effective(&f.root, &f.root).unwrap(),
            )
            .unwrap()
    };
    let waiting = |id: &str| snapshot().startups.iter().any(|p| p.service_id == id);
    tokio::time::timeout(Duration::from_secs(5), async {
        while !snapshot()
            .startups
            .iter()
            .any(|p| p.message == "Waiting for Databases")
        {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    // The worker's own Stop, while everything waits for the database.
    tokio::time::timeout(
        Duration::from_secs(8),
        services.control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.root,
            Some("worker"),
            "stop",
        ),
    )
    .await
    .expect("a Stop doesn't wait for the batch")
    .unwrap();
    assert!(!waiting("worker"));
    assert!(waiting("backend"), "the backend is still starting");
    std::fs::write(f.root.join("database.ready"), b"ready").unwrap();
    let started = start_all.await.unwrap().unwrap();
    service_marker(&f.root.join("backend.started")).await;
    assert!(started.startups.is_empty());
    let status = |id: &str| {
        started
            .runs
            .iter()
            .find(|r| r.service_id == id)
            .map(|r| r.status)
    };
    assert_eq!(status("backend"), Some(ProjectTerminalStatus::Running));
    assert_ne!(status("worker"), Some(ProjectTerminalStatus::Running));
    assert!(!f.root.join("worker.started").exists());
    services.shutdown();
}

#[tokio::test]
async fn a_failed_start_leaves_a_database_that_is_up_as_it_is() {
    let f = Fixture::new();
    // Up once its command has ended, like `docker compose up -d`.
    let (services, terminals) = startup_service(&f, "true", "true", 30);
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(vec!["databases".into()]);
    backend.directory = "missing".into();
    config.services.push(backend);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    let error = services
        .control_checkout(
            &terminals, &f.store, "project", &f.root, &f.root, None, "start",
        )
        .await
        .unwrap_err()
        .to_string();
    let snapshot = services
        .checkout_snapshot(
            "project",
            &f.root,
            &f.root,
            &f.store.effective(&f.root, &f.root).unwrap(),
        )
        .unwrap();
    let run = |id: &str| snapshot.runs.iter().find(|r| r.service_id == id).unwrap();
    assert_eq!(run("backend").status, ProjectTerminalStatus::Failed);
    assert_eq!(run("backend").message.as_deref(), Some(error.as_str()));
    let database = run("databases");
    assert_eq!(database.status, ProjectTerminalStatus::Exited);
    assert_eq!(database.exit_code, Some(0));
    assert_eq!(database.readiness, Some(ServiceReadinessState::Ready));
    assert_eq!(database.message, None);
    services.shutdown();
}

#[tokio::test]
async fn service_dependencies_queued_start_can_stop_while_another_start_waits() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "exec sleep 60",
        "echo checking > readiness.started; exec sleep 60",
        120,
    );
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(vec!["databases".into()]);
    config.services.push(backend);
    let mut frontend = app("frontend", "Frontend");
    frontend.depends_on = Some(Vec::new());
    frontend.command = "touch frontend.started; exec sleep 60".into();
    config.services.push(frontend);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    let start = |id: &'static str| {
        let (services, terminals, store, root, cwd) = (
            services.clone(),
            terminals.clone(),
            f.store.clone(),
            f.root.clone(),
            f.a.clone(),
        );
        tokio::spawn(async move {
            services
                .control_checkout(
                    &terminals,
                    &store,
                    "project",
                    &root,
                    &cwd,
                    Some(id),
                    "start",
                )
                .await
        })
    };
    let backend = start("backend");
    service_marker(&f.root.join("readiness.started")).await;
    let frontend = start("frontend");
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let snapshot = services
                .checkout_snapshot(
                    "project",
                    &f.root,
                    &f.a,
                    &f.store.effective(&f.root, &f.a).unwrap(),
                )
                .unwrap();
            if snapshot.startups.iter().any(|p| p.service_id == "frontend") {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let snapshot = tokio::time::timeout(
        Duration::from_secs(3),
        services.control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.a,
            Some("frontend"),
            "stop",
        ),
    )
    .await
    .unwrap()
    .unwrap();
    tokio::time::timeout(Duration::from_secs(3), frontend)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert!(snapshot.startups.iter().any(|p| p.service_id == "backend"));
    assert!(!snapshot.startups.iter().any(|p| p.service_id == "frontend"));
    assert!(!f.a.join("frontend.started").exists());
    services
        .control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.a,
            Some("backend"),
            "stop",
        )
        .await
        .unwrap();
    backend.await.unwrap().unwrap();
    services.shutdown();
}

#[tokio::test]
async fn service_dependencies_reject_missing_ids_and_cycles_before_saving() {
    let f = Fixture::new();
    let services = ProjectTerminals::open(&f.temp.path().join("profile")).unwrap();
    let mut a = app("a", "A");
    let mut b = app("b", "B");
    a.depends_on = Some(vec!["b".into()]);
    b.depends_on = Some(Vec::new());
    let original = ProjectTerminalConfig {
        services: vec![a, b],
    };
    services
        .save_defaults(&f.store, "project", &f.root, original.clone())
        .await
        .unwrap();
    for missing in [true, false] {
        let mut invalid = original.clone();
        if missing {
            invalid.services[0].depends_on = Some(vec!["missing".into()]);
        } else {
            invalid.services[1].depends_on = Some(vec!["a".into()]);
        }
        let error = services
            .save_defaults(&f.store, "project", &f.root, invalid)
            .await
            .unwrap_err()
            .to_string();
        assert!(
            error.contains(if missing {
                "Unknown startup dependency"
            } else {
                "cycle"
            }),
            "{error}"
        );
        assert_eq!(
            services.snapshot("project", &f.root).unwrap().config,
            original
        );
    }
}

#[tokio::test]
async fn service_dependencies_failure_marks_waiting_backend_failed() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(&f, "exec sleep 60", "false", 1);
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut backend = app("backend", "Backend");
    backend.depends_on = Some(vec!["databases".into()]);
    config.services.push(backend);
    services
        .save_defaults(&f.store, "project", &f.root, config)
        .await
        .unwrap();
    assert!(
        services
            .control_checkout(
                &terminals,
                &f.store,
                "project",
                &f.root,
                &f.a,
                Some("backend"),
                "start"
            )
            .await
            .is_err()
    );
    let snapshot = services
        .checkout_snapshot(
            "project",
            &f.root,
            &f.a,
            &f.store.effective(&f.root, &f.a).unwrap(),
        )
        .unwrap();
    assert!(snapshot.startups.is_empty());
    let backend = snapshot
        .runs
        .iter()
        .find(|r| r.service_id == "backend")
        .unwrap();
    assert_eq!(backend.status, ProjectTerminalStatus::Failed);
    assert!(
        backend
            .message
            .as_ref()
            .unwrap()
            .contains("Databases was not ready")
    );
    services.shutdown();
}

#[tokio::test]
async fn service_dependencies_database_stop_cancels_worktree_preparation() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "exec sleep 60",
        "echo $$ > readiness.pid; exec sleep 60",
        120,
    );
    let preparing = {
        let (services, store, root, cwd) = (
            services.clone(),
            f.store.clone(),
            f.root.clone(),
            f.a.clone(),
        );
        tokio::spawn(async move {
            services
                .prepare_checkout(&store, "project", &root, &cwd)
                .await
        })
    };
    service_marker(&f.root.join("readiness.pid")).await;
    let snapshot = tokio::time::timeout(
        Duration::from_secs(8),
        services.control_checkout(
            &terminals,
            &f.store,
            "project",
            &f.root,
            &f.b,
            Some("databases"),
            "stop",
        ),
    )
    .await
    .unwrap()
    .unwrap();
    let error = preparing.await.unwrap().unwrap_err().to_string();
    assert!(error.contains("cancelled"), "{error}");
    assert_eq!(
        snapshot
            .runs
            .iter()
            .find(|r| r.service_id == "databases")
            .unwrap()
            .status,
        ProjectTerminalStatus::Stopped
    );
    assert_eq!(f.phase(&f.a), WorktreeSetupPhase::Interrupted);
    services.shutdown();
}

#[tokio::test]
async fn service_dependencies_database_start_follows_transitive_requirements_only() {
    let f = Fixture::new();
    let (services, terminals) = startup_service(
        &f,
        "touch first.ready; exec sleep 60",
        "test -f first.ready",
        10,
    );
    let mut config = services.snapshot("project", &f.root).unwrap().config;
    let mut second = database("second", "Second database");
    second.depends_on = Some(vec!["databases".into()]);
    second.command = "test -f first.ready && touch second.ready; exec sleep 60".into();
    second.setup_prerequisite.as_mut().unwrap().command = "test -f second.ready".into();
    config.services.insert(0, second);
    let mut unrelated = database("unused", "Unused database");
    unrelated.command = "touch unused.started; exec sleep 60".into();
    config.services.push(unrelated);
    services.save("project", &f.root, config).unwrap();
    let snapshot = services.control_checkout(
        &terminals, &f.store, "project", &f.root, &f.a, Some("second"), "start",
    ).await.unwrap();
    assert!(f.root.join("second.ready").exists());
    assert!(!f.root.join("unused.started").exists());
    assert_eq!(snapshot.runs.len(), 2);
    assert!(snapshot.runs.iter().all(|run| run.readiness == Some(ServiceReadinessState::Ready)));
    services.shutdown();
}

fn names(services: &[ProjectTerminalService]) -> Vec<(&str, bool)> {
    services
        .iter()
        .map(|s| (s.name.as_str(), s.is_database()))
        .collect()
}

/// Mirrors the reported failure: adding, editing and deleting a database in
/// Project settings, and editing app services, must never remove, replace or
/// resurrect the other list — including requests from stale pages and from
/// clients that send whole service lists.
#[tokio::test]
async fn database_and_app_service_saves_preserve_each_other() {
    use std::sync::Arc;
    use zeron_rpc::methods;
    let f = Fixture::new();
    let core = zeron_engine::EngineCore::assemble_with_profile(
        zeron_engine::EngineProfile::local(&f.temp.path().join("engine")).unwrap(),
        Arc::new(zeron_engine::HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_space(
            "project",
            &core.device_id,
            f.root.to_str().unwrap(),
            None,
            true,
        )
        .unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    let info: EngineInfo = client
        .call_as(methods::ENGINE_INFO, serde_json::json!({}))
        .await
        .unwrap();
    assert!(info.supports(capabilities::PROJECT_DATABASES_V1));
    let project = || async {
        client
            .call_as::<ProjectTerminalsSnapshot>(
                methods::GET_PROJECT_TERMINALS,
                serde_json::json!({"spaceId":"project"}),
            )
            .await
            .unwrap()
            .config
            .services
    };
    let apps = vec![
        app("backend", "Backend"),
        app("expo", "Expo"),
        app("tunnel", "Cloudflared"),
    ];
    client
        .call(
            methods::SAVE_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project","config":{"services":apps}}),
        )
        .await
        .unwrap();

    // Project settings opens on its own fields; app services are reported, not owned.
    let page: WorktreeSettingsSnapshot = client
        .call_as(
            methods::GET_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project"}),
        )
        .await
        .unwrap();
    assert_eq!(page.app_services, apps);
    assert!(page.databases.is_empty() && page.settings.services.is_none());

    // Add a database. The page also carries a stray service list, as the
    // previous build sent; it must not replace the app services.
    let mut settings = page.settings.clone();
    settings.setup_command = "bun run migrate".into();
    settings.services = Some(ProjectTerminalConfig {
        services: vec![database("db", "Databases")],
    });
    let saved: WorktreeSettingsSnapshot = client
        .call_as(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","settings":settings,"databases":[database("db", "Databases")]}),
        )
        .await
        .unwrap();
    assert_eq!(saved.settings.setup_command, "bun run migrate");
    assert_eq!(names(&saved.databases), [("Databases", true)]);
    assert_eq!(
        names(&project().await),
        [
            ("Databases", true),
            ("Backend", false),
            ("Expo", false),
            ("Cloudflared", false)
        ]
    );

    // The services editor removes Cloudflared. An older client also sends the
    // database back as a plain service; it must stay a database.
    let mut plain = database("db", "Databases");
    plain.setup_prerequisite = None;
    client
        .call(
            methods::SAVE_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project","config":{"services":[plain, app("backend","Backend"), app("expo","Expo")]}}),
        )
        .await
        .unwrap();
    assert_eq!(
        names(&project().await),
        [("Databases", true), ("Backend", false), ("Expo", false)]
    );

    // Saving the stale page (opened before that edit) with only a branch
    // change must neither resurrect Cloudflared nor drop the database.
    let mut stale = page.settings.clone();
    stale.services = Some(ProjectTerminalConfig {
        services: apps.clone(),
    });
    stale.branch_prefix = "feature/".into();
    client
        .call(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","settings":stale}),
        )
        .await
        .unwrap();
    assert_eq!(
        names(&project().await),
        [("Databases", true), ("Backend", false), ("Expo", false)]
    );

    // A database named like an app service is rejected with a clear message
    // and changes nothing.
    let error = client
        .call(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","settings":stale,"databases":[database("db", "Backend")]}),
        )
        .await
        .unwrap_err()
        .to_string();
    assert!(error.contains("“Backend” is used twice"), "{error}");
    assert_eq!(project().await.len(), 3);
    assert!(
        client
            .call(
                methods::SAVE_WORKTREE_SETTINGS,
                serde_json::json!({"spaceId":"project","checkoutPath":f.root,"settings":stale,"databases":[]}),
            )
            .await
            .is_err(),
        "databases are project-wide"
    );

    // Deleting the database keeps every app service.
    client
        .call(
            methods::SAVE_WORKTREE_SETTINGS,
            serde_json::json!({"spaceId":"project","settings":stale,"databases":[]}),
        )
        .await
        .unwrap();
    assert_eq!(
        names(&project().await),
        [("Backend", false), ("Expo", false)]
    );
    let started: ProjectTerminalsSnapshot = client
        .call_as(
            methods::CONTROL_PROJECT_TERMINALS,
            serde_json::json!({"spaceId":"project","serviceId":"backend","action":"start"}),
        )
        .await
        .unwrap();
    assert!(
        started
            .runs
            .iter()
            .any(|r| r.service_id == "backend" && r.status == ProjectTerminalStatus::Running)
    );
    core.shutdown().await;
}

/// Profiles written by older versions keep the project's list in worktree
/// settings and checkout lists inside checkout settings. Both move without
/// losing anything, and the original file is kept.
#[tokio::test]
async fn legacy_service_lists_migrate_without_losing_settings() {
    let f = Fixture::new();
    let root = f.root.canonicalize().unwrap();
    let a = f.a.canonicalize().unwrap();
    let state = f.temp.path().join("legacy");
    let mut defaults = serde_json::to_value(WorktreeSettings {
        setup_command: "bun run setup".into(),
        ..Default::default()
    })
    .unwrap();
    defaults["services"] =
        serde_json::json!({"services":[app("backend","Backend"), app("expo","Expo")]});
    let mut own = defaults.clone();
    own["services"] =
        serde_json::json!({"services":[app("worker","Worker"), database("db","Databases")]});
    own["setupCommand"] = "custom setup".into();
    std::fs::create_dir_all(state.join("worktree-environments")).unwrap();
    std::fs::write(
        state.join("worktree-environments/settings.json"),
        serde_json::to_vec(&serde_json::json!({
            root.to_str().unwrap(): {
                "defaults": defaults,
                "checkouts": { a.to_str().unwrap(): {"settings": own, "branch": "feature/a"} },
            }
        }))
        .unwrap(),
    )
    .unwrap();
    let store = WorktreeSettingsStore::new(&state);
    let profiles = ProjectTerminals::open(&state.join("profile")).unwrap();
    assert!(store.defaults(&f.root).unwrap().services.is_none());
    let checkout = store.effective(&f.root, &f.a).unwrap();
    assert_eq!(checkout.setup_command, "custom setup");
    assert_eq!(
        names(&checkout.services.unwrap().services),
        [("Worker", false), ("Databases", true)]
    );
    profiles
        .adopt_legacy_services(&store, "project", &f.root)
        .unwrap();
    assert_eq!(
        names(
            &profiles
                .snapshot("project", &f.root)
                .unwrap()
                .config
                .services
        ),
        [("Backend", false), ("Expo", false)]
    );
    // The legacy copy is gone, so it can never be adopted again.
    profiles
        .save(
            "project",
            &f.root,
            ProjectTerminalConfig {
                services: vec![app("api", "Api")],
            },
        )
        .unwrap();
    profiles
        .adopt_legacy_services(&store, "project", &f.root)
        .unwrap();
    assert_eq!(
        names(
            &profiles
                .snapshot("project", &f.root)
                .unwrap()
                .config
                .services
        ),
        [("Api", false)]
    );
    let backups = std::fs::read_dir(state.join("worktree-environments"))
        .unwrap()
        .filter_map(Result::ok)
        .filter(|e| {
            e.file_name()
                .to_string_lossy()
                .starts_with("settings.json.before-service-migration-")
        })
        .collect::<Vec<_>>();
    assert_eq!(backups.len(), 1);
    assert!(
        std::fs::read_to_string(backups[0].path())
            .unwrap()
            .contains("Expo")
    );
    // Reopening the migrated file keeps the checkout's own list.
    let reopened = WorktreeSettingsStore::new(&state);
    assert_eq!(
        names(
            &reopened
                .effective(&f.root, &f.a)
                .unwrap()
                .services
                .unwrap()
                .services
        ),
        [("Worker", false), ("Databases", true)]
    );

    // A profile that already has app services wins over the legacy copy.
    let g = Fixture::new();
    let profiles = ProjectTerminals::open(&g.temp.path().join("profile")).unwrap();
    profiles
        .save(
            "project",
            &g.root,
            ProjectTerminalConfig {
                services: vec![app("current", "Current")],
            },
        )
        .unwrap();
    let state = g.temp.path().join("old");
    std::fs::create_dir_all(state.join("worktree-environments")).unwrap();
    std::fs::write(
        state.join("worktree-environments/settings.json"),
        serde_json::to_vec(&serde_json::json!({
            g.root.canonicalize().unwrap().to_str().unwrap():
                {"defaults": {"services": {"services": [app("old", "Old")]}}}
        }))
        .unwrap(),
    )
    .unwrap();
    let store = WorktreeSettingsStore::new(&state);
    profiles
        .adopt_legacy_services(&store, "project", &g.root)
        .unwrap();
    assert_eq!(
        names(
            &profiles
                .snapshot("project", &g.root)
                .unwrap()
                .config
                .services
        ),
        [("Current", false)]
    );
}

/// A worktree's own app services are separate from its environment settings:
/// customizing services keeps inheriting project defaults, saving or resetting
/// the environment keeps the services, and databases stay project-wide.
#[tokio::test]
async fn worktree_service_overrides_keep_inheritance_and_never_store_databases() {
    let f = Fixture::new();
    let profiles = ProjectTerminals::open(&f.temp.path().join("profile")).unwrap();
    let mut defaults = WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        setup_command: "first".into(),
        ..Default::default()
    };
    f.store.save(&f.root, None, Some(defaults.clone())).unwrap();
    profiles
        .save(
            "project",
            &f.root,
            ProjectTerminalConfig {
                services: vec![database("db", "Databases"), app("backend", "Backend")],
            },
        )
        .unwrap();
    profiles
        .save_checkout_services(
            &f.store,
            "project",
            &f.root,
            &f.a,
            Some(ProjectTerminalConfig {
                services: vec![database("db", "Databases"), app("worker", "Worker")],
            }),
        )
        .await
        .unwrap();
    let own = f.store.effective(&f.root, &f.a).unwrap().services.unwrap();
    assert_eq!(
        names(&own.services),
        [("Worker", false)],
        "databases are never stored per worktree"
    );
    defaults.setup_command = "second".into();
    f.store.save(&f.root, None, Some(defaults.clone())).unwrap();
    assert_eq!(
        f.store.effective(&f.root, &f.a).unwrap().setup_command,
        "second",
        "still inherits"
    );
    let snapshot = f.store.snapshot(&f.root, Some(&f.a), vec![]).unwrap();
    assert!(!snapshot.has_overrides);

    // An environment override saved from a page without services keeps them.
    let mut page = f.store.effective(&f.root, &f.a).unwrap();
    page.services = None;
    page.setup_command = "custom".into();
    profiles
        .save_environment(&f.store, "project", &f.root, Some(&f.a), Some(page), None)
        .await
        .unwrap();
    let effective = f.store.effective(&f.root, &f.a).unwrap();
    assert_eq!(effective.setup_command, "custom");
    assert_eq!(
        names(&effective.services.unwrap().services),
        [("Worker", false)]
    );
    profiles
        .save_environment(&f.store, "project", &f.root, Some(&f.a), None, None)
        .await
        .unwrap();
    let effective = f.store.effective(&f.root, &f.a).unwrap();
    assert_eq!(effective.setup_command, "second");
    assert!(
        effective.services.is_some(),
        "Use project defaults keeps the worktree's services"
    );

    let shown = profiles
        .checkout_snapshot("project", &f.root, &f.a, &effective)
        .unwrap();
    assert_eq!(
        names(&shown.config.services),
        [("Databases", true), ("Worker", false)]
    );
    profiles
        .save_checkout_services(&f.store, "project", &f.root, &f.a, None)
        .await
        .unwrap();
    let effective = f.store.effective(&f.root, &f.a).unwrap();
    assert!(effective.services.is_none());
    let shown = profiles
        .checkout_snapshot("project", &f.root, &f.a, &effective)
        .unwrap();
    assert_eq!(
        names(&shown.config.services),
        [("Databases", true), ("Backend", false)]
    );
}

fn commit(cwd: &Path, file: &str, text: &str) -> String {
    std::fs::write(cwd.join(file), text).unwrap();
    git(cwd, &["add", file]);
    git(cwd, &["commit", "-m", file]);
    git(cwd, &["rev-parse", "HEAD"])
}

/// A project in the app, a way to ask it about its worktrees, and one worktree.
async fn worktrees_app(
    f: &Fixture,
) -> (zeron_engine::EngineCore, impl AsyncFn(serde_json::Value) -> Result<serde_json::Value, String>, Worktree) {
    let core = zeron_engine::EngineCore::assemble(
        &f.temp.path().join("engine"),
        std::sync::Arc::new(zeron_engine::HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace.create_space("project", &core.device_id, f.root.to_str().unwrap(), None, true).unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    client.call(zeron_rpc::methods::SET_WORKTREE_LOCATION_SETTINGS, serde_json::json!({
        "useCustomDirectory": true, "customDirectory": f.temp.path().join("worktrees"),
    })).await.unwrap();
    core.repos.worktree_settings().save(&f.root, None, Some(WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        ..Default::default()
    })).unwrap();
    let worktree = core.repos.create_worktree(&f.root, "main").await.unwrap();
    let ask = async move |mut params: serde_json::Value| {
        params["spaceId"] = "project".into();
        client.call(zeron_rpc::methods::PROJECT_WORKTREES, params).await.map_err(|e| e.to_string())
    };
    (core, ask, worktree)
}

#[tokio::test]
async fn merging_moves_the_base_forward_only_from_an_up_to_date_clean_worktree() {
    let (f, _) = workflow_repository();
    let (core, ask, wt) = worktrees_app(&f).await;
    let path = Path::new(&wt.path);
    let merge = serde_json::json!({"op": "merge", "path": wt.path});
    assert!(ask(merge.clone()).await.unwrap_err().contains("already has every commit"));
    commit(path, "feature.txt", "feature");
    let theirs = commit(&f.root, "main.txt", "main moved");

    std::fs::write(path.join("wip.txt"), "not committed").unwrap();
    assert!(ask(merge.clone()).await.unwrap_err().contains("1 uncommitted change."));
    std::fs::remove_file(path.join("wip.txt")).unwrap();
    // The main checkout's own edits stay as they are, and main where it was.
    std::fs::write(f.root.join("README"), "mine").unwrap();
    assert!(ask(merge.clone()).await.unwrap_err().contains("The main checkout is on main"));
    assert_eq!(std::fs::read_to_string(f.root.join("README")).unwrap(), "mine");
    assert_eq!(git(&f.root, &["rev-parse", "main"]), theirs);
    assert!(!path.join("main.txt").exists(), "nothing moved before every check passed");
    git(&f.root, &["checkout", "--", "README"]);

    let done = ask(merge).await.unwrap();
    assert_eq!((done["state"].as_str(), done["base"].as_str()), (Some("merged"), Some("main")));
    assert_eq!(done["pushed"], false);
    assert!(f.root.join("feature.txt").exists());
    assert_eq!(git(&f.root, &["rev-parse", "main"]), git(path, &["rev-parse", "HEAD"]));
    let row = ask(serde_json::json!({"op": "status", "path": wt.path})).await.unwrap();
    assert_eq!((row["merged"].as_bool(), row["ahead"].as_u64()), (Some(true), Some(0)));
    core.shutdown().await;
}

#[tokio::test]
async fn updating_keeps_an_ignored_file_of_the_worktree() {
    let (f, _) = workflow_repository();
    let original = commit(&f.root, ".gitignore", ".env\n");
    let (core, ask, wt) = worktrees_app(&f).await;
    let path = Path::new(&wt.path);
    std::fs::write(path.join(".env"), "mine").unwrap();
    commit(&f.root, ".gitignore", "");
    commit(&f.root, ".env", "theirs");
    let error = ask(serde_json::json!({"op": "update", "path": wt.path}))
        .await
        .unwrap_err();
    assert!(error.contains(".env"), "{error}");
    assert_eq!(std::fs::read_to_string(path.join(".env")).unwrap(), "mine");
    assert_eq!(git(path, &["rev-parse", "HEAD"]), original);
    core.shutdown().await;
}

#[tokio::test]
async fn merging_keeps_an_ignored_file_of_the_main_checkout() {
    let (f, _) = workflow_repository();
    let main = commit(&f.root, ".gitignore", ".env\n");
    let (core, ask, wt) = worktrees_app(&f).await;
    let path = Path::new(&wt.path);
    commit(path, ".gitignore", "");
    commit(path, ".env", "theirs");
    std::fs::write(f.root.join(".env"), "mine").unwrap();
    let error = ask(serde_json::json!({"op": "merge", "path": wt.path}))
        .await
        .unwrap_err();
    assert!(error.contains(".env"), "{error}");
    assert_eq!(
        std::fs::read_to_string(f.root.join(".env")).unwrap(),
        "mine"
    );
    assert_eq!(git(&f.root, &["rev-parse", "main"]), main);
    core.shutdown().await;
}

#[tokio::test]
async fn a_merge_conflict_stays_in_the_worktree() {
    let (f, _) = workflow_repository();
    let (core, ask, wt) = worktrees_app(&f).await;
    let path = Path::new(&wt.path);
    commit(path, "README", "theirs");
    let main = commit(&f.root, "README", "ours");
    let merge = serde_json::json!({"op": "merge", "path": wt.path});
    let stopped = ask(merge.clone()).await.unwrap();
    assert_eq!(stopped, serde_json::json!({"state": "conflicts", "base": "main", "files": ["README"]}));
    assert_eq!(git(&f.root, &["rev-parse", "main"]), main);
    assert_eq!(git(&f.root, &["status", "--porcelain"]), "");
    let row = ask(serde_json::json!({"op": "status", "path": wt.path})).await.unwrap();
    assert_eq!(row["conflicts"], 1);
    assert!(ask(merge.clone()).await.unwrap_err().contains("merge in this worktree first"));
    ask(serde_json::json!({"op": "abort", "path": wt.path})).await.unwrap();
    assert_eq!(git(path, &["status", "--porcelain"]), "");
    assert_eq!(ask(merge.clone()).await.unwrap()["state"], "conflicts");
    std::fs::write(path.join("README"), "both").unwrap();
    git(path, &["commit", "-am", "resolved"]);
    assert_eq!(ask(merge).await.unwrap()["state"], "merged");
    assert_eq!(std::fs::read_to_string(f.root.join("README")).unwrap(), "both");
    core.shutdown().await;
}

#[tokio::test]
async fn merging_and_pushing_takes_in_what_the_remote_has_first() {
    let (f, _) = workflow_repository();
    let remote = f.temp.path().join("remote.git");
    git(&f.root, &["init", "--bare", "-b", "main", remote.to_str().unwrap()]);
    git(&f.root, &["remote", "add", "origin", remote.to_str().unwrap()]);
    git(&f.root, &["push", "-u", "origin", "main"]);
    let (core, ask, wt) = worktrees_app(&f).await;
    let other = f.temp.path().join("other");
    git(&f.root, &["clone", remote.to_str().unwrap(), other.to_str().unwrap()]);
    git(&other, &["config", "user.name", "Other"]);
    git(&other, &["config", "user.email", "other@example.invalid"]);
    commit(&other, "teammate.txt", "pushed meanwhile");
    git(&other, &["push"]);
    commit(Path::new(&wt.path), "feature.txt", "feature");
    let row = ask(serde_json::json!({"op": "status", "path": wt.path})).await.unwrap();
    assert_eq!((row["unpushed"].as_u64(), row["upstream"].is_null()), (Some(1), true));
    let done = ask(serde_json::json!({"op": "merge", "path": wt.path, "push": true})).await.unwrap();
    assert_eq!((done["pushed"].as_bool(), done["pushError"].is_null()), (Some(true), true));
    assert!(f.root.join("teammate.txt").exists());
    assert_eq!(git(&remote, &["rev-parse", "main"]), git(&f.root, &["rev-parse", "main"]));
    core.shutdown().await;
}

#[tokio::test]
async fn a_base_branch_nobody_has_checked_out_still_moves_forward() {
    let (f, _) = workflow_repository();
    let (core, ask, wt) = worktrees_app(&f).await;
    git(&f.root, &["switch", "-c", "something-else"]);
    std::fs::write(f.root.join("README"), "edits on another branch").unwrap();
    let tip = commit(Path::new(&wt.path), "feature.txt", "feature");
    assert_eq!(ask(serde_json::json!({"op": "merge", "path": wt.path})).await.unwrap()["state"], "merged");
    assert_eq!(git(&f.root, &["rev-parse", "main"]), tip);
    assert_eq!(std::fs::read_to_string(f.root.join("README")).unwrap(), "edits on another branch");
    core.shutdown().await;
}

#[tokio::test]
async fn a_missing_worktree_keeps_its_row_until_recreated_or_forgotten() {
    let (f, _) = workflow_repository();
    let (core, ask, wt) = worktrees_app(&f).await;
    let tip = commit(Path::new(&wt.path), "feature.txt", "feature");
    std::fs::remove_dir_all(&wt.path).unwrap();
    let row = async || {
        let list = ask(serde_json::json!({"op": "list"})).await.unwrap();
        list.as_array().unwrap().iter().find(|r| r["path"] == wt.path.as_str()).cloned()
    };
    let missing = row().await.expect("kept");
    assert_eq!((missing["missing"].as_bool(), missing["branch"].as_str()), (Some(true), Some(wt.branch.as_str())));
    // Only in Zeron's own folder, and only from a branch that exists.
    let elsewhere = f.temp.path().join("elsewhere");
    assert!(ask(serde_json::json!({"op": "restore", "path": elsewhere, "branch": wt.branch})).await.is_err());
    assert!(ask(serde_json::json!({"op": "restore", "path": wt.path, "branch": "nope"})).await.is_err());
    ask(serde_json::json!({"op": "restore", "path": wt.path, "branch": wt.branch})).await.unwrap();
    assert_eq!(git(Path::new(&wt.path), &["rev-parse", "HEAD"]), tip);
    assert!(row().await.unwrap()["missing"] == false);
    assert!(ask(serde_json::json!({"op": "size", "path": wt.path})).await.unwrap().as_u64().unwrap() > 0);

    std::fs::remove_dir_all(&wt.path).unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    client.call(zeron_rpc::methods::DELETE_WORKTREE, serde_json::json!({
        "repoPath": f.root, "worktreePath": wt.path,
    })).await.unwrap();
    assert!(row().await.is_none());
    assert_eq!(git(&f.root, &["rev-parse", &wt.branch]), tip);
    core.shutdown().await;
}

#[tokio::test]
async fn removing_a_worktree_leaves_every_other_one_alone() {
    let (f, _) = workflow_repository();
    let (core, ask, outer) = worktrees_app(&f).await;
    let (drive, unplugged) = (f.temp.path().join("drive"), f.temp.path().join("unplugged"));
    let absent = drive.join("absent");
    git(
        &f.root,
        &["worktree", "add", "-b", "absent", absent.to_str().unwrap()],
    );
    std::fs::rename(&drive, &unplugged).unwrap();

    let outer = Path::new(&outer.path);
    let inner = outer.join("inner");
    git(
        &f.root,
        &["worktree", "add", "--detach", inner.to_str().unwrap()],
    );
    for force in [false, true] {
        let error = core
            .repos
            .remove_worktree(&f.root, outer, force, false)
            .await
            .unwrap_err()
            .to_string();
        assert!(error.contains("is inside this worktree"), "{error}");
    }
    // Said before anyone asks for it, too.
    let kept = async |path: &Path| {
        let status = ask(serde_json::json!({"op": "status", "path": path})).await;
        status.unwrap()["kept"].clone()
    };
    assert!(kept(outer).await.as_str().unwrap().contains("is inside this worktree"));
    assert!(kept(&inner).await.is_null());
    assert!(inner.join("README").exists());
    git(&f.root, &["worktree", "remove", inner.to_str().unwrap()]);
    core.repos
        .remove_worktree(&f.root, outer, false, false)
        .await
        .unwrap();

    // Making one again, or forgetting it, is about that one alone too.
    let gone = core.repos.create_worktree(&f.root, "main").await.unwrap();
    std::fs::remove_dir_all(&gone.path).unwrap();
    ask(serde_json::json!({"op": "restore", "path": gone.path, "branch": gone.branch}))
        .await
        .unwrap();
    std::fs::remove_dir_all(&gone.path).unwrap();
    core.repos
        .remove_worktree(&f.root, Path::new(&gone.path), false, false)
        .await
        .unwrap();
    assert!(!git(&f.root, &["worktree", "list"]).contains(&gone.path));
    std::fs::rename(&unplugged, &drive).unwrap();
    assert_eq!(git(&absent, &["branch", "--show-current"]), "absent");
    core.shutdown().await;
}

#[tokio::test]
async fn deleting_a_chat_keeps_a_worktree_whose_work_would_be_lost() {
    let (f, _) = workflow_repository();
    let (core, ask, dirty) = worktrees_app(&f).await;
    let clean = core.repos.create_worktree(&f.root, "main").await.unwrap();
    let kept = core.repos.create_worktree(&f.root, "main").await.unwrap();
    let discarded = core.repos.create_worktree(&f.root, "main").await.unwrap();
    let detached = core.repos.create_worktree(&f.root, "main").await.unwrap();
    git(Path::new(&detached.path), &["switch", "--detach"]);
    commit(Path::new(&detached.path), "loose.txt", "on no branch");
    let detached_dirty = core.repos.create_worktree(&f.root, "main").await.unwrap();
    git(Path::new(&detached_dirty.path), &["switch", "--detach"]);
    commit(Path::new(&detached_dirty.path), "loose.txt", "on no branch either");
    std::fs::write(Path::new(&detached_dirty.path).join("notes.txt"), "uncommitted").unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    for (chat, wt, choice) in [
        ("dirty", &dirty, None),
        ("detached", &detached, None),
        // Discarding is for uncommitted changes, never for commits on no branch.
        ("detached-dirty", &detached_dirty, Some("discard")),
        ("kept", &kept, Some("keep")),
        ("clean", &clean, None),
        ("discarded", &discarded, Some("discard")),
    ] {
        if matches!(chat, "dirty" | "discarded") {
            std::fs::write(Path::new(&wt.path).join("notes.txt"), "only here").unwrap();
        }
        core.workspace.create_chat(chat, Some("project"), Some(&core.device_id), None, None).unwrap();
        core.workspace.set_chat_cwd(chat, &wt.path).unwrap();
        client.call(zeron_rpc::methods::MUTATE, serde_json::json!({
            "op": "deleteChat", "chatId": chat, "worktree": choice,
        })).await.unwrap();
    }
    for gone in [&clean, &discarded] {
        tokio::time::timeout(Duration::from_secs(20), async {
            while Path::new(&gone.path).exists() {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        }).await.expect("removed with its chat");
        assert!(!git(&f.root, &["branch", "--list", &gone.branch]).is_empty(), "its branch stays");
    }
    assert_eq!(std::fs::read_to_string(Path::new(&dirty.path).join("notes.txt")).unwrap(), "only here");
    assert!(Path::new(&detached.path).join("loose.txt").exists());
    assert!(Path::new(&detached_dirty.path).join("loose.txt").exists());
    assert!(Path::new(&kept.path).exists());
    assert_eq!(ask(serde_json::json!({"op": "status", "path": dirty.path})).await.unwrap()["files"][0], "notes.txt");
    core.shutdown().await;
}

#[tokio::test]
async fn removing_a_worktree_keeps_a_branch_with_commits_of_its_own() {
    let (f, repos) = workflow_repository();
    let merged = repos.create_worktree(&f.root, "main").await.unwrap();
    commit(Path::new(&merged.path), "a.txt", "a");
    git(&f.root, &["merge", "--ff-only", &merged.branch]);
    let own = repos.create_worktree(&f.root, "main").await.unwrap();
    commit(Path::new(&own.path), "b.txt", "b");
    for (wt, stays) in [(&merged, false), (&own, true)] {
        repos.remove_worktree(&f.root, Path::new(&wt.path), false, true).await.unwrap();
        assert!(!Path::new(&wt.path).exists());
        assert_eq!(!git(&f.root, &["branch", "--list", &wt.branch]).is_empty(), stays, "{}", wt.branch);
    }
}

#[tokio::test]
async fn a_worktree_is_proposed_before_it_is_made_and_a_title_renames_only_where_wanted() {
    let (f, _) = workflow_repository();
    let (core, ask, taken) = worktrees_app(&f).await;
    let shown = ask(serde_json::json!({"op": "propose"})).await.unwrap();
    assert_eq!((shown["taken"].as_bool(), shown["prefix"].as_str(), shown["base"].as_str()),
        (Some(false), Some("zeron/"), Some("main")));
    assert!(!Path::new(shown["folder"].as_str().unwrap()).exists(), "nothing is made before sending");
    let other = ask(serde_json::json!({"op": "propose", "name": taken.name})).await.unwrap();
    assert_eq!(other["taken"], true);
    assert_ne!(other["name"], taken.name.as_str());
    let client = zeron_rpc::memory_client(core.rpc_service());
    let ours = Path::new(&taken.path);
    let rename = async |on: bool| {
        client.call(zeron_rpc::methods::SAVE_WORKTREE_SETTINGS, serde_json::json!({
            "spaceId": "project", "changes": {"renameFromTitle": on},
        })).await.unwrap();
        core.repos.rename_worktree_branch(ours, &taken.branch, "Tide tables").await.unwrap()
    };
    assert_eq!(rename(false).await, taken.branch);
    assert_eq!(rename(true).await, "zeron/tide-tables");
    core.shutdown().await;
}

#[tokio::test]
async fn one_changed_setting_leaves_every_other_saved_one() {
    let (f, _) = workflow_repository();
    let (core, _, _) = worktrees_app(&f).await;
    let store = core.repos.worktree_settings();
    let settings = WorktreeSettings {
        setup_command: "make setup".into(),
        on_last_archive: Some(WorktreeArchiveChoice::Remove),
        ..store.defaults(&f.root).unwrap()
    };
    store.save(&f.root, None, Some(settings.clone())).unwrap();
    core.project_actions.project_terminals.save("project", &f.root, svc()).unwrap();
    let services = core.project_actions.project_terminals.snapshot("project", &f.root).unwrap().config;
    let client = zeron_rpc::memory_client(core.rpc_service());
    let save = async |params: serde_json::Value| {
        client.call(zeron_rpc::methods::SAVE_WORKTREE_SETTINGS, params).await
    };
    save(serde_json::json!({"spaceId": "project", "changes": {"branchPrefix": "me/"}})).await.unwrap();
    assert_eq!(store.defaults(&f.root).unwrap(), WorktreeSettings { branch_prefix: "me/".into(), ..settings.clone() });
    assert!(save(serde_json::json!({"spaceId": "project", "changes": {"services": null}})).await.is_err());
    // An app that doesn't know the newer choices sends the page without them.
    let older = WorktreeSettings { on_last_archive: None, ..settings.clone() };
    save(serde_json::json!({"spaceId": "project", "settings": older})).await.unwrap();
    assert_eq!(store.defaults(&f.root).unwrap(), settings);
    assert_eq!(core.project_actions.project_terminals.snapshot("project", &f.root).unwrap().config, services);
    core.shutdown().await;
}

#[tokio::test]
async fn removal_reports_the_actual_restore_branch_after_merge() {
    // Deletion can be requested and refused: Git renamed the branch outside
    // Zeron, so the project no longer owns it.
    for (delete, renamed) in [(true, false), (false, false), (true, true)] {
        let (f, _) = workflow_repository();
        let (core, ask, wt) = worktrees_app(&f).await;
        let path = Path::new(&wt.path);
        let branch = if renamed {
            git(path, &["branch", "-m", "renamed"]);
            "renamed"
        } else {
            &wt.branch
        };
        core.workspace.create_chat("chat", Some("project"), Some(&core.device_id), None, None).unwrap();
        core.workspace.set_chat_cwd("chat", &wt.path).unwrap();
        commit(path, "feature.txt", "feature");
        let done = ask(serde_json::json!({"op": "merge", "path": wt.path})).await.unwrap();
        assert_eq!(done["state"], "merged");
        let result = zeron_rpc::memory_client(core.rpc_service()).call(
            zeron_rpc::methods::DELETE_WORKTREE,
            serde_json::json!({
                "repoPath": f.root, "worktreePath": wt.path,
                "deleteBranch": delete, "archiveSessions": true,
            }),
        ).await.unwrap();
        assert!(core.workspace.chat("chat").unwrap().unwrap().archived);
        assert!(!path.exists());
        if delete && !renamed {
            assert_eq!(result["restoreBranch"], "");
            assert!(git(&f.root, &["branch", "--list", branch]).is_empty());
        } else {
            assert_eq!(result["restoreBranch"], branch);
            ask(serde_json::json!({"op": "restore", "path": wt.path, "branch": branch})).await.unwrap();
            assert!(path.join("feature.txt").exists());
            assert_eq!(git(path, &["branch", "--show-current"]), branch);
        }
        core.shutdown().await;
    }
}

#[tokio::test]
async fn worktree_pull_request_requires_the_confirmed_publication_target() {
    let (f, _) = workflow_repository();
    let (core, ask, wt) = worktrees_app(&f).await;
    let path = Path::new(&wt.path);
    // A regression must never contact GitHub.
    git(path, &["config", "protocol.https.allow", "never"]);
    let origin = "https://github.com/acme/atlas.git";
    git(path, &["remote", "add", "origin", origin]);
    let head = commit(path, "feature.txt", "first");
    let row = ask(serde_json::json!({"op": "status", "path": wt.path})).await.unwrap();
    assert_eq!(row["branch"], wt.branch);
    assert_eq!(row["head"], head);
    assert_eq!(row["base"], "main");
    assert_eq!(row["repository"], "acme/atlas");
    let mut request = serde_json::json!({
        "op": "pullRequest", "path": wt.path, "title": "Feature",
    });
    assert!(ask(request.clone()).await.is_err(), "legacy request without confirmation");
    request["expected"] = serde_json::json!({
        "branch": row["branch"], "head": row["head"],
        "base": row["base"], "repository": row["repository"],
    });
    let refused = async || {
        let error = ask(request.clone()).await.unwrap_err();
        assert!(error.contains("pull request target changed"), "{error}");
    };
    git(path, &["branch", "-m", "other"]);
    refused().await;
    git(path, &["branch", "-m", &wt.branch]);
    git(&f.root, &["branch", "-m", "master"]);
    refused().await;
    git(&f.root, &["branch", "-m", "main"]);
    git(path, &["remote", "set-url", "origin", "https://github.com/other/atlas.git"]);
    refused().await;
    git(path, &["remote", "set-url", "origin", origin]);
    git(path, &["remote", "set-url", "--push", "origin", "https://github.com/other/atlas.git"]);
    refused().await;
    git(path, &["config", "--unset", "remote.origin.pushurl"]);
    commit(path, "feature.txt", "second");
    refused().await;
    core.shutdown().await;
}
