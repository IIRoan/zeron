//! A project's Windows VM (`docs/windows-vm.md`): which projects may use the
//! VM on this machine, which of their ports cross to it, and the `winvm`
//! tool (`scripts/winvm`) that runs it.
//!
//! - The VM itself (disk, QEMU, its SSH key) belongs to `winvm`, outside the
//!   engine's data. The engine keeps only the registry
//!   (`<data dir>/windows-vm.json`) and runs `winvm` for the projects in it.
//! - The registry is written by `zeron vm` and the app's project settings,
//!   never by an agent: an agent can use its project's VM, not connect it to
//!   more of this machine.
//! - The guest reaches the internet and the listed `to_vm` ports, nothing
//!   else here: not this machine's other localhost ports, so not Zeron's own
//!   either. That is `winvm`'s network setup; nothing in this module widens it.
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::EngineError;

pub mod history;
pub mod link;
pub mod live;

/// Ports listed per direction, at most.
pub const MAX_PORTS: usize = 64;
/// What a tool call returns of a command's output, per stream (its end).
const OUTPUT_LIMIT: usize = 100_000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowsVm {
    /// The project's main folder.
    pub root: PathBuf,
    /// Ports on this machine the VM reaches on its own localhost (the
    /// project's dev servers: a sandboxed project's published ports).
    #[serde(default)]
    pub to_vm: Vec<u16>,
    /// VM ports this machine reaches on its localhost (a debugger).
    #[serde(default)]
    pub from_vm: Vec<u16>,
    /// Open the viewer window when the VM starts.
    #[serde(default)]
    pub viewer: bool,
    /// Names of the project's services that start the VM with them (the
    /// Windows app's own service): starting one starts the VM too.
    #[serde(default)]
    pub start_with: Vec<String>,
    /// Connect the ports the project's servers listen on (in any of its
    /// worktrees, sandboxed or not) without listing them: `to_vm` then only
    /// adds to them.
    #[serde(default = "yes")]
    pub auto_ports: bool,
    /// Ids of the project's services that start with Windows. Absent: all
    /// but its databases (those start as services need them).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub services: Option<Vec<String>>,
}

fn yes() -> bool {
    true
}

#[derive(Default, Serialize, Deserialize)]
struct Registry {
    #[serde(default)]
    projects: Vec<WindowsVm>,
    /// The chat the person gave the VM to.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    link: Option<link::Link>,
}

fn data_dir() -> PathBuf {
    std::env::var_os("ZERON_DATA_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::repos::home_dir().join(".zeron"))
}

fn registry_path() -> PathBuf {
    data_dir().join("windows-vm.json")
}

fn load() -> Result<Registry, EngineError> {
    match std::fs::read(registry_path()) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(|e| {
            EngineError::Other(format!(
                "{} is unreadable ({e}): fix it, or run zeron vm disable",
                registry_path().display()
            ))
        }),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Registry::default()),
        Err(e) => Err(e.into()),
    }
}

/// Change the saved registry, one at a time.
fn change<T>(
    edit: impl FnOnce(&mut Registry) -> Result<T, EngineError>,
) -> Result<T, EngineError> {
    static CHANGING: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _changing = CHANGING.lock().unwrap_or_else(|e| e.into_inner());
    let mut registry = load()?;
    let out = edit(&mut registry)?;
    std::fs::create_dir_all(data_dir())?;
    let mut file = tempfile::NamedTempFile::new_in(data_dir())?;
    std::io::Write::write_all(
        &mut file,
        &serde_json::to_vec_pretty(&registry).map_err(|e| EngineError::Other(e.to_string()))?,
    )?;
    file.persist(registry_path()).map_err(|e| e.error)?;
    Ok(out)
}

fn resolve(path: &Path) -> PathBuf {
    path.canonicalize().unwrap_or_else(|_| path.to_path_buf())
}

