//! (Linux fork) Agents driving the browser: the engine's `browser_*` tools,
//! hosted as the Linux desktop app hosted them
//! (crates/ui/src/shell/browser_control.rs). The window lists its browser
//! tabs to the engine (`UpdateBrowserHost`), takes each request the engine
//! routes to it (`AttachBrowserHost`, by tab and chat, only for a tab whose
//! agent control is on, or a new tab of the agent's own), hands it to the scripts that hold the pages
//! (ui/screens/panel/browser_agents.luau) and sends their answer back
//! (`ReplyBrowserHost`), the list sent again first so that the next call can
//! name a tab this one opened. A page that doesn't answer in time is said
//! to have timed out, as the desktop app said it.
//!
//! ```text
//! shared  browser_agents.requests   [{ id, chat, tab?, command, automation? }]
//! action  browser_agents.tabs(list) [{ tab, chat, title, url?, loading, enabled }]
//! action  browser_agents.reply      { id, value?, error? }
//! action  browser_agents.picture    { id, picture }: a screenshot, answered as a PNG
//! ```
use std::{cell::RefCell, path::PathBuf, rc::Rc, time::Duration};

use serde_json::{Value as Json, json};
use zgx_desktop::{TaskSpawner, WindowContext};
use zgx_script::{ScriptHost, Shared, Value};

use crate::engine::rpc::{Rpc, Watch};
use crate::plugins::{json_value, value_json};

/// How long a page has to answer (the engine gives up at 20 s).
const ANSWER_WITHIN: Duration = Duration::from_secs(18);
/// The largest PNG answered.
const MOST_PICTURE: usize = 8 * 1024 * 1024;
/// The desktop app's page script: snapshot, click's point, fill, select, scroll.
const AUTOMATION: &str = include_str!("browser_automation.js");

struct Host {
    /// This window's id with the engine; a tab's is `<id>/<tab>`.
    id: String,
    revision: u64,
    tabs: Vec<Json>,
    rpc: Option<Rpc>,
    attach: Option<Watch>,
    /// Requests handed to the scripts, not yet answered.
    waiting: Vec<Json>,
    requests: Shared,
    tasks: TaskSpawner,
}

type Me = Rc<RefCell<Host>>;

/// Each window uses agent-<pid>-<launch time>-<chat number>. Another
/// window or profile may still be using its directories under the same XDG root.
fn agents_sessions(web_profiles: PathBuf) -> Vec<PathBuf> {
    std::fs::read_dir(web_profiles)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name();
            let mut fields = name.to_str()?.strip_prefix("agent-")?.split('-');
            let pid = fields.next()?.parse::<u32>().ok()?;
            fields.next()?.parse::<u128>().ok()?;
            fields.next()?.parse::<u32>().ok()?;
            if fields.next().is_some() || !entry.file_type().ok()?.is_dir() {
                return None;
            }
            let owner = PathBuf::from(format!("/proc/{pid}"));
            (matches!(owner.try_exists(), Ok(false))).then(|| entry.path())
        })
        .collect()
}

/// Deletes agents' own sessions of the app's earlier runs.
fn forget_old_sessions() {
    let base = |variable, fallback| {
        let set = std::env::var_os(variable).map(PathBuf::from).filter(|dir| dir.is_absolute());
        set.or_else(|| Some(PathBuf::from(std::env::var_os("HOME")?).join(fallback)))
    };
    let Some(program) = std::env::current_exe().ok().and_then(|exe| Some(exe.file_stem()?.to_owned())) else {
        return;
    };
    let roots = [base("XDG_DATA_HOME", ".local/share"), base("XDG_CACHE_HOME", ".cache")]
        .into_iter()
        .flatten()
        .map(move |dir| dir.join(&program).join("web-profiles"));
    std::thread::spawn(move || {
        for dir in roots.flat_map(agents_sessions) {
            let _ = std::fs::remove_dir_all(dir);
        }
    });
}

