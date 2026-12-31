use std::{
    io::Write,
    path::PathBuf,
    time::Duration,
};
#[cfg(not(unix))]
use std::io::Read;
#[cfg(any(not(unix), test))]
use std::sync::mpsc;

use base64::Engine as _;
use serde_json::{Map, Value as Json, json};
use zgx_desktop::WindowContext;
use zgx_script::{ScriptHost, Value};

use crate::engine::{self, rpc::{self, Socket}};

static ISSUED: std::sync::Mutex<std::collections::BTreeSet<String>> = std::sync::Mutex::new(std::collections::BTreeSet::new());

pub(crate) fn note_issued(line: &str) {
    ISSUED.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).insert(line.to_string());
}

pub(crate) fn issued(line: &str) -> bool {
    ISSUED.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).contains(line)
}

pub fn install(cx: &mut WindowContext, host: &ScriptHost) {
    engine::install(cx);
    host.async_action("terminal.start", |arg| { let allowed = crate::plugins::preview::refuse("terminal.start"); async move { allowed?; start(arg).await } });
    host.async_action("terminal.claimed", |arg| async move { claimed(arg).await });
    host.async_action("terminal.command", |arg| { let allowed = crate::plugins::preview::refuse("terminal.command"); async move { allowed?;
        let device = crate::files::route_to(opt_text(arg.field("device"))).await;
        command(arg, device)
    } });
    host.async_action("terminal.status", |arg| {
        let output = arg.field("output").is_some_and(Value::truthy) && crate::plugins::preview::current().is_none();
        async move {
            let mut params = Map::new();
            if output {
                params.insert("includeOutput".into(), Json::Bool(true));
            }
            let reply = call_for("TerminalStatus", &arg, params).await?;
            Ok(Value::record([
                ("busy", Value::Bool(reply["busy"].as_bool().unwrap_or(false))),
                ("exited", Value::Bool(reply["exited"].as_bool().unwrap_or(false))),
                ("command", reply["command"].as_str().map_or(Value::Nil, Value::from)),
                ("output", reply["output"].as_str().map_or(Value::Nil, Value::from)),
                ("code", reply["exitCode"].as_f64().map_or(Value::Nil, Value::Num)),
            ]))
        }
    });
    host.async_action("terminal.history", |arg| {
        let allowed = crate::plugins::preview::refuse_plugin("terminal.history");
        async move {
            allowed?;
            if crate::files::route_to(opt_text(arg.field("device"))).await.is_some() {
                return Err("Only local terminals can keep history".into());
            }
            let params = json!({
                "terminalId": current(text(arg.field("id"))),
                "action": text(arg.field("action")),
            });
            let reply = engine::get().call("TerminalHistory", params).await.map_err(said)?;
            Ok(crate::plugins::json_value(&reply))
        }
    });
    host.async_action("terminal.close", |arg| async move {
        call_for("CloseTerminal", &arg, Map::new()).await?;
        // (Linux fork) The shell its bridge opened in its place, closed too.
        forget_moved(&text(arg.field("id")));
        Ok(Value::Nil)
    });
    host.async_action("terminal.write", |arg| { let allowed = crate::plugins::preview::refuse("terminal.write"); async move { allowed?;
        use base64::Engine as _;
        let data = base64::engine::general_purpose::STANDARD.encode(text(arg.field("text")));
        let mut params = Map::new();
        params.insert("data".into(), Json::String(data));
        call_for("WriteTerminal", &arg, params).await?;
        Ok(Value::Nil)
    } });
}

fn text(value: Option<&Value>) -> String {
    value.map(crate::auth::text).unwrap_or_default()
}

fn opt_text(value: Option<&Value>) -> Option<String> {
    let t = text(value);
    (!t.is_empty()).then_some(t)
}

fn said(error: String) -> String {
    if engine::outcome(&error) == "offline" {
        "offline".into()
    } else if error.to_ascii_lowercase().contains("unknown method") {
        "Update Zeron to use terminals here.".into()
    } else {
        error
    }
}

async fn call_for(method: &str, arg: &Value, mut params: Map<String, Json>) -> Result<Json, String> {
    // (Linux fork) The shell running in the tab now: the one its bridge
    // opened in place of the one the app was given, if it has.
    params.insert("terminalId".into(), Json::String(current(text(arg.field("id")))));
    if let Some(device) = crate::files::route_to(opt_text(arg.field("device"))).await {
        params.insert("targetDeviceId".into(), Json::String(device));
    }
    engine::get().call(method, Json::Object(params)).await.map_err(said)
}

async fn open_params(target: &Value) -> Result<Map<String, Json>, String> {
    let mut params = Map::new();
    if let Some(chat) = opt_text(target.field("chat")) {
        params.insert("chatId".into(), Json::String(chat));
    } else if let Some(space) = opt_text(target.field("space")) {
        params.insert("chatId".into(), Json::String(format!("space-canvas:{space}")));
        if let Some(root) = opt_text(target.field("root")) {
            params.insert("cwd".into(), Json::String(root));
        }
    } else {
        return Err("no session or project".into());
    }
    if let Some(device) = crate::files::route_to(opt_text(target.field("device"))).await {
        params.insert("targetDeviceId".into(), Json::String(device));
    }
    Ok(params)
}

fn claims_dir() -> PathBuf {
    std::env::temp_dir().join("zeron-zgx-terminals")
}

async fn start(arg: Value) -> Result<Value, String> {
    let target = arg.field("target").ok_or("no target")?;
    let params = open_params(target).await?;
    let dir = claims_dir();
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let claim = dir.join(format!("{}-{}", std::process::id(), operation_nonce()));
    let open = base64::engine::general_purpose::STANDARD.encode(Json::Object(params).to_string());
    let line = runnable(format!(
        "{} --open {} --claim {}",
        bridge_command()?,
        quote(&open),
        quote(&claim.to_string_lossy()),
    ));
    note_issued(&line);
    Ok(Value::record([("command", Value::from(line.as_str())), ("claim", Value::from(claim.to_string_lossy().as_ref()))]))
}

fn operation_nonce() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_micros() as u64);
    now ^ (NEXT.fetch_add(1, Ordering::Relaxed) << 48)
}

async fn claimed(arg: Value) -> Result<Value, String> {
    let claim = PathBuf::from(text(arg.field("claim")));
    if claim.parent() != Some(claims_dir().as_path()) {
        return Err("not a terminal's claim".into());
    }
    let (tx, mut rx) = zgx::task::latest::<Result<String, String>>();
    std::thread::spawn(move || {
        tx.send(await_claim(&claim, CLAIM_WAIT));
    });
    let id = rx.recv().await.unwrap_or_else(|| Err("The terminal didn't open.".into()))?;
    crate::plugins::preview::terminal_opened(&id, None);
    Ok(Value::from(id.as_str()))
}

const CLAIM_WAIT: Duration = Duration::from_secs(120);