/// Sorted, without repeats; refuses port 0, too many, and a port listed in
/// both directions (each side would need it free and taken at once).
fn normalize(mut vm: WindowsVm) -> Result<WindowsVm, EngineError> {
    for (what, ports) in [
        ("to the VM", &mut vm.to_vm),
        ("from the VM", &mut vm.from_vm),
    ] {
        ports.sort_unstable();
        ports.dedup();
        if ports.contains(&0) {
            return Err(EngineError::Other(format!(
                "Port 0 can't be connected {what}"
            )));
        }
        if ports.len() > MAX_PORTS {
            return Err(EngineError::Other(format!(
                "At most {MAX_PORTS} ports can be connected {what}"
            )));
        }
    }
    if let Some(port) = vm.to_vm.iter().find(|port| vm.from_vm.contains(port)) {
        return Err(EngineError::Other(format!(
            "Port {port} is listed in both directions: it can only go one way"
        )));
    }
    vm.start_with = vm
        .start_with
        .iter()
        .map(|name| name.trim().to_owned())
        .collect();
    vm.start_with.retain(|name| !name.is_empty());
    vm.start_with.sort_unstable();
    vm.start_with.dedup();
    Ok(vm)
}

/// Whether one of the services `started` (their names) is one the project
/// starts the VM with.
fn starts_with(vm: &WindowsVm, started: &[&str]) -> bool {
    vm.start_with.iter().any(|name| {
        started
            .iter()
            .any(|service| service.trim().eq_ignore_ascii_case(name))
    })
}

/// A service start for the project at `root`: when it names one of the
/// project's `start_with` services, start the VM too, in the background.
/// The service's own start never waits for Windows or fails with it; the
/// settings page and `vm_status` show how the VM's start went.
pub fn start_with_services(root: &Path, started: &[&str]) {
    let Ok(Some(vm)) = for_root(root) else {
        return;
    };
    if !starts_with(&vm, started) {
        return;
    }
    tokio::spawn(async move {
        let up = live::state()
            .await
            .is_ok_and(|now| now["state"] == "running");
        // (Already up, only its ports are looked at: nothing happened.)
        let step = (!up).then(|| history::begin(&history::By::windows(), "start", None));
        let started = start(&vm).await;
        if let Some(step) = step {
            step.end(history::Outcome {
                failed: started.is_err(),
                output: started.as_ref().err().map(ToString::to_string).unwrap_or_default(),
                ..Default::default()
            });
        }
        match started {
            Ok(status) => {
                if let Some(error) = status["tunnelError"].as_str() {
                    tracing::warn!(
                        error,
                        "windows vm: started with a service, ports not connected"
                    );
                }
            }
            Err(error) => tracing::warn!(%error, "windows vm: couldn't start with a service"),
        }
    });
}

/// Every project connected to the VM.
pub fn projects() -> Result<Vec<WindowsVm>, EngineError> {
    Ok(load()?.projects)
}

/// The project at `root` (exactly), if it is connected to the VM.
pub fn for_root(root: &Path) -> Result<Option<WindowsVm>, EngineError> {
    let root = resolve(root);
    Ok(projects()?.into_iter().find(|vm| vm.root == root))
}

/// Connect a project to the VM, or replace how it is connected. Starts
/// nothing: [`start`] does.
pub fn enable(mut vm: WindowsVm) -> Result<WindowsVm, EngineError> {
    if !vm.root.is_dir() {
        return Err(EngineError::Other(format!(
            "{} is not a folder",
            vm.root.display()
        )));
    }
    vm.root = resolve(&vm.root);
    let vm = normalize(vm)?;
    change(|Registry { projects, .. }| {
        projects.retain(|other| other.root != vm.root);
        projects.push(vm.clone());
        projects.sort_by(|a, b| a.root.cmp(&b.root));
        Ok(())
    })?;
    Ok(vm)
}

/// Stop treating `root` as connected. The VM itself is left as it is.
pub fn disable(root: &Path) -> Result<(), EngineError> {
    let root = resolve(root);
    change(|Registry { projects, .. }| {
        let before = projects.len();
        projects.retain(|vm| vm.root != root);
        if projects.len() == before {
            return Err(EngineError::Other(format!(
                "{} is not connected to the Windows VM",
                root.display()
            )));
        }
        Ok(())
    })
}

/// `winvm`: `ZERON_WINVM`, else the one installed with this engine, else
/// `~/.local/bin/winvm`, else on `PATH`.
pub fn tool() -> PathBuf {
    if let Some(path) = std::env::var_os("ZERON_WINVM") {
        return PathBuf::from(path);
    }
    let own = std::env::current_exe()
        .ok()
        .and_then(|exe| Some(exe.parent()?.join("winvm/winvm")));
    if let Some(own) = own.filter(|own| own.is_file()) {
        return own;
    }
    let local = crate::repos::home_dir().join(".local/bin/winvm");
    if local.is_file() {
        local
    } else {
        PathBuf::from("winvm")
    }
}

