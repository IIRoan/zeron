#![cfg(target_os = "linux")]

use std::{fs, sync::Arc, time::Duration};
use serde_json::json;
use zeron_engine::{EngineCore, HarnessRegistry};
use zeron_proto::{HarnessId, WorktreeDependencyMode, WorktreeSettings};

#[tokio::test]
async fn update_waits_for_worktree_cleanup_without_a_chat_or_shared_terminal() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path().join("project");
    let checkout = temp.path().join("checkout");
    fs::create_dir(&root).unwrap();
    fs::create_dir(&checkout).unwrap();
    let core = EngineCore::assemble(
        &temp.path().join("engine"), Arc::new(HarnessRegistry::new()), HarnessId::Mock, None,
    ).unwrap();
    let store = core.repos.worktree_settings();
    store.save(&root, None, Some(WorktreeSettings {
        dependencies: WorktreeDependencyMode::Skip,
        cleanup_command: "touch started; while [ ! -f finish ]; do sleep 0.05; done".into(),
        commands_in_project: false,
        ..Default::default()
    })).unwrap();
    let client = zeron_rpc::memory_client(core.rpc_service());
    let idle = async || {
        client.call(zeron_rpc::methods::ENGINE_READY, json!({"forLocalUpdate": true}))
            .await.unwrap()["updateIdle"].as_bool().unwrap()
    };
    assert!(idle().await);
    let path = checkout.clone();
    let cleanup = tokio::spawn(async move { store.cleanup(&root, &path).await });
    tokio::time::timeout(Duration::from_secs(10), async {
        while !checkout.join("started").exists() {
            assert!(!cleanup.is_finished(), "cleanup ended before the command started");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }).await.unwrap();
    let during_cleanup = idle().await;
    fs::write(checkout.join("finish"), b"").unwrap();
    cleanup.await.unwrap().unwrap();
    assert!(!during_cleanup);
    assert!(idle().await);
    core.shutdown().await;
}
