//! The Windows VM over RPC (`crate::windows_vm`, `docs/windows-vm.md`).
//!
//! Two surfaces. The app's project settings connect a project to the VM and
//! choose the ports that cross (`*ProjectWindowsVm`): never for agents. A
//! chat uses the VM its project is connected to (`ChatWindowsVm`): start and
//! stop it, run commands in it, see and drive its screen.
use base64::Engine as _;
use serde::Deserialize;
use serde_json::{Value, json};
use zeron_rpc::{Caller, RpcError, RpcReply, methods, parse_params};

use super::EngineRpc;
use crate::EngineError;
use crate::windows_vm::history::{self, By, Outcome};
use crate::windows_vm::{self, WindowsVm, live};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProjectParams {
    space_id: String,
    /// `GetProjectWindowsVm`: only whether the project is connected and
    /// how, without asking the VM for its state.
    #[serde(default)]
    brief: bool,
    /// `SetProjectWindowsVm`: connect the project, or disconnect it.
    #[serde(default)]
    enabled: bool,
    #[serde(default)]
    to_vm: Vec<u16>,
    #[serde(default)]
    from_vm: Vec<u16>,
    #[serde(default)]
    viewer: bool,
    #[serde(default)]
    start_with: Vec<String>,
    /// Absent: on.
    #[serde(default)]
    auto_ports: Option<bool>,
    /// `GetProjectWindowsVm`: the history's revision the app has already;
    /// the reply has the steps when there are others by now.
    #[serde(default)]
    history: Option<f64>,
    /// `ControlProjectWindowsVm`: one of [`ACTIONS`].
    #[serde(default)]
    action: Option<String>,
    /// `exec`: PowerShell. `launch`: a command line. `get`: a path in
    /// Windows. `media`: an ISO here. `snapshot`: `save`, `restore` or
    /// `delete`. `step`: its id. `picture`: the mark of the one shown.
    #[serde(default)]
    command: Option<String>,
    /// `send`: files and folders of this machine.
    #[serde(default)]
    paths: Vec<String>,
    /// `snapshot`: which.
    #[serde(default)]
    name: Option<String>,
}

/// What the person does with the VM from the app.
const ACTIONS: &str = "start, stop, restart, force_stop, view, exec, launch, send, get, media, snapshot, snapshots, clipboard, picture, screenshot, step or diagnostics";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChatParams {
    chat_id: String,
    /// `status`, `diagnostics`, `start`, `stop`, `exec`, `launch`,
    /// `screenshot` or `input`.
    action: String,
    /// `exec`: PowerShell. `launch`: a command line.
    #[serde(default)]
    command: Option<String>,
    #[serde(default)]
    cwd: Option<String>,
    #[serde(default)]
    timeout_seconds: Option<u64>,
    /// `input`: `click`, `doubleclick`, `rightclick`, `move`, `type` or `key`.
    #[serde(default)]
    input: Option<String>,
    #[serde(default)]
    x: Option<u32>,
    #[serde(default)]
    y: Option<u32>,
    #[serde(default)]
    text: Option<String>,
    #[serde(default)]
    keys: Vec<String>,
}

/// `work` as a step of the VM's history.
async fn recorded<T>(
    by: &By,
    kind: &str,
    command: Option<&str>,
    work: impl Future<Output = Result<T, EngineError>>,
    outcome: impl FnOnce(&T) -> Outcome,
) -> Result<T, EngineError> {
    let step = history::begin(by, kind, command);
    let result = work.await;
    step.end(match &result {
        Ok(value) => outcome(value),
        Err(error) => Outcome {
            failed: true,
            output: error.to_string(),
            ..Default::default()
        },
    });
    result
}

/// `work` to its end, also when who asked is gone by then (the app closed): a
/// `winvm` killed halfway leaves a VM half started or a snapshot half written.
async fn to_the_end<T: Send + 'static>(
    work: impl Future<Output = Result<T, EngineError>> + Send + 'static,
) -> Result<T, EngineError> {
    tokio::spawn(work)
        .await
        .unwrap_or_else(|e| Err(EngineError::Other(e.to_string())))
}