/// Whether this machine can run the VM at all.
pub fn available() -> bool {
    if !cfg!(target_os = "linux") {
        return false;
    }
    let tool = tool();
    tool.is_file()
        || std::env::var_os("PATH")
            .is_some_and(|path| std::env::split_paths(&path).any(|dir| dir.join(&tool).is_file()))
}

struct Ran {
    code: Option<i32>,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
}

impl Ran {
    fn error(&self) -> EngineError {
        let text = String::from_utf8_lossy(&self.stderr);
        let text = text.trim().trim_start_matches("winvm: ");
        EngineError::Other(if text.is_empty() {
            format!("winvm failed (exit {:?})", self.code)
        } else {
            text.to_owned()
        })
    }
}

/// `winvm`, with a place of its own for Python's compiled files: on a
/// read-only system Python compiles its library anew each time, four fifths of
/// what a short `winvm` takes.
fn command() -> tokio::process::Command {
    let mut command = tokio::process::Command::new(tool());
    command.env("PYTHONPYCACHEPREFIX", data_dir().join("cache/winvm"));
    command
}

/// Whose ports these are to `winvm`: another Zeron on this machine keeps its
/// own beside them.
fn owner() -> String {
    data_dir().to_string_lossy().into_owned()
}

/// Run `winvm args`, stopping it at `timeout`.
async fn run(args: &[&str], timeout: Duration) -> Result<Ran, EngineError> {
    let mut command = command();
    command
        .args(args)
        .stdin(std::process::Stdio::null())
        .kill_on_drop(true);
    let output = tokio::time::timeout(timeout, command.output())
        .await
        .map_err(|_| {
            EngineError::Other(format!(
                "winvm {} gave no result within {} s",
                args.first().copied().unwrap_or_default(),
                timeout.as_secs()
            ))
        })?
        .map_err(|e| {
            EngineError::Other(format!(
                "Can't run {} ({e}): see docs/windows-vm.md for its setup",
                tool().display()
            ))
        })?;
    Ok(Ran {
        code: output.status.code(),
        stdout: output.stdout,
        stderr: output.stderr,
    })
}

fn port_list(ports: &[u16]) -> String {
    ports
        .iter()
        .map(u16::to_string)
        .collect::<Vec<_>>()
        .join(",")
}

/// `winvm up`'s (or `winvm ports`') arguments for these ports.
fn port_args(command: &str, ports: &Ports, viewer: bool) -> Vec<String> {
    let mut args = vec![
        command.to_owned(),
        "--json".to_owned(),
        "--owner".to_owned(),
        owner(),
    ];
    if !ports.to_vm.is_empty() {
        args.extend(["--to-vm".to_owned(), port_list(&ports.to_vm)]);
    }
    if !ports.from_vm.is_empty() {
        args.extend(["--from-vm".to_owned(), port_list(&ports.from_vm)]);
    }
    if viewer {
        args.push("--view".to_owned());
    }
    args
}

/// The ports that cross, each way.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Ports {
    to_vm: Vec<u16>,
    from_vm: Vec<u16>,
}

/// A project's folders: its main one and where its worktrees are made.
fn folders(vm: &WindowsVm) -> [PathBuf; 2] {
    [vm.root.clone(), crate::sandbox::default_worktrees(&vm.root)]
}

/// The ports every connected project has: the ones each lists, and for a
/// project with `auto_ports` the ones in `listening` (a server's folder and
/// port) under its folders. Never a port this machine keeps for itself
/// (`reserved`) or a privileged one found listening; a port a project wants
/// from the VM stays that way. At most [`MAX_PORTS`], listed ports first.
fn wanted_ports(projects: &[WindowsVm], listening: &[(PathBuf, u16)], reserved: &[u16]) -> Ports {
    let mut from_vm: Vec<u16> = projects.iter().flat_map(|vm| vm.from_vm.clone()).collect();
    from_vm.sort_unstable();
    from_vm.dedup();
    from_vm.truncate(MAX_PORTS);
    let allowed = |port: &u16| !from_vm.contains(port) && !reserved.contains(port);
    let mut to_vm: Vec<u16> = projects
        .iter()
        .flat_map(|vm| vm.to_vm.clone())
        .filter(allowed)
        .collect();
    to_vm.sort_unstable();
    to_vm.dedup();
    let automatic: Vec<[PathBuf; 2]> = projects
        .iter()
        .filter(|vm| vm.auto_ports)
        .map(folders)
        .collect();
    let mut found: Vec<u16> = listening
        .iter()
        .filter(|(folder, port)| {
            *port >= 1024
                && allowed(port)
                && automatic
                    .iter()
                    .any(|own| own.iter().any(|dir| folder.starts_with(dir)))
        })
        .map(|(_, port)| *port)
        .filter(|port| !to_vm.contains(port))
        .collect();
    found.sort_unstable();
    found.dedup();
    to_vm.extend(found);
    to_vm.truncate(MAX_PORTS);
    to_vm.sort_unstable();
    Ports { to_vm, from_vm }
}