/// The main window hosts its tabs (Linux, as the desktop app did).
pub fn install(cx: &mut WindowContext, host: &ScriptHost) {
    if !cfg!(target_os = "linux") {
        return;
    }
    forget_old_sessions();
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    host.shared("browser_agents.run", format!("{}-{nanos}", std::process::id()).as_str());
    let me: Me = Rc::new(RefCell::new(Host {
        id: format!("zgx-{}-{nanos:x}", std::process::id()),
        revision: 0,
        tabs: Vec::new(),
        rpc: None,
        attach: None,
        waiting: Vec::new(),
        requests: host.shared("browser_agents.requests", json_value(&json!([]))),
        tasks: cx.tasks.clone(),
    }));
    let tabs = me.clone();
    host.action("browser_agents.tabs", move |list| heard_tabs(&tabs, &list));
    let replies = me.clone();
    host.action("browser_agents.reply", move |answer| answered(&replies, &answer));
    let pictures = me.clone();
    host.action("browser_agents.picture", move |answer| pictured(&pictures, &answer));
    let weak = Rc::downgrade(&me);
    crate::engine::get().on_connect(move |rpc| {
        let Some(me) = weak.upgrade() else { return };
        let id = me.borrow().id.clone();
        let (on_item, on_end) = (Rc::downgrade(&me), Rc::downgrade(&me));
        let rpc_for_items = rpc.clone();
        let watch = rpc.watch_ending(
            "AttachBrowserHost",
            json!({ "hostId": id }),
            move |item| {
                if let Some(me) = on_item.upgrade() {
                    heard_request(&me, &rpc_for_items, item);
                }
            },
            move |_| {
                if let Some(me) = on_end.upgrade() {
                    let mut host = me.borrow_mut();
                    host.rpc = None;
                    host.waiting.clear();
                    host.requests.set(json_value(&json!([])));
                }
            },
        );
        me.borrow_mut().attach = Some(watch);
    });
}

/// The scripts' list of the window's tabs: sent when it changed.
fn heard_tabs(me: &Me, list: &Value) {
    let mut host = me.borrow_mut();
    let mut tabs: Vec<Json> = match value_json(list) {
        Json::Array(items) => items
            .iter()
            .filter_map(|t| {
                let (tab, chat) = (t["tab"].as_str()?, t["chat"].as_str()?);
                Some(json!({
                    "id": format!("{}/{tab}", host.id),
                    "chatId": chat,
                    "title": t["title"].as_str().unwrap_or("").chars().take(2000).collect::<String>(),
                    // A long redirect must not invalidate the entire desktop's inventory.
                    "url": t["url"].as_str().filter(|url| url.len() <= 16384),
                    "agentOwned": t["agentOwned"].as_bool().unwrap_or(false),
                    "loading": t["loading"].as_bool().unwrap_or(false),
                    "enabled": t["enabled"].as_bool().unwrap_or(false),
                }))
            })
            .collect(),
        _ => return,
    };
    tabs.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
    if tabs == host.tabs {
        return;
    }
    host.tabs = tabs;
    host.revision += 1;
    drop(host);
    publish(me);
}

/// The list to the engine, as it is when this runs.
fn publish(me: &Me) {
    let host = me.borrow();
    let Some(rpc) = host.rpc.clone() else { return };
    let params = json!({ "hostId": host.id, "revision": host.revision, "tabs": host.tabs });
    host.tasks.spawn(async move {
        let _ = rpc.call("UpdateBrowserHost", params).await;
    });
}

/// What the engine sent: that it's ready (the list goes), or a request.
fn heard_request(me: &Me, rpc: &Rpc, item: Json) {
    if item["ready"] == true {
        let mut host = me.borrow_mut();
        host.rpc = Some(rpc.clone());
        host.revision += 1;
        drop(host);
        publish(me);
        return;
    }
    let (Some(request_id), request) = (item["requestId"].as_str().map(str::to_owned), &item["request"]) else {
        return;
    };
    let host_id = me.borrow().id.clone();
    let tab = match request["browserId"].as_str() {
        // A new tab of the agent's own.
        None => Json::Null,
        Some(id) => match id.strip_prefix(&format!("{host_id}/")) {
            Some(tab) => tab.into(),
            None => {
                send_reply(me, request_id, Err("browser_not_found: tab belongs to another desktop".into()));
                return;
            }
        },
    };
    let mut command = request.clone();
    if let Some(fields) = command.as_object_mut() {
        fields.remove("chatId");
        fields.remove("browserId");
    }
    let action = command["action"].as_str().unwrap_or("").to_owned();
    let mut entry = json!({
        "id": request_id,
        "chat": request["chatId"],
        "tab": tab,
        "command": command,
    });
    if matches!(action.as_str(), "snapshot" | "click" | "fill" | "select" | "scroll") {
        entry["automation"] = AUTOMATION.replace("__ZERON_COMMAND__", &command.to_string()).into();
    }
    {
        let mut host = me.borrow_mut();
        host.waiting.push(entry);
        let list = Json::Array(host.waiting.clone());
        host.requests.set(json_value(&list));
    }
    // A page that never answers (a process gone, a dialog) still gets one.
    let weak = Rc::downgrade(me);
    let tasks = me.borrow().tasks.clone();
    tasks.spawn(async move {
        zgx::timer::sleep(ANSWER_WITHIN).await;
        if let Some(me) = weak.upgrade()
            && take(&me, &request_id).is_some()
        {
            send_reply(&me, request_id, Err("browser_timeout: page did not respond".into()));
        }
    });
}