fn plain<T>(_: &T) -> Outcome {
    Outcome::default()
}

fn ran(result: &Value) -> Outcome {
    let part = |key: &str| result[key].as_str().unwrap_or_default().trim_end();
    let exit = result["exitCode"].as_i64().map(|code| code as i32);
    let mut output = [part("stdout"), part("stderr")]
        .into_iter()
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    if result["timedOut"] == true {
        output += "\n(No result in time: it may still be running in Windows.)";
    }
    Outcome {
        exit,
        failed: exit != Some(0),
        output,
        image: None,
    }
}

/// "a.txt, b.txt and 3 more".
fn names(paths: &[String]) -> String {
    let named: Vec<_> = paths
        .iter()
        .take(2)
        .map(|path| path.rsplit('/').next().unwrap_or(path))
        .collect();
    let named = named.join(", ");
    match paths.len().saturating_sub(2) {
        0 => named,
        more => format!("{named} and {more} more"),
    }
}

/// A path the person typed: `~/` is their home.
fn typed_path(path: &str) -> String {
    match path.trim().strip_prefix("~/") {
        Some(rest) => crate::repos::home_dir().join(rest).display().to_string(),
        None => path.trim().to_owned(),
    }
}

fn failed(error: crate::EngineError) -> RpcError {
    RpcError::Failed(error.to_string())
}

/// `winvm`'s hints name its own commands; a chat has tools instead.
fn for_chat(error: crate::EngineError) -> RpcError {
    RpcError::Failed(error.to_string().replace("(winvm up)", "(call vm_start)"))
}

/// The VM's state for a reply; an error there (no `winvm`, no VM built) is
/// part of the answer, not a failed request.
async fn vm_state() -> Value {
    said(windows_vm::status().await)
}

fn said(status: Result<Value, EngineError>) -> Value {
    status.unwrap_or_else(
        |error| json!({"state": "unavailable", "error": error.to_string()}),
    )
}

/// The same for the panel, which asks all the time: from the running watch,
/// with Windows' health, which of its ports something answers on here, and
/// how many a start would connect.
async fn vm_now() -> Value {
    let mut vm = said(live::state().await);
    if vm["state"] == "stopped" {
        vm["wouldConnect"] = json!(windows_vm::ports_to_connect().await);
    } else if let Ok(ports) = serde_json::from_value::<Vec<u16>>(vm["toVm"].clone()) {
        vm["answering"] = json!(live::answering(&ports));
    }
    vm
}

/// Windows up for something the person asked of it: started if it is off.
async fn up_for(vm: &WindowsVm, by: &By) -> Result<(), RpcError> {
    if live::state().await.is_ok_and(|now| now["state"] == "running") {
        return Ok(());
    }
    start(vm, by).await.map(drop).map_err(failed)
}

/// Start it, as a step when it wasn't up already (its ports are connected
/// anew either way).
async fn start(vm: &WindowsVm, by: &By) -> Result<Value, EngineError> {
    let (vm, by) = (vm.clone(), by.clone());
    to_the_end(async move {
        if live::state().await.is_ok_and(|now| now["state"] == "running") {
            return windows_vm::start(&vm).await;
        }
        recorded(&by, "start", None, windows_vm::start(&vm), plain).await
    })
    .await
}