/// Every server listening on this machine's loopback now, as its folder and
/// port (sandbox containers' published servers included). `None`: the scan
/// itself failed, which is not "nothing listens".
async fn listening() -> Option<Vec<(PathBuf, u16)>> {
    tokio::task::spawn_blocking(|| {
        let mut origins = zeron_preview::discovery::Origins::default();
        zeron_preview::discovery::listeners(&mut origins).map(|found| {
            found
                .into_iter()
                .map(|listener| (listener.cwd, listener.address.port()))
                .collect()
        })
    })
    .await
    .ok()
    .flatten()
}

fn reserved() -> Vec<u16> {
    let mut ports = crate::sandbox::reserved_ports(&[]);
    ports.extend(zeron_harness::agent_ports::reserved());
    ports
}

/// How long a port stays connected after its server stopped listening: a
/// dev server that restarts keeps its port.
const PORT_LINGER: Duration = Duration::from_secs(45);
/// How often the VM's own ports are compared with the wanted ones while
/// those don't change.
const PORT_RECHECK: Duration = Duration::from_secs(30);

/// The ports a running VM has connected for `owner`, from its status.
fn connected_ports(vm: &Value, owner: &str) -> Ports {
    let own = match &vm["owners"] {
        Value::Null => vm,
        owners => &owners[owner],
    };
    let ports = |key: &str| serde_json::from_value(own[key].clone()).unwrap_or_default();
    Ports {
        to_vm: ports("toVm"),
        from_vm: ports("fromVm"),
    }
}

/// While the engine runs: keep the running VM's ports the ones the connected
/// projects' servers listen on, so nobody lists a worktree's ports by hand.
/// Ports are added and dropped on the live connection (`winvm ports`); the
/// ones that stay keep their open connections.
pub fn keep_ports_current() {
    static STARTED: std::sync::OnceLock<()> = std::sync::OnceLock::new();
    if STARTED.set(()).is_err() || !cfg!(target_os = "linux") {
        return;
    }
    tokio::spawn(async move {
        let mut seen: std::collections::HashMap<(PathBuf, u16), std::time::Instant> =
            Default::default();
        // What the VM was last asked for, and when it was last looked at.
        let mut asked: Option<Ports> = None;
        let mut checked = std::time::Instant::now();
        let mut idle = 0u32;
        loop {
            tokio::time::sleep(Duration::from_secs(5)).await;
            let projects = projects().unwrap_or_default();
            if !projects.iter().any(|vm| vm.auto_ports) || !available() {
                asked = None;
                continue;
            }
            // A stopped VM is asked about only every half minute.
            if idle > 0 {
                idle -= 1;
                continue;
            }
            let Some(found) = listening().await else {
                continue;
            };
            let now = std::time::Instant::now();
            for server in found {
                seen.insert(server, now);
            }
            seen.retain(|_, last| now.duration_since(*last) < PORT_LINGER);
            let lingering: Vec<(PathBuf, u16)> = seen.keys().cloned().collect();
            let wanted = wanted_ports(&projects, &lingering, &reserved());
            // Unchanged ports are still compared with the VM's own now and
            // then: one started again outside Zeron (`winvm down`, `winvm
            // up`) comes back without them.
            if asked.as_ref() == Some(&wanted) && checked.elapsed() < PORT_RECHECK {
                continue;
            }
            checked = std::time::Instant::now();
            let vm = status()
                .await
                .ok()
                .filter(|vm| vm["state"].as_str() == Some("running"));
            let Some(vm) = vm else {
                asked = None;
                idle = 5;
                continue;
            };
            if connected_ports(&vm, &owner()) != wanted {
                let args = port_args("ports", &wanted, false);
                let args: Vec<&str> = args.iter().map(String::as_str).collect();
                match run(&args, Duration::from_secs(60)).await {
                    Ok(ran) if ran.code == Some(0) => {
                        tracing::info!(to_vm = ?wanted.to_vm, "windows vm: ports connected")
                    }
                    // Some are taken on the other side (the rest crossed), or
                    // the VM took none. Said once per try: the next
                    // comparison with the VM's own ports tries again.
                    Ok(ran) => {
                        tracing::warn!(error = %ran.error(), "windows vm: ports not all connected")
                    }
                    Err(error) => tracing::warn!(%error, "windows vm: couldn't connect ports"),
                }
            }
            asked = Some(wanted);
        }
    });
}