fn await_claim(claim: &std::path::Path, wait: Duration) -> Result<String, String> {
    let until = std::time::Instant::now() + wait;
    loop {
        if let Ok(text) = std::fs::read_to_string(claim) {
            let _ = std::fs::remove_file(claim);
            let text = text.trim();
            if let Some(why) = text.strip_prefix("error: ") {
                return Err(why.to_owned());
            }
            if !text.is_empty() {
                return Ok(text.to_owned());
            }
        }
        if std::time::Instant::now() >= until {
            use std::io::Write as _;
            match std::fs::OpenOptions::new().write(true).create_new(true).open(claim) {
                Ok(mut file) => {
                    let _ = file.write_all(GONE.as_bytes());
                    return Err("The terminal didn't open.".into());
                }
                Err(_) => continue,
            }
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

const GONE: &str = "gone";

fn quote(word: &str) -> String {
    if cfg!(windows) { quote_windows(word) } else { quote_posix(word) }
}

fn quote_posix(word: &str) -> String {
    format!("'{}'", word.replace('\'', "'\\''"))
}

fn quote_windows(word: &str) -> String {
    let mut quoted = String::with_capacity(word.len() + 2);
    quoted.push('"');
    let mut backslashes = 0;
    for c in word.chars() {
        if c == '\\' {
            backslashes += 1;
            continue;
        }
        let escapes = if c == '"' { backslashes * 2 + 1 } else { backslashes };
        quoted.extend(std::iter::repeat_n('\\', escapes));
        backslashes = 0;
        quoted.push(c);
    }
    quoted.extend(std::iter::repeat_n('\\', backslashes * 2));
    quoted.push('"');
    quoted
}

/// The bridge's command line for terminal `arg.id` (on `device`, another
/// device's, routed there). With `arg.watch` it only shows it: nothing typed
/// reaches it, so what runs there can't be ended from it (a service's log).
pub(crate) fn command(arg: Value, device: Option<String>) -> Result<Value, String> {
    let id = text(arg.field("id"));
    if id.is_empty() {
        return Err("no terminal".into());
    }
    let line = runnable(attach_line(&bridge_command()?, id, device, arg.field("watch").is_some_and(Value::truthy)));
    note_issued(&line);
    Ok(Value::from(line.as_str()))
}

/// (Linux fork) `id` is the one the app was given; the bridge attaches to
/// the shell running in its place now, if its own bridge opened another.
fn attach_line(prefix: &str, id: String, device: Option<String>, watch: bool) -> String {
    let mut line = format!(
        "{} --terminal {}", prefix, quote(&current(id)),
    );
    if let Some(device) = device {
        line.push_str(&format!(" --device {}", quote(&device)));
    }
    if watch {
        line.push_str(" --watch on");
    }
    line
}

fn bridge_command() -> Result<String, String> {
    let exe = std::env::current_exe().map_err(|error| error.to_string())?;
    let prefix = format!("{} terminal-bridge", quote(&exe.to_string_lossy()));
    if crate::direct_instance::ENABLED {
        Ok(prefix)
    } else {
        let (port, data) = engine::get().ipc_endpoint().ok_or("Zeron isn't available here")?;
        Ok(format!("{prefix} --port {port} --data {}", quote(&data.to_string_lossy())))
    }
}

/// The line zgx's terminal runs for the bridge's `line`. The Windows beta is
/// a GUI program (main.rs `windows_subsystem`), and Windows attaches none to
/// the pseudoconsole it's started on: the bridge would have no console, its
/// shell opened and nothing shown. So cmd.exe, a console program, is started
/// on it, waits for the bridge, and the bridge attaches to its console
/// (`attach_console`). Each word is in quotes with none inside (the open
/// parameters are base64), so cmd takes nothing in them for its own syntax.
#[cfg(all(windows, feature = "beta"))]
fn runnable(line: String) -> String {
    let cmd = std::env::var("ComSpec").unwrap_or_else(|_| r"C:\Windows\System32\cmd.exe".into());
    format!("{} /d /s /c \"{line}\"", quote(&cmd))
}
#[cfg(not(all(windows, feature = "beta")))]
fn runnable(line: String) -> String {
    line
}

#[cfg(all(windows, feature = "beta"))]
fn attach_console() {
    use windows_sys::Win32::System::Console::{ATTACH_PARENT_PROCESS, AttachConsole, GetConsoleMode, GetStdHandle, STD_INPUT_HANDLE};
    unsafe {
        let mut mode = 0;
        if GetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), &mut mode) == 0 {
            AttachConsole(ATTACH_PARENT_PROCESS);
        }
    }
}

struct Args {
    endpoint: Endpoint,
    /// The engine terminal to attach to; or, for a new one, what to open
    /// (OpenTerminal's parameters, but its size) and where to leave its id.
    terminal: Option<String>,
    open: Option<Map<String, Json>>,
    claim: Option<PathBuf>,
    device: Option<String>,
    watch: bool,
}

enum Endpoint {
    Local { port: u16, data: PathBuf },
    Direct,
}

fn parse(args: &[String]) -> Result<Args, String> {
    parse_for(args, crate::direct_instance::ENABLED)
}

fn parse_for(args: &[String], direct: bool) -> Result<Args, String> {
    let mut port = None;
    let mut data = None;
    let mut terminal = None;
    let mut open = None;
    let mut claim = None;
    let mut device = None;
    let mut watch = false;
    let mut it = args.iter();
    while let Some(flag) = it.next() {
        let value = it.next().ok_or_else(|| format!("{flag} needs a value"))?;
        match flag.as_str() {
            "--port" => port = value.parse().ok(),
            "--data" => data = Some(PathBuf::from(value)),
            "--terminal" => terminal = Some(value.clone()),
            "--open" => {
                let decoded = base64::engine::general_purpose::STANDARD.decode(value).ok().and_then(|bytes| String::from_utf8(bytes).ok());
                match serde_json::from_str::<Json>(decoded.as_deref().unwrap_or(value)) {
                    Ok(Json::Object(params)) => open = Some(params),
                    _ => return Err("--open takes OpenTerminal's parameters".into()),
                }
            }
            "--claim" => claim = Some(PathBuf::from(value)),
            "--device" => device = Some(value.clone()),
            "--watch" => watch = value == "on",
            other => return Err(format!("unknown flag {other}")),
        }
    }
    if terminal.is_none() && (open.is_none() || claim.is_none()) {
        return Err("--terminal, or --open with --claim, is needed".into());
    }
    let endpoint = if direct {
        Endpoint::Direct
    } else {
        Endpoint::Local { port: port.ok_or("--port is needed")?, data: data.ok_or("--data is needed")? }
    };
    Ok(Args {
        endpoint,
        terminal,
        open,
        claim,
        device,
        watch,
    })
}

fn dial_error(error: rpc::DialError) -> String {
    match error {
        rpc::DialError::Refused => "The Zeron engine is offline.".to_owned(),
        rpc::DialError::Unauthorized => "The Zeron engine rejected this connection.".to_owned(),
        rpc::DialError::Other(error) => error,
    }
}

fn dial(endpoint: &Endpoint) -> Result<Socket, rpc::DialError> {
    let socket = match endpoint {
        Endpoint::Local { port, data } => rpc::dial(*port, rpc::read_token(data).as_deref()),
        Endpoint::Direct => crate::direct_instance::dial_paired(),
    }?;
    // (Opening a terminal waits on its answer with short reads; passing
    // bytes, the socket doesn't block at all: see `bridge`.)
    let _ = rpc::tcp(&socket).set_read_timeout(Some(Duration::from_millis(15)));
    Ok(socket)
}

#[cfg(unix)]
fn window_size() -> Option<(u16, u16)> {
    unsafe {
        let mut size: libc::winsize = std::mem::zeroed();
        (libc::ioctl(0, libc::TIOCGWINSZ, &mut size) == 0 && size.ws_col > 0).then_some((size.ws_col, size.ws_row))
    }
}
#[cfg(windows)]
fn window_size() -> Option<(u16, u16)> {
    use windows_sys::Win32::System::Console::{CONSOLE_SCREEN_BUFFER_INFO, GetConsoleScreenBufferInfo, GetStdHandle, STD_OUTPUT_HANDLE};
    let info = unsafe {
        let mut info: CONSOLE_SCREEN_BUFFER_INFO = std::mem::zeroed();
        (GetConsoleScreenBufferInfo(GetStdHandle(STD_OUTPUT_HANDLE), &mut info) != 0).then_some(info)
    }?;
    console_window_size(info.srWindow.Left, info.srWindow.Top, info.srWindow.Right, info.srWindow.Bottom)
}

#[cfg(any(windows, test))]
fn console_window_size(left: i16, top: i16, right: i16, bottom: i16) -> Option<(u16, u16)> {
    let cols = i32::from(right) - i32::from(left) + 1;
    let rows = i32::from(bottom) - i32::from(top) + 1;
    (cols > 0 && rows > 0).then(|| (cols.min(i32::from(u16::MAX)) as u16, rows.min(i32::from(u16::MAX)) as u16))
}

#[cfg(not(any(unix, windows)))]
fn window_size() -> Option<(u16, u16)> {
    None
}

fn settled_size() -> (u16, u16) {
    let mut last = window_size();
    for _ in 0..12 {
        std::thread::sleep(Duration::from_millis(40));
        let now = window_size();
        if now.is_some() && now == last {
            break;
        }
        last = now;
    }
    last.unwrap_or((80, 24))
}

fn leave_claim(claim: &std::path::Path, text: &str) -> bool {
    let aside = claim.with_extension("part");
    if std::fs::write(&aside, text).is_err() {
        return true;
    }
    let linked = std::fs::hard_link(&aside, claim).is_ok();
    let _ = std::fs::remove_file(&aside);
    if !linked {
        let _ = std::fs::remove_file(claim);
    }
    linked
}

/// Opens the engine's terminal at `size` (what `open` says, and the size);
/// its id and whether it runs in a sandbox container (Linux fork), or what
/// went wrong.
fn open_terminal(socket: &mut Socket, open: &Map<String, Json>, size: (u16, u16)) -> Result<(String, bool), String> {
    const OPEN_ID: u64 = 1_000_000;
    let mut params = open.clone();
    params.insert("cols".into(), json!(size.0));
    params.insert("rows".into(), json!(size.1));
    send(socket, OPEN_ID, "OpenTerminal", params, &None).map_err(|e| e.to_string())?;
    let deadline = std::time::Instant::now() + Duration::from_secs(20);
    while std::time::Instant::now() < deadline {
        match socket.read() {
            Ok(tungstenite::Message::Text(frame)) => {
                for line in frame.as_str().lines().filter(|l| !l.trim().is_empty()) {
                    let Ok(frame) = serde_json::from_str::<Json>(line) else {
                        continue;
                    };
                    if frame["id"].as_u64() != Some(OPEN_ID) {
                        continue;
                    }
                    if let Some(error) = frame["err"].as_str() {
                        return Err(said(error.to_owned()));
                    }
                    let sandboxed = frame["ok"]["sandboxed"].as_bool().unwrap_or(false);
                    return frame["ok"]["id"].as_str().map(|id| (id.to_owned(), sandboxed)).ok_or_else(|| "no terminal".into());
                }
            }
            Ok(tungstenite::Message::Close(_)) => return Err("offline".into()),
            Ok(_) => {}
            Err(tungstenite::Error::Io(error))
                if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(error) => return Err(error.to_string()),
        }
    }
    Err("The terminal didn't open in time.".into())
}

#[cfg(unix)]
struct Raw(Option<libc::termios>);
#[cfg(unix)]
impl Raw {
    fn new() -> Self {
        unsafe {
            let mut was: libc::termios = std::mem::zeroed();
            if libc::tcgetattr(0, &mut was) != 0 {
                return Raw(None);
            }
            let mut raw = was;
            libc::cfmakeraw(&mut raw);
            libc::tcsetattr(0, libc::TCSANOW, &raw);
            Raw(Some(was))
        }
    }
}
#[cfg(unix)]
impl Drop for Raw {
    fn drop(&mut self) {
        if let Some(was) = self.0 {
            unsafe {
                libc::tcsetattr(0, libc::TCSANOW, &was);
            }
        }
    }
}

#[cfg(windows)]
struct Raw(Option<RawWas>);
#[cfg(windows)]
struct RawWas {
    input: u32,
    output: u32,
    input_cp: u32,
    output_cp: u32,
}
#[cfg(windows)]
impl Raw {
    fn new() -> Self {
        use windows_sys::Win32::System::Console::{
            DISABLE_NEWLINE_AUTO_RETURN, ENABLE_VIRTUAL_TERMINAL_PROCESSING, GetConsoleCP, GetConsoleMode, GetConsoleOutputCP, GetStdHandle,
            STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, SetConsoleCP, SetConsoleMode, SetConsoleOutputCP,
        };
        unsafe {
            let (stdin, stdout) = (GetStdHandle(STD_INPUT_HANDLE), GetStdHandle(STD_OUTPUT_HANDLE));
            let (mut input, mut output) = (0, 0);
            if GetConsoleMode(stdin, &mut input) == 0 || GetConsoleMode(stdout, &mut output) == 0 {
                return Raw(None);
            }
            let was = RawWas { input, output, input_cp: GetConsoleCP(), output_cp: GetConsoleOutputCP() };
            SetConsoleMode(stdin, raw_input_mode(input));
            SetConsoleMode(stdout, output | ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN);
            const UTF8: u32 = 65001;
            SetConsoleCP(UTF8);
            SetConsoleOutputCP(UTF8);
            Raw(Some(was))
        }
    }
}
#[cfg(windows)]
impl Drop for Raw {
    fn drop(&mut self) {
        use windows_sys::Win32::System::Console::{GetStdHandle, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, SetConsoleCP, SetConsoleMode, SetConsoleOutputCP};
        if let Some(was) = &self.0 {
            unsafe {
                SetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), was.input);
                SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), was.output);
                SetConsoleCP(was.input_cp);
                SetConsoleOutputCP(was.output_cp);
            }
        }
    }
}

