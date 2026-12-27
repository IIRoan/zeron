#![cfg(unix)]
//! A project's Windows VM end to end, with a stand-in `winvm`: the app
//! connects the project, the chat's MCP tools use the VM, an agent can't
//! change the connection, and a `startWith` service brings the VM up.
use serde_json::{Value, json};
use std::{os::unix::fs::PermissionsExt, path::Path, sync::Arc, time::Duration};
use zeron_engine::{EngineCore, HarnessRegistry};
use zeron_mcp::{Origin, Tools, Zeron};
use zeron_proto::*;
use zeron_rpc::{Caller, RpcError, RpcReply, RpcService, methods};

struct Agent {
    service: Arc<dyn RpcService>,
    chat: String,
}
#[async_trait::async_trait]
impl RpcService for Agent {
    async fn handle(&self, method: &str, params: Value) -> Result<RpcReply, RpcError> {
        let caller = Caller::Agent {
            chat: Some(self.chat.clone()),
        };
        zeron_rpc::with_caller(caller, self.service.handle(method, params)).await
    }
}

fn agent(core: &EngineCore, chat: &str) -> zeron_rpc::RpcClient {
    zeron_rpc::memory_client(Arc::new(Agent {
        service: core.rpc_service(),
        chat: chat.into(),
    }))
}

fn tools(core: &EngineCore, chat: &str) -> Tools {
    Tools::new(Arc::new(Zeron::with_client(
        agent(core, chat),
        Origin {
            chat_id: Some(chat.into()),
            device_id: Some(core.device_id.clone()),
            side_chats_only: false,
            waits_on_background: false,
            ..Default::default()
        },
    )))
}

fn git(root: &Path, args: &[&str]) {
    let result = std::process::Command::new("git")
        .arg("-C")
        .arg(root)
        .args(args)
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

fn service(id: &str) -> ProjectTerminalService {
    ProjectTerminalService {
        depends_on: Some(Vec::new()),
        id: id.into(),
        name: id.to_uppercase(),
        directory: ".".into(),
        restart_on_failure: false,
        command: "exec sleep 120".into(),
        setup_prerequisite: None,
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_connected_project_uses_the_vm_and_only_the_person_connects_it() {
    let temp = tempfile::tempdir().unwrap();
    let calls = temp.path().join("winvm.calls");
    let winvm = temp.path().join("winvm");
    // Its state is a file; `watch` says each change, as the real one does.
    std::fs::write(temp.path().join("power"), "running").unwrap();
    std::fs::write(
        &winvm,
        r#"#!/bin/bash
cd "$(dirname "$0")"
echo "$*" >> winvm.calls
say() { echo "{\"state\":\"$(cat power)\",\"toVm\":[3000,3001],\"fromVm\":[]}"; }
case "$1" in
  status) say;;
  up) echo running > power; say;;
  down|kill) echo stopped > power;;
  watch) while :; do now=$(cat power); [ "$now" = "$was" ] || say; was=$now; read -t 0.05 -r _; [ $? -gt 128 ] || exit; done;;
  exec) case "$*" in *Get-ChildItem*) printf 'C.txt\r\nc (2).txt\r\n';; *) echo 'hello from windows'; exit 7;; esac;;
  restart) sleep 0.5; echo restarted >> winvm.calls;;
  diag) echo '{"os":"Windows 11","cpuLoadPercent":3}';;
  screenshot) printf 'PNG bytes' > "$2"; echo '{"width":1280,"height":800}';;
  copy) [ "$2" = --from-vm ] && echo report > "${@: -1}/report.txt";;
  media) echo E;;
  snapshot) [ "$2" = list ] && echo '[{"name":"clean","at":5}]';;