/// The VM as `winvm status --json` reports it: `state` is `stopped`,
/// `starting` or `running`; `toVm` / `fromVm` are the connected ports.
pub async fn status() -> Result<Value, EngineError> {
    let ran = run(&["status", "--json"], Duration::from_secs(20)).await?;
    if ran.code != Some(0) {
        return Err(ran.error());
    }
    serde_json::from_slice(&ran.stdout)
        .inspect(link::seen)
        .map_err(|e| EngineError::Other(format!("winvm status: {e}")))
}

/// Start the VM if it is not running, wait for Windows, and connect the
/// connected projects' ports (`vm` decides whether the viewer opens).
/// Returns its status; a `tunnelError` there means the VM is up but some
/// ports are not connected.
pub async fn start(vm: &WindowsVm) -> Result<Value, EngineError> {
    let ports = wanted_now().await?;
    let args = port_args("up", &ports, vm.viewer);
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let ran = run(&args, Duration::from_secs(700)).await?;
    match serde_json::from_slice::<Value>(&ran.stdout) {
        Ok(status) => {
            live::found(&status);
            Ok(status)
        }
        Err(_) => Err(ran.error()),
    }
}

async fn wanted_now() -> Result<Ports, EngineError> {
    Ok(wanted_ports(
        &projects()?,
        &listening().await.unwrap_or_default(),
        &reserved(),
    ))
}

/// The ports a start would connect into the VM now.
pub async fn ports_to_connect() -> Vec<u16> {
    wanted_now().await.unwrap_or_default().to_vm
}

/// The guest's health in one reading: load, memory, disk, display, its
/// biggest processes, listening ports, stopped services and the last hour's
/// errors (`winvm diag`).
pub async fn diagnostics() -> Result<Value, EngineError> {
    let ran = run(&["diag"], Duration::from_secs(120)).await?;
    match serde_json::from_slice::<Value>(&ran.stdout) {
        Ok(health) if ran.code == Some(0) => Ok(health),
        _ => Err(ran.error()),
    }
}

/// `winvm args`, for its text (nothing for most) or why it failed.
async fn done(args: &[&str], timeout: u64) -> Result<String, EngineError> {
    let ran = run(args, Duration::from_secs(timeout)).await?;
    if ran.code == Some(0) {
        Ok(String::from_utf8_lossy(&ran.stdout).trim().to_owned())
    } else {
        Err(ran.error())
    }
}

/// Shut Windows down and stop the VM.
pub async fn stop() -> Result<(), EngineError> {
    done(&["down"], 400).await?;
    live::found(&json!({"state": "stopped"}));
    Ok(())
}

/// Switch the VM off without asking Windows, for one that hangs.
pub async fn force_stop() -> Result<(), EngineError> {
    done(&["kill"], 60).await?;
    live::found(&json!({"state": "stopped"}));
    Ok(())
}

/// Restart Windows and wait until it answers; its ports come back by
/// themselves.
pub async fn restart() -> Result<(), EngineError> {
    done(&["restart"], 400).await.map(drop)
}

/// Open the viewer window on this machine's desktop.
pub async fn view() -> Result<(), EngineError> {
    done(&["view"], 20).await.map(drop)
}