#[cfg(any(windows, test))]
fn raw_input_mode(mode: u32) -> u32 {
    const ENABLE_PROCESSED_INPUT: u32 = 0x0001;
    const ENABLE_LINE_INPUT: u32 = 0x0002;
    const ENABLE_ECHO_INPUT: u32 = 0x0004;
    const ENABLE_VIRTUAL_TERMINAL_INPUT: u32 = 0x0200;
    (mode & !(ENABLE_ECHO_INPUT | ENABLE_LINE_INPUT | ENABLE_PROCESSED_INPUT)) | ENABLE_VIRTUAL_TERMINAL_INPUT
}

fn send(socket: &mut Socket, id: u64, method: &str, mut params: Map<String, Json>, device: &Option<String>) -> tungstenite::Result<()> {
    if let Some(device) = device {
        params.insert("targetDeviceId".into(), Json::String(device.clone()));
    }
    let frame = json!({ "id": id, "method": method, "params": Json::Object(params) });
    socket.send(tungstenite::Message::text(frame.to_string()))
}

fn failed(sent: tungstenite::Result<()>) -> bool {
    sent.is_err_and(|e| !rpc::would_block(&e))
}

#[cfg(unix)]
static WINCH: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(-1);

#[cfg(unix)]
extern "C" fn on_winch(_: libc::c_int) {
    let fd = WINCH.load(std::sync::atomic::Ordering::Relaxed);
    if fd >= 0 {
        unsafe {
            libc::write(fd, [1u8].as_ptr().cast(), 1);
        }
    }
}