impl EngineRpc {
    /// The app's view of one project's Windows VM: whether it is connected
    /// and how, and the VM's state. Connecting it, and starting or stopping
    /// the VM from here, is the person's.
    pub(super) async fn project_windows_vm(
        &self,
        method: &str,
        params: Value,
    ) -> Result<RpcReply, RpcError> {
        if matches!(zeron_rpc::caller(), Caller::Agent { .. }) {
            return Err(RpcError::Failed(
                "A project's Windows VM is set up in Zeron's project settings".into(),
            ));
        }
        let p: ProjectParams = parse_params(params)?;
        let space = self.local_project_action_space(&p.space_id)?;
        let root = std::path::PathBuf::from(&space.path);
        if method == methods::SET_PROJECT_WINDOWS_VM {
            if p.enabled {
                windows_vm::enable(WindowsVm {
                    root: root.clone(),
                    to_vm: p.to_vm,
                    from_vm: p.from_vm,
                    viewer: p.viewer,
                    start_with: p.start_with,
                    auto_ports: p.auto_ports.unwrap_or(true),
                })
                .map_err(failed)?;
            } else {
                windows_vm::disable(&root).map_err(failed)?;
            }
        }
        let settings = windows_vm::for_root(&root).map_err(failed)?;
        // What the action answered: the diagnostics, a command's output, the
        // screen. The VM's own state follows in `vm` (not with the screen).
        let mut result = Value::Null;
        if method == methods::CONTROL_PROJECT_WINDOWS_VM {
            let vm = settings.as_ref().ok_or_else(|| {
                RpcError::Failed("Connect this project to the Windows VM first".into())
            })?;
            let command = || {
                p.command
                    .as_deref()
                    .filter(|command| !command.trim().is_empty())
                    .ok_or_else(|| RpcError::BadParams("command is required".into()))
            };
            let by = By::you();
            result = match p.action.as_deref().unwrap_or_default() {
                "start" => {
                    start(vm, &by).await.map_err(failed)?;
                    Value::Null
                }
                kind @ ("stop" | "restart" | "force_stop" | "view") => {
                    let kind = kind.to_owned();
                    let work = async move {
                        let work = async {
                            match kind.as_str() {
                                "stop" => windows_vm::stop().await,
                                "restart" => windows_vm::restart().await,
                                "force_stop" => windows_vm::force_stop().await,
                                _ => windows_vm::view().await,
                            }
                        };
                        recorded(&by, &kind, None, work, plain).await
                    };
                    to_the_end(work).await.map_err(failed)?;
                    Value::Null
                }
                "exec" => {
                    let command = command()?;
                    up_for(vm, &by).await?;
                    let work = windows_vm::exec(command, None, 120);
                    recorded(&by, "exec", Some(command), work, ran).await.map_err(failed)?
                }
                "launch" => {
                    let command = command()?;
                    up_for(vm, &by).await?;
                    let work = windows_vm::launch(command);
                    recorded(&by, "launch", Some(command), work, plain).await.map_err(failed)?;
                    json!({"launched": true})
                }
                "send" => {
                    let paths: Vec<String> = p.paths.iter().map(|path| typed_path(path)).collect();
                    if paths.is_empty() {
                        return Err(RpcError::BadParams("paths are required".into()));
                    }
                    up_for(vm, &by).await?;
                    let work = windows_vm::send(&paths);
                    let sent = names(&paths);
                    let renamed = recorded(&by, "send", Some(&sent), work, |renamed: &Vec<String>| Outcome {
                        output: match renamed.is_empty() {
                            true => String::new(),
                            false => format!("On the desktop as {}", renamed.join(", ")),
                        },
                        ..Default::default()
                    })
                    .await
                    .map_err(failed)?;
                    match renamed.is_empty() {
                        true => Value::Null,
                        false => json!({"renamed": renamed}),
                    }
                }
                "get" => {
                    let path = command()?.trim();
                    let work = windows_vm::get(path);
                    let to = recorded(&by, "get", Some(path), work, |to: &String| Outcome {
                        output: to.clone(),
                        ..Default::default()
                    })
                    .await
                    .map_err(failed)?;
                    json!({"path": to})
                }
                "media" => {
                    let iso = typed_path(command()?);
                    let work = windows_vm::media(&iso);
                    let name = names(std::slice::from_ref(&iso));
                    let drive = recorded(&by, "media", Some(&name), work, |drive: &String| Outcome {
                        output: format!("Drive {drive}:"),
                        ..Default::default()
                    })
                    .await
                    .map_err(failed)?;
                    json!({"drive": drive})
                }
                "snapshots" => windows_vm::snapshots().await.map_err(failed)?,
                "snapshot" => {
                    let name = p.name.as_deref().map(str::trim).filter(|name| !name.is_empty());
                    let name = name.ok_or_else(|| RpcError::BadParams("name is required".into()))?;
                    let operation = command()?;
                    let kind = match operation {
                        "save" => "snapshot",
                        "restore" => "snapshot_restore",
                        "delete" => "snapshot_delete",
                        _ => return Err(RpcError::BadParams("save, restore or delete".into())),
                    };
                    let (operation, name) = (operation.to_owned(), name.to_owned());
                    let work = async move {
                        let work = windows_vm::snapshot(&operation, &name);
                        recorded(&by, kind, Some(&name), work, plain).await
                    };
                    to_the_end(work).await.map_err(failed)?;
                    windows_vm::snapshots().await.map_err(failed)?
                }
                "clipboard" => {
                    let work = windows_vm::clipboard(p.enabled);
                    let what = if p.enabled { "on" } else { "off" };
                    recorded(&by, "clipboard", Some(what), work, plain).await.map_err(failed)?;
                    Value::Null
                }
                "picture" => live::picture(p.command.as_deref()).await.map_err(failed)?,
                "screenshot" => {
                    let (png, _) = windows_vm::screenshot().await.map_err(failed)?;
                    json!({
                        "mimeType": "image/png",
                        "data": base64::engine::general_purpose::STANDARD.encode(png),
                    })
                }
                "step" => history::whole(command()?)
                    .ok_or_else(|| RpcError::Failed("That step is no longer kept".into()))?,
                "diagnostics" => windows_vm::diagnostics().await.map_err(failed)?,
                _ => return Err(RpcError::BadParams(format!("action: {ACTIONS}"))),
            };
        }
        // Not with what the panel only looks at: it reads the VM's state on
        // its own schedule.
        let looks = matches!(
            p.action.as_deref(),
            Some("picture" | "screenshot" | "step" | "snapshots")
        );
        let (vm, history) = match p.brief || looks {
            true => (Value::Null, None),
            false if settings.is_none() => (vm_state().await, None),
            false => (vm_now().await, history::since(p.history.map(|r| r as u64))),
        };
        Ok(RpcReply::Value(json!({
            "available": windows_vm::available(),
            "settings": settings,
            "vm": vm,
            "history": history,
            "result": result,
        })))
    }