/// Copy this machine's files or folders onto the desktop in Windows, beside
/// what is there already; returns the new names of those whose own was taken.
pub async fn send(paths: &[String]) -> Result<Vec<String>, EngineError> {
    let list = r#"Get-ChildItem -Force -Name -LiteralPath "$HOME\Desktop" -ErrorAction Stop"#;
    let there = done(&["exec", "--timeout", "30", "--", list], 60).await?;
    // (To Windows "A.txt" and "a.txt" are one name.)
    let mut taken: std::collections::HashSet<String> =
        there.lines().map(str::to_lowercase).collect();
    let mut together = Vec::new();
    let mut renamed = Vec::new();
    for path in paths {
        let own = Path::new(path).file_name().unwrap_or(path.as_ref());
        let name = numbered(Path::new(own))
            .map(|name| name.to_string_lossy().into_owned())
            .find(|name| taken.insert(name.to_lowercase()))
            .expect("names don't run out");
        if own == name.as_str() {
            together.push(path.as_str());
        } else {
            renamed.push((path, name));
        }
    }
    // One that can't be copied doesn't keep the others here.
    let mut copied = Ok(());
    if !together.is_empty() {
        let args = [&["copy", "--"], &together[..], &["Desktop"]].concat();
        copied = done(&args, 3600).await.map(drop);
    }
    for (path, name) in &renamed {
        let to = format!("Desktop/{name}");
        let one = done(&["copy", "--", path, &to], 3600).await.map(drop);
        copied = copied.and(one);
    }
    copied.map(|()| renamed.into_iter().map(|(_, name)| name).collect())
}

/// Copy a file or folder out of Windows into this machine's Downloads,
/// beside what is there already; returns where it is now.
pub async fn get(path: &str) -> Result<String, EngineError> {
    let downloads = crate::repos::home_dir().join("Downloads");
    std::fs::create_dir_all(&downloads)?;
    let arrived = tempfile::Builder::new()
        .prefix(".from-windows-")
        .tempdir_in(&downloads)?;
    let into = arrived.path().to_string_lossy();
    done(&["copy", "--from-vm", "--", path, &into], 3600).await?;
    let mut out = Vec::new();
    for entry in std::fs::read_dir(arrived.path())? {
        let entry = entry?;
        let to = free_name(&downloads, Path::new(&entry.file_name()));
        std::fs::rename(entry.path(), &to)?;
        out.push(to.display().to_string());
    }
    Ok(out.join("\n"))
}

/// `name`, then "name (2)", "name (3)", …
fn numbered(name: &Path) -> impl Iterator<Item = PathBuf> {
    let stem = name.file_stem().unwrap_or_default().to_string_lossy();
    let extension = name
        .extension()
        .map(|e| format!(".{}", e.to_string_lossy()))
        .unwrap_or_default();
    std::iter::once(name.to_path_buf())
        .chain((2..).map(move |n| format!("{stem} ({n}){extension}").into()))
}

/// `name` in `dir`, or "name (2)", … when there is one already.
fn free_name(dir: &Path, name: &Path) -> PathBuf {
    numbered(name)
        .map(|name| dir.join(name))
        .find(|path| path.symlink_metadata().is_err())
        .expect("names don't run out")
}

/// Put an ISO in the running VM as a disc; returns its drive letter.
pub async fn media(iso: &str) -> Result<String, EngineError> {
    done(&["media", "--", iso], 90).await
}

/// The disk's snapshots: `[{name, at}]`.
pub async fn snapshots() -> Result<Value, EngineError> {
    serde_json::from_str(&done(&["snapshot", "list", "--json"], 30).await?)
        .map_err(|e| EngineError::Other(format!("winvm snapshot: {e}")))
}

/// `save`, `restore` or `delete` a snapshot of the stopped VM.
pub async fn snapshot(operation: &str, name: &str) -> Result<(), EngineError> {
    done(&["snapshot", "--", operation, name], 600).await.map(drop)
}

/// Share text between the clipboards of Windows and this machine.
pub async fn clipboard(shared: bool) -> Result<(), EngineError> {
    done(&["clipboard", if shared { "on" } else { "off" }], 20)
        .await
        .map(drop)
}

fn tail(bytes: &[u8]) -> String {
    let text = String::from_utf8_lossy(bytes);
    if text.len() <= OUTPUT_LIMIT {
        return text.into_owned();
    }
    let mut start = text.len() - OUTPUT_LIMIT;
    while !text.is_char_boundary(start) {
        start += 1;
    }
    format!("[… earlier output dropped]\n{}", &text[start..])
}

/// `winvm`'s own "not running" (3) or "still starting" (4), which it says
/// on stderr and nothing else. A command in the guest may exit with the same
/// codes: that is the command's result.
fn not_running(ran: &Ran) -> bool {
    matches!(ran.code, Some(3 | 4)) && ran.stdout.is_empty() && ran.stderr.starts_with(b"winvm: ")
}