#[cfg(unix)]
fn resizes() -> Option<std::os::fd::OwnedFd> {
    use std::os::fd::IntoRawFd;
    let (heard, told) = rpc::pipe().ok()?;
    WINCH.store(told.into_raw_fd(), std::sync::atomic::Ordering::Relaxed);
    unsafe {
        libc::signal(libc::SIGWINCH, on_winch as *const () as libc::sighandler_t);
    }
    Some(heard)
}

/// What was typed, for the terminal: nothing of it while only watching.
fn passed_on(watch: bool, typed: &mut Vec<Vec<u8>>) -> Vec<Vec<u8>> {
    let all = std::mem::take(typed);
    if watch { Vec::new() } else { all }
}

// A quiet shell may send no bytes for hours. Probe the gateway so even a
// silent Wi-Fi loss eventually reattaches, without timing out an idle shell.
const PROBE: Duration = Duration::from_secs(5);

// Drop keystrokes while offline. A closed tab disconnects stdin and
// cancels the retry, including while the gateway is still unavailable.
#[cfg(any(not(unix), test))]
fn wait_for_retry(rx: &mpsc::Receiver<Vec<u8>>, delay: Duration) -> bool {
    let until = std::time::Instant::now() + delay;
    while let Some(left) = until.checked_duration_since(std::time::Instant::now()) {
        match rx.recv_timeout(left) {
            Ok(_) => continue,
            Err(mpsc::RecvTimeoutError::Disconnected) => return false,
            Err(mpsc::RecvTimeoutError::Timeout) => break,
        }
    }
    true
}

fn retry_direct<T>(
    mut wait: impl FnMut(Duration) -> bool,
    mut connect: impl FnMut() -> Result<T, rpc::DialError>,
) -> Result<Option<T>, rpc::DialError> {
    let mut delay = Duration::from_millis(400);
    while wait(delay) {
        match connect() {
            Ok(socket) => return Ok(Some(socket)),
            Err(error @ rpc::DialError::Unauthorized) => return Err(error),
            Err(_) => delay = (delay * 2).min(Duration::from_secs(5)),
        }
    }
    Ok(None)
}

// A replay can overlap the last frame already on screen. Only advance
// after successfully writing a whole frame to the existing pseudoconsole.
fn output(stdout: &mut impl Write, seq: &mut Option<u64>, item: &Json) -> std::io::Result<()> {
    let next = item["seq"].as_u64();
    if matches!((*seq, next), (Some(last), Some(n)) if n <= last) {
        return Ok(());
    }
    if let Some(bytes) = item["data"].as_str().and_then(|d| base64::engine::general_purpose::STANDARD.decode(d).ok()) {
        stdout.write_all(&bytes)?;
        stdout.flush()?;
        *seq = next.or(*seq);
    }
    Ok(())
}