esac
true
"#,
    )
    .unwrap();
    std::fs::set_permissions(&winvm, std::fs::Permissions::from_mode(0o755)).unwrap();
    // One test in this binary: nothing else reads the environment meanwhile.
    unsafe {
        std::env::set_var("ZERON_DATA_DIR", temp.path().join("data"));
        std::env::set_var("ZERON_WINVM", &winvm);
        std::env::set_var("HOME", temp.path());
    }
    let core = EngineCore::assemble(
        &temp.path().join("state"),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    for project in ["project", "other"] {
        let root = temp.path().join(project);
        std::fs::create_dir(&root).unwrap();
        git(&root, &["init", "-b", "main"]);
        git(
            &root,
            &[
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "--allow-empty",
                "-m",
                "Fixture",
            ],
        );
        core.workspace
            .create_space(project, &core.device_id, root.to_str().unwrap(), None, true)
            .unwrap();
        core.workspace
            .create_chat_hosted(
                &format!("{project}-chat"),
                Some(project),
                Some(core.device_id.as_str()),
                Some(core.device_id.as_str()),
                None,
                Some(root.to_string_lossy().into_owned()),
                None,
                None,
            )
            .unwrap();
    }
    let app = zeron_rpc::memory_client(core.rpc_service());
    let connect =
        json!({"spaceId":"project","enabled":true,"toVm":[3001,3000],"startWith":["web"]});

    // Not connected: the tools say how the person connects it; an agent can't.
    let error = tools(&core, "project-chat")
        .call("vm_status", json!({}))
        .await
        .unwrap_err();
    assert!(error.contains("not connected"), "{error}");
    for method in [
        methods::SET_PROJECT_WINDOWS_VM,
        methods::GET_PROJECT_WINDOWS_VM,
        methods::CONTROL_PROJECT_WINDOWS_VM,
    ] {
        assert!(!zeron_rpc::agent_allowed(method));
        let refused = agent(&core, "project-chat")
            .call(method, connect.clone())
            .await;
        assert!(refused.is_err(), "{method} answered an agent");
    }

    let view: Value = app
        .call_as(methods::SET_PROJECT_WINDOWS_VM, connect)
        .await
        .unwrap();
    assert_eq!(view["settings"]["toVm"], json!([3000, 3001]));
    assert_eq!(view["settings"]["startWith"], json!(["web"]));
    assert_eq!(view["vm"]["state"], "running");

    let status = tools(&core, "project-chat")
        .call("vm_status", json!({}))
        .await
        .unwrap();
    assert!(status.to_string().contains("running"), "{status}");
    let ran = tools(&core, "project-chat")
        .call("vm_exec", json!({"command":"hostname","cwd":"C:\\src"}))
        .await
        .unwrap()
        .to_string();
    assert!(
        ran.contains("hello from windows") && ran.contains('7'),
        "{ran}"
    );
    let health = tools(&core, "project-chat")
        .call("vm_diagnostics", json!({}))
        .await
        .unwrap()
        .to_string();
    assert!(health.contains("Windows 11"), "{health}");
    // The person uses the VM from the app's Environment panel: each action
    // answers with what it found, next to the VM's state.
    let control = |action: &'static str, command: Option<&'static str>| {
        app.call_as::<Value>(
            methods::CONTROL_PROJECT_WINDOWS_VM,
            json!({"spaceId":"project","action":action,"command":command}),
        )
    };
    let health = control("diagnostics", None).await.unwrap();
    assert_eq!(health["result"]["os"], "Windows 11");
    assert_eq!(health["vm"]["state"], "running");
    let ran = control("exec", Some("hostname")).await.unwrap();
    assert_eq!(ran["result"]["exitCode"], 7);
    assert_eq!(ran["result"]["stdout"], "hello from windows\n");
    let screen = control("screenshot", None).await.unwrap();
    assert_eq!(screen["result"]["mimeType"], "image/png");
    // base64 of the stand-in's "PNG bytes".
    assert_eq!(screen["result"]["data"], "UE5HIGJ5dGVz");
    // The picture is retaken every few seconds: the VM isn't asked for its
    // state each time.
    assert!(screen["vm"].is_null());
    let launched = control("launch", Some("notepad.exe")).await.unwrap();
    assert_eq!(launched["result"]["launched"], true);
    assert!(control("view", None).await.unwrap()["result"].is_null());
    // What both did is in the project's history, newest first, once: one who
    // has seen it isn't sent it again.
    let read = |history: Option<u64>| {
        app.call_as::<Value>(
            methods::GET_PROJECT_WINDOWS_VM,
            json!({"spaceId":"project","history":history}),
        )
    };
    let seen = read(None).await.unwrap();
    let steps = seen["history"]["steps"].as_array().unwrap();
    let kinds: Vec<_> = steps
        .iter()
        .map(|step| (step["who"].as_str().unwrap(), step["kind"].as_str().unwrap()))
        .collect();
    assert_eq!(
        kinds,
        [("you", "view"), ("you", "launch"), ("you", "exec"), ("agent", "exec")]
    );
    assert_eq!(steps[2]["command"], "hostname");
    assert_eq!(steps[2]["exit"], 7);
    assert_eq!(steps[2]["failed"], true);
    assert_eq!(steps[2]["output"], "hello from windows");
    assert_eq!(steps[3]["chat"], "project-chat");
    let revision = seen["history"]["revision"].as_u64();
    assert!(read(revision).await.unwrap()["history"].is_null());
    let step = steps[2]["id"].as_str().unwrap().to_owned();
    let whole: Value = app
        .call_as(
            methods::CONTROL_PROJECT_WINDOWS_VM,
            json!({"spaceId":"project","action":"step","command":step}),
        )
        .await
        .unwrap();
    assert_eq!(whole["result"]["output"], "hello from windows");

    // Off, a command starts Windows first; the state is told at once.
    let off = control("stop", None).await.unwrap();
    assert_eq!(off["vm"]["state"], "stopped");
    assert_eq!(off["vm"]["wouldConnect"], json!([3000, 3001]));
    let ran = control("exec", Some("hostname")).await.unwrap();
    assert_eq!(ran["vm"]["state"], "running");
    let seen = read(None).await.unwrap();
    let kinds: Vec<_> = seen["history"]["steps"].as_array().unwrap()[..3]
        .iter()
        .map(|step| step["kind"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(kinds, ["exec", "start", "stop"]);

    // Files cross both ways; neither side's replace the other's.
    let sent: Value = app
        .call_as(
            methods::CONTROL_PROJECT_WINDOWS_VM,
            json!({"spaceId":"project","action":"send","paths":["~/a b.txt","/tmp/c.txt","/tmp/d"]}),
        )
        .await
        .unwrap();
    assert_eq!(sent["result"]["renamed"], json!(["c (3).txt"]));
    let step = &sent["history"]["steps"][0];
    assert_eq!(step["command"], "a b.txt, c.txt and 1 more");
    assert_eq!(step["output"], "On the desktop as c (3).txt");
    for name in ["report.txt", "report (2).txt"] {
        let got = control("get", Some("C:\\report.txt")).await.unwrap();
        let path = temp.path().join("Downloads").join(name);
        assert_eq!(got["result"]["path"], path.display().to_string());
        assert_eq!(std::fs::read_to_string(path).unwrap(), "report\n");
    }
    assert_eq!(
        control("media", Some("/x.iso")).await.unwrap()["result"]["drive"],
        "E"
    );
    let snapshots = control("snapshots", None).await.unwrap();
    assert_eq!(snapshots["result"][0]["name"], "clean");
    // The app closes while Windows restarts: that is done to its end.
    let leaving = zeron_rpc::memory_client(core.rpc_service());
    let asked = tokio::spawn(async move {
        let restart = json!({"spaceId":"project","action":"restart"});
        leaving
            .call(methods::CONTROL_PROJECT_WINDOWS_VM, restart)
            .await
    });
    let called = |line: &str| {
        let calls = std::fs::read_to_string(&calls).unwrap();
        calls.lines().any(|call| call == line)
    };
    while !called("restart") {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    asked.abort();
    let restarted = loop {
        let step = read(None).await.unwrap()["history"]["steps"][0].clone();
        if step["running"] != true {
            break step;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    assert_eq!(restarted["kind"], "restart");
    assert!(restarted["failed"].is_null(), "{restarted}");
    assert!(called("restarted"));
    for action in ["restart", "force_stop"] {
        control(action, None).await.unwrap();
    }
    control("start", None).await.unwrap();

    // A command is needed where one runs, and an unknown action is refused
    // before anything reaches the VM.
    for (action, command) in [
        ("exec", None),
        ("launch", Some("  ")),
        ("format", None),
        ("send", None),
        ("snapshot", Some("save")),
    ] {
        assert!(control(action, command).await.is_err(), "{action}");
    }
    let ran = std::fs::read_to_string(&calls).unwrap();
    for call in [
        "diag",
        "exec --timeout 120 -- hostname",
        "launch -- notepad.exe",
        "view",
        &format!("copy -- {}/a b.txt /tmp/d Desktop", temp.path().display()),
        "copy -- /tmp/c.txt Desktop/c (3).txt",
        "restart",
        "kill",
    ] {
        assert!(ran.lines().any(|line| line == call), "{call} not in {ran}");
    }
    assert!(!ran.contains("format"));
    // A project that is not connected has nothing to run in.
    let unconnected = app
        .call_as::<Value>(
            methods::CONTROL_PROJECT_WINDOWS_VM,
            json!({"spaceId":"other","action":"diagnostics"}),
        )
        .await;
    assert!(unconnected.unwrap_err().to_string().contains("Connect"));

    // Another project's chat has no VM, and no chat acts for another.
    let error = tools(&core, "other-chat")
        .call("vm_exec", json!({"command":"hostname"}))
        .await
        .unwrap_err();
    assert!(error.contains("not connected"), "{error}");
    let other = agent(&core, "other-chat")
        .call(
            methods::CHAT_WINDOWS_VM,
            json!({"chatId":"project-chat","action":"status"}),
        )
        .await;
    assert!(other.is_err());

    // Starting the service the project names starts the VM with its ports;
    // another service doesn't.
    app.call(
        methods::SAVE_WORKTREE_SETTINGS,
        json!({"spaceId":"project","databases":[],"settings":WorktreeSettings {
            dependencies: WorktreeDependencyMode::Skip,
            ..Default::default()
        }}),
    )
    .await
    .unwrap();
    app.call(
        methods::SAVE_PROJECT_TERMINALS,
        json!({"spaceId":"project","config":ProjectTerminalConfig { services: vec![service("api"), service("web")] }}),
    )
    .await
    .unwrap();
    std::fs::write(&calls, "").unwrap();
    let up = format!(
        "up --json --owner {} --to-vm 3000,3001",
        temp.path().join("data").display()
    );
    let ups = || {
        std::fs::read_to_string(&calls)
            .unwrap()
            .lines()
            .filter(|line| line.starts_with("up "))
            .map(str::to_owned)
            .collect::<Vec<_>>()
    };
    for id in ["api", "web"] {
        app.call(
            methods::CONTROL_PROJECT_TERMINALS,
            json!({"spaceId":"project","serviceId":id,"action":"start"}),
        )
        .await
        .unwrap();
        tokio::time::sleep(Duration::from_millis(700)).await;
        let expected: &[&str] = if id == "api" {
            &[]
        } else {
            &[up.as_str()]
        };
        assert_eq!(ups(), expected, "after starting {id}");
    }
    app.call(
        methods::CONTROL_PROJECT_TERMINALS,
        json!({"spaceId":"project","action":"stop"}),
    )
    .await
    .unwrap();

    // Disconnected: the chat loses the VM.
    let view: Value = app
        .call_as(
            methods::SET_PROJECT_WINDOWS_VM,
            json!({"spaceId":"project","enabled":false}),
        )
        .await
        .unwrap();
    assert!(view["settings"].is_null());
    assert!(
        tools(&core, "project-chat")
            .call("vm_status", json!({}))
            .await
            .is_err()
    );
}