/// Run a PowerShell command in the guest as its administrator. There is no
/// desktop in that session: [`launch`] starts programs with windows.
pub async fn exec(
    command: &str,
    cwd: Option<&str>,
    timeout_secs: u64,
) -> Result<Value, EngineError> {
    let timeout = timeout_secs.to_string();
    let mut args = vec!["exec", "--timeout", &timeout];
    if let Some(cwd) = cwd {
        args.extend(["--cwd", cwd]);
    }
    args.extend(["--", command]);
    let ran = run(&args, Duration::from_secs(timeout_secs + 30)).await?;
    if not_running(&ran) {
        return Err(ran.error());
    }
    Ok(json!({
        "exitCode": ran.code,
        "timedOut": ran.code == Some(124),
        "stdout": tail(&ran.stdout),
        "stderr": tail(&ran.stderr),
    }))
}

/// Start a program on the guest's logged-in desktop.
pub async fn launch(command: &str) -> Result<(), EngineError> {
    done(&["launch", "--", command], 90).await.map(drop)
}

/// The guest's screen as a PNG, and its size.
pub async fn screenshot() -> Result<(Vec<u8>, Value), EngineError> {
    let file = tempfile::Builder::new()
        .prefix("winvm-")
        .suffix(".png")
        .tempfile()?;
    let path = file.path().to_string_lossy().into_owned();
    let ran = run(&["screenshot", &path, "--json"], Duration::from_secs(40)).await?;
    if ran.code != Some(0) {
        return Err(ran.error());
    }
    let info = serde_json::from_slice(&ran.stdout).unwrap_or(Value::Null);
    Ok((std::fs::read(file.path())?, info))
}