pub fn bridge(args: &[String]) -> i32 {
    #[cfg(all(windows, feature = "beta"))]
    attach_console();
    let args = match parse(args) {
        Ok(args) => args,
        Err(why) => {
            eprintln!("terminal-bridge: {why}");
            return 2;
        }
    };
    let mut socket = match dial(&args.endpoint).map_err(dial_error) {
        Ok(socket) => socket,
        Err(why) => {
            print!("\r\nZeron can't be reached right now ({why}).\r\n");
            let _ = std::io::stdout().flush();
            return 1;
        }
    };
    let mut device = args.device.clone();
    #[cfg(any(unix, windows))]
    let _raw = Raw::new();
    let mut size = None;
    // A new one: opened here, at the size zgx gave this pseudoterminal, so
    // the shell's first prompt is drawn for it; its id left for the app.
    let (id, sandboxed) = match (&args.terminal, &args.open, &args.claim) {
        (Some(id), _, _) => (id.clone(), false),
        (None, Some(open), Some(claim)) => {
            let now = settled_size();
            match open_terminal(&mut socket, open, now) {
                Ok((id, sandboxed)) => {
                    device = open.get("targetDeviceId").and_then(Json::as_str).map(str::to_owned);
                    if !leave_claim(claim, &id) {
                        let mut params = Map::new();
                        params.insert("terminalId".into(), Json::String(id));
                        let _ = send(&mut socket, 1, "CloseTerminal", params, &device);
                        print!("\r\nThe terminal took too long to open. Open another.\r\n");
                        let _ = std::io::stdout().flush();
                        return 1;
                    }
                    size = Some(now);
                    (id, sandboxed)
                }
                Err(why) => {
                    leave_claim(claim, &format!("error: {why}"));
                    let shown = if why == "offline" { "Zeron can't reach this chat's device right now.".to_owned() } else { why };
                    print!("\r\n{shown}\r\n");
                    let _ = std::io::stdout().flush();
                    return 1;
                }
            }
        }
        _ => return 2,
    };
    // (Linux fork) A shell it opened itself: what it was opened with, so
    // another opens in its place as it ends (`next_shell`).
    let shell = match (&args.terminal, &args.open) {
        (None, Some(open)) if cfg!(unix) => Some(Shell { open: open.clone(), first: id.clone(), sandboxed }),
        _ => None,
    };
    let mut terminal = Json::String(id);
    // (Linux fork) Its stream's call (another for each shell opened in its
    // place), when it was attached, the last output it passed on, and when
    // something was last typed.
    let mut stream = 1u64;
    let mut attached = std::time::Instant::now();
    let mut seq = None;
    let mut typed_at: Option<std::time::Instant> = None;
    let direct = matches!(args.endpoint, Endpoint::Direct);
    let mut lost = failed(subscribe(&mut socket, stream, &terminal, None, &device));
    let mut next_id = 2u64;
    #[cfg(unix)]
    let Some(resized) = resizes() else { return 1 };
    #[cfg(unix)]
    let _ = rpc::tcp(&socket).set_nonblocking(true);
    #[cfg(not(unix))]
    let rx = {
        let (tx, rx) = mpsc::channel::<Vec<u8>>();
        std::thread::spawn(move || {
            let mut stdin = std::io::stdin();
            let mut buf = [0u8; 4096];
            loop {
                match stdin.read(&mut buf) {
                    Ok(0) | Err(_) => return,
                    Ok(n) => {
                        if tx.send(buf[..n].to_vec()).is_err() {
                            return;
                        }
                    }
                }
            }
        });
        rx
    };
    let mut stdout = std::io::stdout();
    let b64 = base64::engine::general_purpose::STANDARD;
    let mut typed: Vec<Vec<u8>> = Vec::new();
    let mut look_at_size = true;
    let mut heard = std::time::Instant::now();
    let mut probed = false;
    'bridge: loop {
        if direct && !lost && heard.elapsed() >= PROBE {
            if !probed {
                probed = true;
                lost = failed(socket.send(tungstenite::Message::Ping(Default::default())));
            } else if heard.elapsed() >= PROBE * 3 {
                lost = true;
            }
        }
        if lost {
            if !direct {
                return 1;
            }
            // Change the tab title without inserting text into a partial
            // output line. Never reopen the shell or replay uncertain input.
            let _ = stdout.write_all(b"\x1b]0;Reconnecting...\x07");
            let _ = stdout.flush();
            typed.clear();
            let _ = rpc::tcp(&socket).shutdown(std::net::Shutdown::Both);
            #[cfg(not(unix))]
            let wait = |delay| wait_for_retry(&rx, delay);
            #[cfg(unix)]
            let wait = |delay: Duration| pause(delay.as_millis() as u64);
            let back = retry_direct(wait, || {
                let mut back = dial(&args.endpoint)?;
                if failed(subscribe(&mut back, stream, &terminal, seq, &device)) {
                    return Err(rpc::DialError::Refused);
                }
                Ok(back)
            });
            let _ = stdout.write_all(b"\x1b]0;\x07");
            let _ = stdout.flush();
            socket = match back {
                Ok(Some(back)) => back,
                Ok(None) => return 0,
                Err(_) => {
                    print!("\r\nLinux rejected this pairing. Pair again in Zeron.\r\n");
                    return 1;
                }
            };
            #[cfg(not(unix))]
            while rx.try_recv().is_ok() {}
            lost = false;
            heard = std::time::Instant::now();
            probed = false;
            size = None;
            look_at_size = true;
        }
        let now = if look_at_size { window_size() } else { size };
        look_at_size = cfg!(not(unix));
        if now.is_some() && now != size {
            size = now;
            let (cols, rows) = now.unwrap_or((80, 24));
            let mut p = Map::new();
            p.insert("terminalId".into(), terminal.clone());
            p.insert("cols".into(), json!(cols));
            p.insert("rows".into(), json!(rows));
            if failed(send(&mut socket, next_id, "ResizeTerminal", p, &device)) {
                lost = true;
                continue 'bridge;
            }
            next_id += 1;
        }
        #[cfg(not(unix))]
        loop {
            match rx.try_recv() {
                Ok(bytes) => {
                    typed.push(bytes);
                    typed_at = Some(std::time::Instant::now());
                }
                Err(mpsc::TryRecvError::Empty) => break,
                Err(mpsc::TryRecvError::Disconnected) => return 0,
            }
        }
        for bytes in passed_on(args.watch, &mut typed) {
            let mut p = Map::new();
            p.insert("terminalId".into(), terminal.clone());
            p.insert("data".into(), Json::String(b64.encode(bytes)));
            if failed(send(&mut socket, next_id, "WriteTerminal", p, &device)) {
                lost = true;
                continue 'bridge;
            }
            next_id += 1;
        }
        let unsent = match socket.flush() {
            Ok(()) => false,
            Err(e) if rpc::would_block(&e) => true,
            Err(_) => {
                lost = true;
                continue;
            }
        };
        // What the shell wrote, out: all there is.
        let mut ended = None;
        'read: loop {
            let frame = socket.read();
            if direct && frame.is_ok() {
                heard = std::time::Instant::now();
                probed = false;
            }
            match frame {
                Ok(tungstenite::Message::Text(frame)) => {
                    for line in frame.as_str().lines().filter(|l| !l.trim().is_empty()) {
                        let Ok(frame) = serde_json::from_str::<Json>(line) else {
                            continue;
                        };
                        if frame["id"].as_u64() != Some(stream) {
                            continue;
                        }
                        if let Some(error) = frame["err"].as_str() {
                            ended = Some(End::Gone(error.to_owned()));
                            break 'read;
                        }
                        if frame.get("done").is_some() {
                            ended = Some(End::Closed);
                            break 'read;
                        }
                        let item = &frame["item"];
                        match item["type"].as_str() {
                            Some("data") => {
                                if output(&mut stdout, &mut seq, item).is_err() {
                                    return 1;
                                }
                            }
                            Some("exit") => {
                                ended = Some(End::Exit(item["exitCode"].as_i64().unwrap_or(0) as i32));
                                break 'read;
                            }
                            _ => {}
                        }
                    }
                }
                Ok(tungstenite::Message::Close(_)) => {
                    ended = Some(End::Lost);
                    break;
                }
                Ok(_) => {}
                Err(e) if rpc::would_block(&e) => break,
                Err(_) => {
                    ended = Some(End::Lost);
                    break;
                }
            }
        }
        // (Linux fork) Its shell ended, or its engine went: another shell in
        // its place, if it opened this one itself; else it ends as it did.
        if let Some(end) = ended {
            if direct && matches!(end, End::Lost) {
                lost = true;
                continue;
            }
            let Some(shell) = &shell else { return end.leave() };
            let idle = typed_at.map(|at| at.elapsed());
            match next_shell(&mut socket, &args, shell, &end, attached.elapsed(), idle) {
                Next::Done(code) => return code,
                // (Its connection back: the same shell, from where it was, if
                // its engine still has it; else it's Gone, and asked again.)
                Next::Same => {}
                Next::Shell(id, now) => {
                    if matches!(end, End::Exit(_)) {
                        let mut p = Map::new();
                        p.insert("terminalId".into(), terminal.clone());
                        let _ = send(&mut socket, next_id, "CloseTerminal", p, &device);
                        next_id += 1;
                    }
                    leave_moved(&shell.first, &id);
                    terminal = Json::String(id);
                    attached = std::time::Instant::now();
                    typed_at = None;
                    seq = None;
                    size = Some(now);
                }
            }
            stream = next_id;
            next_id += 1;
            if failed(subscribe(&mut socket, stream, &terminal, seq, &device)) {
                return 1;
            }
            #[cfg(unix)]
            let _ = rpc::tcp(&socket).set_nonblocking(true);
            continue;
        }
        // Asleep until one of them has something.
        #[cfg(unix)]
        {
            let out = if unsent { libc::POLLOUT } else { 0 };
            let stdin = std::io::stdin();
            let mut fds = [
                rpc::poll_fd(rpc::tcp(&socket), libc::POLLIN | out),
                rpc::poll_fd(&stdin, libc::POLLIN),
                rpc::poll_fd(&resized, libc::POLLIN),
            ];
            rpc::wait(&mut fds);
            if fds[2].revents != 0 {
                rpc::drain(&resized);
                look_at_size = true;
            }
            if fds[1].revents != 0 {
                let mut buf = [0u8; 4096];
                let n = unsafe { libc::read(0, buf.as_mut_ptr().cast(), buf.len()) };
                if n > 0 {
                    typed.push(buf[..n as usize].to_vec());
                    typed_at = Some(std::time::Instant::now());
                } else if n == 0 || !matches!(std::io::Error::last_os_error().kind(), std::io::ErrorKind::Interrupted | std::io::ErrorKind::WouldBlock) {
                    return 0;
                }
            }
        }
        #[cfg(not(unix))]
        let _ = unsent;
    }
}

/// Asks for terminal `terminal`'s output on call `id`: what came after
/// `after` (what it passed on before its connection went), else all the
/// engine keeps.
fn subscribe(socket: &mut Socket, id: u64, terminal: &Json, after: Option<u64>, device: &Option<String>) -> tungstenite::Result<()> {
    send(socket, id, "SubscribeTerminal", subscription(terminal, after), device)
}

fn subscription(terminal: &Json, after: Option<u64>) -> Map<String, Json> {
    let mut params = Map::new();
    params.insert("terminalId".into(), terminal.clone());
    // (zgx's terminal answers queries itself: the host mustn't too.)
    params.insert("hostReplies".into(), Json::Bool(false));
    if let Some(after) = after {
        params.insert("afterSeq".into(), json!(after));
    }
    params
}