    /// The calling chat's use of its project's Windows VM. Reading its state
    /// and screen is any chat's; changing anything there (starting it,
    /// commands, input) needs a chat that may run commands at all.
    pub(super) async fn chat_windows_vm(&self, params: Value) -> Result<RpcReply, RpcError> {
        let p: ChatParams = parse_params(params)?;
        if let Caller::Agent { chat } = zeron_rpc::caller()
            && chat.as_deref() != Some(&p.chat_id)
        {
            return Err(RpcError::Failed(
                "Windows VM tools act for the calling chat only".into(),
            ));
        }
        let chat = self
            .workspace
            .chat(&p.chat_id)
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .ok_or_else(|| RpcError::Failed("Chat not found".into()))?;
        if chat.device_id != self.doc_host.device_id() {
            return Err(RpcError::Failed(
                "Windows VM tools require a chat on this device".into(),
            ));
        }
        let space = chat
            .space_id
            .as_deref()
            .map(|id| self.local_project_action_space(id))
            .transpose()?
            .ok_or_else(|| RpcError::Failed("This chat has no project".into()))?;
        let vm = windows_vm::for_root(std::path::Path::new(&space.path))
            .map_err(failed)?
            .ok_or_else(|| {
                RpcError::Failed(
                    "This project is not connected to a Windows VM. The person connects it in Project settings → Environment → Windows VM, or with zeron vm enable.".into(),
                )
            })?;
        if !matches!(p.action.as_str(), "status" | "diagnostics" | "screenshot") {
            self.require_full_access(&p.chat_id, "Using the Windows VM")?;
        }
        let text = |value: Option<String>, what: &str| {
            value
                .filter(|v| !v.trim().is_empty())
                .ok_or_else(|| RpcError::BadParams(format!("{what} is required")))
        };
        let by = By {
            who: "agent".into(),
            agent: chat.config.as_ref().map(|c| c.harness.as_str().to_owned()),
            chat: Some(chat.id.clone()),
            chat_title: chat.title.clone(),
        };
        let reply = match p.action.as_str() {
            "status" => json!({"project": vm, "vm": vm_state().await}),
            "diagnostics" => windows_vm::diagnostics().await.map_err(for_chat)?,
            "start" => {
                json!({"project": vm, "vm": start(&vm, &by).await.map_err(for_chat)?})
            }
            "stop" => {
                let work =
                    async move { recorded(&by, "stop", None, windows_vm::stop(), plain).await };
                to_the_end(work).await.map_err(for_chat)?;
                json!({"vm": vm_state().await})
            }
            "exec" => {
                let command = text(p.command, "command")?;
                let timeout = p.timeout_seconds.unwrap_or(120).clamp(1, 600);
                let work = windows_vm::exec(&command, p.cwd.as_deref(), timeout);
                recorded(&by, "exec", Some(&command), work, ran)
                    .await
                    .map_err(for_chat)?
            }
            "launch" => {
                let command = text(p.command, "command")?;
                let work = windows_vm::launch(&command);
                recorded(&by, "launch", Some(&command), work, plain)
                    .await
                    .map_err(for_chat)?;
                json!({"launched": true})
            }
            "screenshot" => {
                let work = async {
                    let (png, _) = windows_vm::screenshot().await?;
                    // (Kept small beside the history, for the person to see.)
                    let kept = png.clone();
                    let small = tokio::task::spawn_blocking(move || {
                        live::jpeg(image::load_from_memory(&kept).ok()?, 1280).ok()
                    });
                    Ok((png, small.await.ok().flatten()))
                };
                let seen = |(_, small): &(Vec<u8>, Option<Vec<u8>>)| Outcome {
                    image: small.clone(),
                    ..Default::default()
                };
                let (png, _) = recorded(&by, "picture", None, work, seen)
                    .await
                    .map_err(for_chat)?;
                json!({
                    "mimeType": "image/png",
                    "data": base64::engine::general_purpose::STANDARD.encode(png),
                })
            }
            "input" => {
                let kind = text(p.input, "input")?;
                let values = match kind.as_str() {
                    "click" | "doubleclick" | "rightclick" | "move" => match (p.x, p.y) {
                        (Some(x), Some(y)) => vec![x.to_string(), y.to_string()],
                        _ => return Err(RpcError::BadParams(format!("{kind} needs x and y"))),
                    },
                    "type" => vec![text(p.text, "text")?],
                    "key" if !p.keys.is_empty() => p.keys,
                    "key" => return Err(RpcError::BadParams("key needs keys".into())),
                    _ => {
                        return Err(RpcError::BadParams(
                            "input: click, doubleclick, rightclick, move, type or key".into(),
                        ));
                    }
                };
                let what = format!("{kind} {}", values.join(" "));
                let work = windows_vm::input(&kind, &values);
                recorded(&by, "input", Some(&what), work, plain)
                    .await
                    .map_err(for_chat)?;
                json!({"sent": true})
            }
            _ => {
                return Err(RpcError::BadParams(
                    "action: status, diagnostics, start, stop, exec, launch, screenshot or input"
                        .into(),
                ));
            }
        };
        Ok(RpcReply::Value(reply))
    }
}