/// Pointer and keyboard input on the guest's screen: `action` is `click`,
/// `doubleclick`, `rightclick`, `move` (with `x y`), `type` (text) or `key`
/// (combinations like `ctrl+s`).
pub async fn input(action: &str, values: &[String]) -> Result<(), EngineError> {
    // After `--`: text to type may start with a dash.
    let mut args = vec!["input", action, "--"];
    args.extend(values.iter().map(String::as_str));
    done(&args, 120).await.map(drop)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vm(to_vm: &[u16], from_vm: &[u16]) -> WindowsVm {
        WindowsVm {
            root: "/project".into(),
            to_vm: to_vm.to_vec(),
            from_vm: from_vm.to_vec(),
            viewer: false,
            start_with: Vec::new(),
            auto_ports: false,
            services: None,
        }
    }

    #[test]
    fn a_projects_listening_servers_are_its_ports_without_being_listed() {
        let mut project = vm(&[9000], &[9222]);
        project.auto_ports = true;
        let other = WindowsVm {
            root: "/other".into(),
            ..vm(&[3000], &[])
        };
        let worktree = crate::sandbox::default_worktrees(Path::new("/project")).join("feature");
        let listening = [
            (PathBuf::from("/project/apps/frontend"), 3352),
            (worktree, 3353),
            (PathBuf::from("/project"), 9222), // wanted from the VM: stays that way
            (PathBuf::from("/project"), 27654), // this machine's own
            (PathBuf::from("/project"), 80),   // privileged
            (PathBuf::from("/other/app"), 4000), // a project that lists its ports itself
            (PathBuf::from("/elsewhere"), 5000), // nobody's
        ];
        let ports = wanted_ports(&[project.clone(), other], &listening, &[27654]);
        assert_eq!(ports.to_vm, [3000, 3352, 3353, 9000]);
        assert_eq!(ports.from_vm, [9222]);
        // Listed ports are kept when there are too many.
        let many: Vec<_> = (2000..2100)
            .map(|port| (PathBuf::from("/project"), port))
            .collect();
        let ports = wanted_ports(&[project], &many, &[]);
        assert_eq!(ports.to_vm.len(), MAX_PORTS);
        assert!(ports.to_vm.contains(&9000));
    }

    #[test]
    fn a_registry_without_the_setting_connects_ports_automatically() {
        let old: WindowsVm = serde_json::from_str(r#"{"root":"/project","toVm":[3000]}"#).unwrap();
        assert!(old.auto_ports);
    }

    #[test]
    fn a_registry_from_before_there_were_links_and_services_loads() {
        let old = r#"{"projects":[{"root":"/project","toVm":[3000],"autoPorts":false}]}"#;
        let mut registry: Registry = serde_json::from_str(old).unwrap();
        assert!(registry.link.is_none() && registry.projects[0].services.is_none());
        // Without either it is written as before; with them both come back.
        assert!(!serde_json::to_string(&registry).unwrap().contains("null"));
        registry.projects[0].services = Some(Vec::new());
        registry.link = Some(link::Link {
            chat: "chat".into(),
            title: None,
            agent: None,
            since: 5,
            kept: true,
        });
        let again: Registry =
            serde_json::from_slice(&serde_json::to_vec(&registry).unwrap()).unwrap();
        assert_eq!(again.link, registry.link);
        assert_eq!(again.projects, registry.projects);
    }

    #[test]
    fn a_guest_exit_code_is_not_mistaken_for_a_stopped_vm() {
        let ran = |stdout: &str, stderr: &str| Ran {
            code: Some(3),
            stdout: stdout.into(),
            stderr: stderr.into(),
        };
        assert!(not_running(&ran(
            "",
            "winvm: the VM is not running (winvm up)\n"
        )));
        assert!(!not_running(&ran("", "")));
        assert!(!not_running(&ran("three\n", "")));
        assert!(!not_running(&ran("", "robocopy: files were copied\n")));
    }

    #[test]
    fn the_vm_starts_with_the_services_the_project_names() {
        let mut project = vm(&[3000], &[]);
        project.start_with = vec![" Desktop ".into(), "desktop".into(), "".into()];
        let project = normalize(project).unwrap();
        assert_eq!(project.start_with, ["Desktop", "desktop"]);
        assert!(starts_with(&project, &["api", "desktop"]));
        assert!(!starts_with(&project, &["api", "desktop-mac"]));
        assert!(!starts_with(&vm(&[3000], &[]), &["desktop"]));
    }

    #[test]
    fn ports_are_sorted_deduplicated_and_one_way() {
        let normal = normalize(vm(&[3001, 3000, 3001], &[9222])).unwrap();
        assert_eq!(
            (normal.to_vm, normal.from_vm),
            (vec![3000, 3001], vec![9222])
        );
        for bad in [
            vm(&[0], &[]),
            vm(&[3000], &[3000]),
            vm(&(1..=65).collect::<Vec<_>>(), &[]),
        ] {
            assert!(normalize(bad).is_err());
        }
    }

    #[test]
    fn up_names_only_the_ports_there_are() {
        let owner = owner();
        assert_eq!(
            port_args("up", &Ports::default(), false),
            ["up", "--json", "--owner", &owner]
        );
        let ports = Ports {
            to_vm: vec![3000, 3001],
            from_vm: vec![9222],
        };
        assert_eq!(
            port_args("up", &ports, true),
            [
                "up",
                "--json",
                "--owner",
                &owner,
                "--to-vm",
                "3000,3001",
                "--from-vm",
                "9222",
                "--view"
            ]
        );
    }

    #[test]
    fn another_zerons_ports_are_not_taken_for_ours() {
        let vm = json!({"toVm":[3000,4000],"fromVm":[],"owners":{"us":{"toVm":[3000],"fromVm":[]},"them":{"toVm":[4000],"fromVm":[]}}});
        assert_eq!(connected_ports(&vm, "us").to_vm, [3000]);
        assert!(connected_ports(&vm, "new").to_vm.is_empty());
        // A `winvm` from before there were owners.
        let old = json!({"toVm":[3000],"fromVm":[9222]});
        assert_eq!(connected_ports(&old, "us").from_vm, [9222]);
    }

    #[test]
    fn a_file_from_windows_replaces_none_here() {
        let dir = tempfile::tempdir().unwrap();
        let name = Path::new("report.txt");
        assert_eq!(free_name(dir.path(), name), dir.path().join("report.txt"));
        for file in ["report.txt", "report (2).txt"] {
            std::fs::write(dir.path().join(file), "").unwrap();
        }
        assert_eq!(
            free_name(dir.path(), name),
            dir.path().join("report (3).txt")
        );
    }

    #[test]
    fn long_output_keeps_its_end() {
        assert_eq!(tail(b"short"), "short");
        let long = "é".repeat(OUTPUT_LIMIT);
        let kept = tail(long.as_bytes());
        assert!(kept.starts_with("[… earlier output dropped]\n") && kept.ends_with('é'));
        assert!(kept.len() <= OUTPUT_LIMIT + 40);
    }
}