// ---------------------------------------------------------------------------
// (Linux fork) A shell the bridge opened is opened again in its tab as it
// ends, below what it showed (the desktop app's terminal/panel.rs
// `restart_tab`): by itself when the sandbox container it ran in stopped
// under it (a Rebuild or a container stop), else when Enter is pressed.
// An engine restart always waits for the person. The app keeps the id it claimed;
// the bridge leaves the one running now beside the claims (`moved-<id>`),
// and the app's calls about its id reach that one (`current`).

/// What a shell this bridge opened was opened with.
struct Shell {
    open: Map<String, Json>,
    /// The id the app claimed.
    first: String,
    sandboxed: bool,
}

/// How a terminal's stream ended.
enum End {
    /// Its shell ended, with this status.
    Exit(i32),
    /// The engine hasn't got it (it restarted), in its words.
    Gone(String),
    /// The connection to the engine ended.
    Lost,
    /// Its stream ended with no exit: it was closed, or its engine is
    /// shutting down (which ends every terminal's stream first).
    Closed,
}

impl End {
    /// The bridge's status as it ends on it, opening nothing in its place.
    fn leave(self) -> i32 {
        let said = match self {
            End::Exit(code) => return code,
            End::Closed => return 0,
            End::Gone(error) => format!("This terminal isn't there any more ({error})."),
            End::Lost => "Zeron's connection ended.".to_owned(),
        };
        print!("\r\n{said}\r\n");
        let _ = std::io::stdout().flush();
        1
    }
}

/// What comes after a shell the bridge opened ended.
enum Next {
    /// The bridge ends, with this status.
    Done(i32),
    /// Its connection is back: the same terminal again.
    Same,
    /// A new shell, opened at this size.
    Shell(String, (u16, u16)),
}

/// Whether a shell opens again by itself: one the sandbox container's stop
/// killed while no one was typing (`TerminalSession::reconnects`).
fn by_itself(sandboxed: bool, end: &End, alive: Duration, idle: Option<Duration>) -> bool {
    match end {
        End::Exit(code) => zeron_proto::TerminalSession::reconnects(sandboxed, *code, alive, idle),
        End::Gone(_) | End::Lost | End::Closed => false,
    }
}

#[cfg(unix)]
fn next_shell(socket: &mut Socket, args: &Args, shell: &Shell, end: &End, alive: Duration, idle: Option<Duration>) -> Next {
    // (Closed by someone else: as before. The tab's own close ends the
    // bridge first.)
    if matches!(end, End::Closed) && !connection_ends(socket) {
        return Next::Done(0);
    }
    let say = |text: &str| {
        print!("\x1b[90m[{text}]\x1b[0m\r\n");
        let _ = std::io::stdout().flush();
    };
    // (On a line of its own, below what the shell left; one that follows
    // the connection's coming back is below that line already.)
    if !matches!(end, End::Gone(_)) {
        print!("\r\n");
    }
    match end {
        End::Exit(code) => say(&format!("process exited {code}")),
        End::Gone(_) => say("the shell ended as Zeron restarted"),
        End::Lost | End::Closed => {
            say("Zeron's connection ended; waiting for it");
            loop {
                if !pause(1000) {
                    return Next::Done(0);
                }
                if let Ok(back) = dial(&args.endpoint) {
                    *socket = back;
                    return Next::Same;
                }
            }
        }
    }
    if by_itself(shell.sandboxed, end, alive, idle) {
        say("the sandbox container stopped; opening a new shell in it");
        // (The container may still be coming back.)
        let mut why = String::new();
        for wait in [500, 1000, 2000, 4000] {
            if !pause(wait) {
                return Next::Done(0);
            }
            match open_again(socket, args, &shell.open) {
                Ok((id, size)) => return Next::Shell(id, size),
                Err(error) => why = error,
            }
        }
        say(&why);
    }
    loop {
        say("press Enter for a new shell");
        if !wait_for_enter() {
            return Next::Done(0);
        }
        match open_again(socket, args, &shell.open) {
            Ok((id, size)) => return Next::Shell(id, size),
            Err(why) => say(&why),
        }
    }
}

/// Whether its connection ends within a moment: its engine going away, not
/// one terminal closed.
#[cfg(unix)]
fn connection_ends(socket: &mut Socket) -> bool {
    // (Short reads: the read timeout `dial` set.)
    let _ = rpc::tcp(socket).set_nonblocking(false);
    let until = std::time::Instant::now() + Duration::from_secs(2);
    while std::time::Instant::now() < until {
        match socket.read() {
            Ok(tungstenite::Message::Close(_)) => return true,
            Ok(_) => {}
            Err(e) if rpc::would_block(&e) => {}
            Err(_) => return true,
        }
    }
    false
}

#[cfg(not(unix))]
fn next_shell(_: &mut Socket, _: &Args, _: &Shell, end: &End, _: Duration, _: Option<Duration>) -> Next {
    Next::Done(if let End::Exit(code) = end { *code } else { 1 })
}

/// A new shell as `open` says, at the terminal's size now: its id and that
/// size. Its connection made again first if it went with its engine.
#[cfg(unix)]
fn open_again(socket: &mut Socket, args: &Args, open: &Map<String, Json>) -> Result<(String, (u16, u16)), String> {
    let size = window_size().unwrap_or((80, 24));
    // (`open_terminal` waits on short reads, not a socket that never blocks.)
    let _ = rpc::tcp(socket).set_nonblocking(false);
    let opened = open_terminal(socket, open, size).or_else(|_| {
        let back = dial(&args.endpoint).map_err(dial_error)?;
        *socket = back;
        open_terminal(socket, open, size)
    });
    opened.map(|(id, _)| (id, size))
}

/// What's typed within `ms` (-1: however long it takes), for no shell:
/// empty if nothing, None once its terminal has closed (the tab).
#[cfg(unix)]
fn read_typed(ms: i32) -> Option<Vec<u8>> {
    let stdin = std::io::stdin();
    let mut fds = [rpc::poll_fd(&stdin, libc::POLLIN)];
    // SAFETY: one valid pollfd, for its length.
    if unsafe { libc::poll(fds.as_mut_ptr(), 1, ms) } <= 0 {
        return Some(Vec::new());
    }
    let mut buf = [0u8; 256];
    // SAFETY: reads into a buffer of its own length from fd 0, which poll
    // says has something (or has closed).
    let n = unsafe { libc::read(0, buf.as_mut_ptr().cast(), buf.len()) };
    if n > 0 {
        Some(buf[..n as usize].to_vec())
    } else if n < 0 && matches!(std::io::Error::last_os_error().kind(), std::io::ErrorKind::Interrupted | std::io::ErrorKind::WouldBlock) {
        Some(Vec::new())
    } else {
        None
    }
}

/// Waits `ms`: false if its terminal closed meanwhile.
#[cfg(unix)]
fn pause(ms: u64) -> bool {
    let until = std::time::Instant::now() + Duration::from_millis(ms);
    loop {
        let left = until.saturating_duration_since(std::time::Instant::now());
        if left.is_zero() {
            return true;
        }
        if read_typed(left.as_millis().max(1) as i32).is_none() {
            return false;
        }
    }
}