/// The request `id`, if it still waits: no longer.
fn take(me: &Me, id: &str) -> Option<Json> {
    let mut host = me.borrow_mut();
    let at = host.waiting.iter().position(|r| r["id"] == id)?;
    let request = host.waiting.remove(at);
    let list = Json::Array(host.waiting.clone());
    host.requests.set(json_value(&list));
    Some(request)
}

/// The scripts' answer to a request.
fn answered(me: &Me, answer: &Value) {
    let answer = value_json(answer);
    let Some(id) = answer["id"].as_str() else { return };
    let Some(request) = take(me, id) else { return };
    let result = match answer["error"].as_str() {
        Some(error) => Err(error.to_owned()),
        None => {
            let value = answer.get("value").cloned().unwrap_or(Json::Null);
            // A tab an agent opened, by the id the next call names it by.
            if request["command"]["action"] == "new_tab"
                && let Some(tab) = value["tab"].as_str()
            {
                let host_id = me.borrow().id.clone();
                Ok(json!({ "browserId": format!("{host_id}/{tab}"), "loading": true }))
            } else {
                Ok(value)
            }
        }
    };
    send_reply(me, id.to_owned(), result);
}

/// A page's picture, made a PNG off the UI thread and answered.
fn pictured(me: &Me, answer: &Value) {
    let Some(Value::Str(id)) = answer.field("id") else { return };
    let Some(request) = take(me, id) else { return };
    let Some(id) = request["id"].as_str().map(str::to_owned) else { return };
    let Some(Value::Image(picture)) = answer.field("picture").cloned() else {
        send_reply(me, id, Err("browser_screenshot_failed: no picture".into()));
        return;
    };
    let me = me.clone();
    let tasks = me.borrow().tasks.clone();
    tasks.spawn(async move {
        let png = crate::pasted::off_thread(move || png_of(picture.width(), picture.height(), picture.pixels())).await;
        let result = match png {
            Some(Ok(png)) if png.len() <= MOST_PICTURE => {
                use base64::Engine as _;
                Ok(json!({ "mimeType": "image/png", "data": base64::engine::general_purpose::STANDARD.encode(png) }))
            }
            _ => Err("browser_screenshot_failed: image exceeds 8 MB or could not be encoded".into()),
        };
        send_reply(&me, id, result);
    });
}

fn png_of(width: u32, height: u32, rgba: &[u8]) -> Result<Vec<u8>, png::EncodingError> {
    let mut out = Vec::new();
    let mut encoder = png::Encoder::new(&mut out, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder.write_header()?;
    writer.write_image_data(rgba)?;
    writer.finish()?;
    Ok(out)
}

/// The answer to the engine, the tab list sent again first (as it is then).
fn send_reply(me: &Me, request_id: String, mut result: Result<Json, String>) {
    let weak = Rc::downgrade(me);
    let tasks = me.borrow().tasks.clone();
    tasks.spawn(async move {
        // (After this turn: the scripts' list follows what they just did.)
        zgx::timer::sleep(Duration::from_millis(30)).await;
        let Some(me) = weak.upgrade() else { return };
        let (rpc, host_id, inventory) = {
            let host = me.borrow();
            let Some(rpc) = host.rpc.clone() else { return };
            let inventory = json!({ "hostId": host.id, "revision": host.revision, "tabs": host.tabs });
            (rpc, host.id.clone(), inventory)
        };
        if let Err(error) = rpc.call("UpdateBrowserHost", inventory).await {
            result = Err(format!("browser_no_host: {error}"));
        }
        let result = match result {
            Ok(value) => json!({ "Ok": value }),
            Err(error) => json!({ "Err": error }),
        };
        let _ = rpc
            .call("ReplyBrowserHost", json!({ "hostId": host_id, "requestId": request_id, "result": result }))
            .await;
    });
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_agents_sessions_are_forgotten() {
        let dir = tempfile::tempdir().unwrap();
        let live = format!("agent-{}-12345-1", std::process::id());
        for name in ["agent-4294967295-12345-1", &live, "agent-notes", "zeron-local", "zeron-agent-7"] {
            std::fs::create_dir(dir.path().join(name)).unwrap();
        }
        assert_eq!(super::agents_sessions(dir.path().into()), [dir.path().join("agent-4294967295-12345-1")]);
        assert!(super::agents_sessions(dir.path().join("none")).is_empty());
    }
}