/// Waits for Enter: false if its terminal closed first.
#[cfg(unix)]
fn wait_for_enter() -> bool {
    loop {
        match read_typed(-1) {
            None => return false,
            Some(bytes) if bytes.iter().any(|b| matches!(b, b'\r' | b'\n')) => return true,
            Some(_) => {}
        }
    }
}

/// Where a bridge leaves the shell running in place of terminal `id` (an
/// engine's id: letters, digits and dashes).
fn moved_path(id: &str) -> Option<PathBuf> {
    (!id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')).then(|| claims_dir().join(format!("moved-{id}")))
}

/// The terminal running in place of `id` now: `id` itself, unless its
/// bridge opened another.
fn current(id: String) -> String {
    moved_path(&id)
        .and_then(|path| std::fs::read_to_string(path).ok())
        .map(|now| now.trim().to_owned())
        .filter(|now| moved_path(now).is_some())
        .unwrap_or(id)
}

fn leave_moved(first: &str, now: &str) {
    if let Some(path) = moved_path(first) {
        let _ = std::fs::create_dir_all(claims_dir());
        let _ = std::fs::write(path, now);
    }
}

fn forget_moved(id: &str) {
    if let Some(path) = moved_path(id) {
        let _ = std::fs::remove_file(path);
    }
}

#[cfg(test)]
mod tests {
    use super::{Endpoint, parse_for, quote, quote_posix, quote_windows, said};
    #[cfg(windows)]
    use std::path::PathBuf;

    #[test]
    fn reloading_during_a_project_action_never_launches_it_again() {
        use zgx_script::{ScriptHost, testing::TestApp};
        let mut app = TestApp::new(|runtime| {
            let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/terminal_fixture.luau");
            ScriptHost::new(runtime, path)
        });
        app.ui.scene.borrow_mut().resize(900., 640.);
        app.frames(30);
        let tabs = serde_json::json!({ "chat:chat-1": {
            "active": "tab1", "visited": ["tab1"],
            "tabs": [{ "id":"tab1", "kind":"terminal", "run":{"space":"p1","chat":"chat-1","action":"dev"} }]
        }});
        app.host.set_state("panel_sessions", crate::plugins::json_value(&tabs)).unwrap();
        app.frames(30);
        let runs = |app: &TestApp| app.host.states().into_iter()
            .find(|(k, _)| k.ends_with("test_terminal_runs")).unwrap().1.as_f64();
        assert_eq!(runs(&app), Some(1.), "{}", app.tree());
        app.host.reload().unwrap();
        app.frames(30);
        assert_eq!(app.error(), None);
        assert_eq!(runs(&app), Some(1.), "a reload ran the action again");
        assert!(app.find("role:button \"Try again\"").is_some(), "{}", app.tree());
        app.click("role:button \"Try again\"");
        app.frames(20);
        assert_eq!(runs(&app), Some(2.));
    }

    #[test]
    fn a_claim_changes_hands_once_and_a_late_one_is_never_left_with_no_one() {
        use std::time::Duration;
        let dir = std::env::temp_dir().join(format!("zgx-claims-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let claim = dir.join("one");
        assert!(super::leave_claim(&claim, "term-7"));
        assert_eq!(super::await_claim(&claim, Duration::from_millis(200)), Ok("term-7".into()));
        assert!(!claim.exists());
        let claim = dir.join("two");
        assert!(super::leave_claim(&claim, "error: offline"));
        assert_eq!(super::await_claim(&claim, Duration::from_millis(200)), Err("offline".into()));
        let claim = dir.join("three");
        assert!(super::await_claim(&claim, Duration::from_millis(100)).is_err());
        assert!(!super::leave_claim(&claim, "term-9"), "a late claim must fail");
        assert!(!claim.exists(), "the claim is cleared");
        assert!(!claim.with_extension("part").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_raw_console_neither_echoes_nor_cooks_nor_signals() {
        let cooked = 0x0001 | 0x0002 | 0x0004 | 0x0020 | 0x0040 | 0x0080;
        assert_eq!(super::raw_input_mode(cooked), 0x0020 | 0x0040 | 0x0080 | 0x0200);
        assert_eq!(super::raw_input_mode(0x0200), 0x0200);
    }

    #[test]
    fn a_consoles_size_is_its_windows() {
        assert_eq!(super::console_window_size(0, 0, 79, 23), Some((80, 24)));
        assert_eq!(super::console_window_size(0, 900, 39, 947), Some((40, 48)));
        assert_eq!(super::console_window_size(5, 5, 4, 10), None);
    }

    /// (Linux fork) A shell the sandbox container's stop killed opens again
    /// by itself; one the person left, or one on this machine, waits for
    /// Enter. The app's id for it reaches the shell opened in its place.
    #[test]
    fn a_killed_sandboxed_shell_opens_again_and_the_apps_id_follows_it() {
        use super::{End, by_itself, current, forget_moved, leave_moved};
        use std::time::Duration;
        let minute = Duration::from_secs(60);
        assert!(by_itself(true, &End::Exit(137), minute, None));
        assert!(!by_itself(true, &End::Exit(0), minute, None));
        assert!(!by_itself(false, &End::Exit(137), minute, None));
        // Ctrl-C, then `exit`, a moment ago.
        assert!(!by_itself(true, &End::Exit(130), minute, Some(Duration::from_millis(200))));
        // Its engine restarted under it.
        assert!(!by_itself(true, &End::Gone("Terminal not found".into()), minute, Some(Duration::ZERO)));
        assert!(!by_itself(false, &End::Gone("Terminal not found".into()), minute, None));
        // A container that dies as a shell opens isn't tried over and over.
        assert!(!by_itself(true, &End::Exit(137), Duration::from_secs(1), None));
        assert!(!by_itself(true, &End::Lost, minute, None));
        assert!(!by_itself(true, &End::Closed, minute, None));
        let first = format!("test-{}-first", std::process::id());
        assert_eq!(current(first.clone()), first);
        leave_moved(&first, "now-1");
        assert_eq!(current(first.clone()), "now-1");
        leave_moved(&first, "now-2");
        assert_eq!(current(first.clone()), "now-2");
        forget_moved(&first);
        assert_eq!(current(first.clone()), first);
        // Nothing outside the claims' folder is read for an odd id.
        assert_eq!(current("../etc/passwd".into()), "../etc/passwd");
    }

    /// (Linux fork) A kept tab knows the id it claimed; after a relaunch it
    /// attaches to the shell opened in that one's place, not the ended one.
    #[test]
    fn a_kept_tab_attaches_to_the_shell_opened_in_its_place() {
        use super::{attach_line, forget_moved, leave_moved};
        let first = format!("test-{}-kept", std::process::id());
        let line = |watch| attach_line("/zeron terminal-bridge --port 1 --data /d", first.clone(), Some("dev".into()), watch);
        assert!(line(false).contains(&format!("--terminal {}", quote(&first))));
        leave_moved(&first, "now-1");
        let moved = line(false);
        let watched = line(true);
        forget_moved(&first);
        assert!(moved.ends_with(&format!("--terminal {} --device {}", quote("now-1"), quote("dev"))), "{moved}");
        assert_eq!(watched, format!("{moved} --watch on"));
    }

    #[test]
    fn an_older_engine_says_to_update() {
        assert_eq!(said("unknown method: TerminalStatus".into()), "Update Zeron to use terminals here.");
        assert_eq!(said("no such terminal".into()), "no such terminal");
    }

    fn parse(args: &[String]) -> Result<super::Args, String> {
        parse_for(args, false)
    }

    #[test]
    fn direct_terminal_replays_each_available_line_once_across_an_outage() {
        use super::{output, retry_direct, rpc::DialError, subscription};
        use base64::Engine as _;
        use serde_json::json;
        let line = |n: u64| json!({
            "seq": n, "data": base64::engine::general_purpose::STANDARD.encode(format!("{n}\n"))
        });
        let (mut out, mut seq) = (Vec::new(), None);
        let id = json!("existing-shell");
        assert!(!subscription(&id, seq).contains_key("afterSeq"));
        for n in 1..=3 {
            output(&mut out, &mut seq, &line(n)).unwrap();
        }
        output(&mut out, &mut seq, &json!({"seq": 4, "data": "!"})).unwrap();
        let mut delays = Vec::new();
        let mut attempts = 0;
        let params = retry_direct(
            |delay| { delays.push(delay.as_millis()); true },
            || {
                attempts += 1;
                if attempts < 7 { return Err(DialError::Refused); }
                Ok(subscription(&id, seq))
            },
        ).unwrap().unwrap();
        assert_eq!(delays, [400, 800, 1600, 3200, 5000, 5000, 5000]);
        assert_eq!(json!(params), json!({"terminalId": id, "afterSeq": 3, "hostReplies": false}));
        for n in [2, 3, 4, 4, 5, 7] {
            output(&mut out, &mut seq, &line(n)).unwrap();
        }
        assert_eq!(out, b"1\n2\n3\n4\n5\n7\n");
        assert_eq!(seq, Some(7));
    }

    #[test]
    fn direct_terminal_stops_retrying_on_rejection_or_closed_input() {
        use super::{retry_direct, rpc::DialError, wait_for_retry};
        let rejected = retry_direct::<()>(|_| true, || Err(DialError::Unauthorized));
        assert!(matches!(rejected, Err(DialError::Unauthorized)));
        let (tx, rx) = std::sync::mpsc::channel();
        tx.send(b"discarded\r".to_vec()).unwrap();
        drop(tx);
        let stopped = retry_direct::<()>(|delay| wait_for_retry(&rx, delay), || panic!("tab closed"));
        assert!(stopped.unwrap().is_none());
    }

    #[test]
    fn direct_terminals_use_the_saved_pairing_without_local_ipc_arguments() {
        let args = ["--terminal".to_string(), "t1".to_string()];
        assert!(parse_for(&args, false).is_err());
        let attached = parse_for(&args, true).unwrap();
        assert!(matches!(attached.endpoint, Endpoint::Direct));
        assert_eq!(attached.terminal.as_deref(), Some("t1"));
        let args = ["--open", r#"{"chatId":"c1"}"#, "--claim", "test-claim"].map(String::from);
        let opened = parse_for(&args, true).unwrap();
        assert!(matches!(opened.endpoint, Endpoint::Direct));
        assert_eq!(opened.open.unwrap()["chatId"], "c1");
    }

    #[test]
    fn quotes_and_parses_the_bridge_line() {
        assert_eq!(quote_posix("a b'c"), "'a b'\\''c'");
        assert_eq!(quote_posix("/Users/Some One/Zeron.app/zeron-zgx"), "'/Users/Some One/Zeron.app/zeron-zgx'");
        assert_eq!(quote_windows(r"C:\Program Files\Zeron\zeron.exe"), r#""C:\Program Files\Zeron\zeron.exe""#);
        assert_eq!(quote_windows(r"C:\Users\me\AppData\Local\Zeron\"), r#""C:\Users\me\AppData\Local\Zeron\\""#);
        assert_eq!(quote_windows(r#"{"chatId":"c1"}"#), r#""{\"chatId\":\"c1\"}""#);
        assert_eq!(quote_windows(r#"a\"b"#), r#""a\\\"b""#);
        assert_eq!(quote_windows(""), r#""""#);
        let args: Vec<String> = ["--port", "27897", "--data", "/tmp/d", "--terminal", "t1", "--device", "dev"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let parsed = parse(&args).unwrap();
        assert!(matches!(parsed.endpoint, Endpoint::Local { port: 27897, .. }));
        assert_eq!(parsed.terminal.as_deref(), Some("t1"));
        assert_eq!(parsed.device.as_deref(), Some("dev"));
        assert!(!parsed.watch);
        assert!(parse(&["--port".to_string()]).is_err());
        let args: Vec<String> = ["--port", "1", "--data", "/d", "--open", r#"{"chatId":"c1"}"#, "--claim", "/tmp/x"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let parsed = parse(&args).unwrap();
        assert!(parsed.terminal.is_none());
        assert_eq!(parsed.open.unwrap()["chatId"], "c1");
        let args: Vec<String> = ["--port", "1", "--data", "/d", "--open", "{}"].iter().map(|s| s.to_string()).collect();
        assert!(parse(&args).is_err(), "a new one needs somewhere to leave its id");
    }

    /// A service's log can't end the service: Ctrl-C typed in it goes nowhere.
    #[test]
    fn a_watching_bridge_passes_nothing_typed_on() {
        let args: Vec<String> = ["--port", "1", "--data", "/d", "--terminal", "t1", "--watch", "on"].iter().map(|s| s.to_string()).collect();
        let watch = parse(&args).unwrap().watch;
        assert!(watch);
        let mut typed = vec![vec![3u8], b"exit\n".to_vec()];
        assert!(super::passed_on(watch, &mut typed).is_empty() && typed.is_empty());
        let mut typed = vec![vec![3u8]];
        assert_eq!(super::passed_on(false, &mut typed), vec![vec![3u8]]);
    }

    #[cfg(windows)]
    #[test]
    fn windows_reads_the_bridge_line_back_whole() {
        use windows_sys::Win32::{Foundation::LocalFree, UI::Shell::CommandLineToArgvW};
        fn split(line: &str) -> Vec<String> {
            let wide: Vec<u16> = line.encode_utf16().chain([0]).collect();
            let mut count = 0;
            let argv = unsafe { CommandLineToArgvW(wide.as_ptr(), &mut count) };
            assert!(!argv.is_null());
            let words = (0..count as usize)
                .map(|i| {
                    let word = unsafe { *argv.add(i) };
                    let len = (0..).take_while(|&j| unsafe { *word.add(j) } != 0).count();
                    String::from_utf16_lossy(unsafe { std::slice::from_raw_parts(word, len) })
                })
                .collect();
            unsafe { LocalFree(argv.cast()) };
            words
        }
        let exe = r"C:\Users\Some One\AppData\Local\Programs\Zeron\zeron.exe";
        let data = r"C:\Users\Some One\AppData\Local\Zeron\";
        let open = r#"{"chatId":"c 1","root":"C:\\work\\a \"b\""}"#;
        let claim = r"C:\Temp\zeron-zgx-terminals\12-34";
        let line = format!(
            "{} terminal-bridge --port 27654 --data {} --open {} --claim {}",
            quote(exe),
            quote(data),
            quote(open),
            quote(claim)
        );
        let words = split(&line);
        assert_eq!(words, [exe, "terminal-bridge", "--port", "27654", "--data", data, "--open", open, "--claim", claim]);
        let parsed = parse(&words[2..]).unwrap();
        assert!(matches!(parsed.endpoint, Endpoint::Local { data: path, port: 27654 } if path == PathBuf::from(data)));
        assert_eq!(parsed.open.unwrap()["root"], r#"C:\work\a "b""#);
    }
}
