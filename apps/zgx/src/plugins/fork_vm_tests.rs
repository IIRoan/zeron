//! The Windows VM's panel: what it says in each state, what its buttons ask
//! the engine for, and its timeline.
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};
use zgx_script::testing::TestApp;

use super::project::{count, run_for};
use super::{Calls, mount, run_luau, shows};

fn now() -> i64 {
    SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// The engine's reply for a connected project whose VM is as `vm` says.
fn reply(vm: Value, steps: Value) -> Value {
    json!({
        "available": true,
        "settings": { "root": "/work/atlas", "toVm": [3000], "fromVm": [], "viewer": true, "startWith": [], "autoPorts": true },
        "vm": vm, "history": { "revision": 1, "steps": steps }, "result": null,
    })
}

fn running() -> Value {
    json!({
        "state": "running", "toVm": [3000], "answering": [3000], "fromVm": [], "clipboard": true, "signedIn": true,
        "health": {
            "apps": [{ "name": "atlas.exe", "about": "Atlas Desktop" }, { "name": "explorer", "about": "Windows Explorer" }],
            "cpuLoadPercent": 12, "memoryMB": { "total": 16384, "free": 5120 }, "diskGB": { "total": 128, "free": 60 }, "uptimeSeconds": 60,
        },
    })
}

/// The panel over an engine that always answers `state`; what's done with the
/// VM answers the same.
fn panel(state: Value) -> (TestApp, Calls) {
    panel_of(Rc::new(RefCell::new(state)))
}

fn panel_of(state: Rc<RefCell<Value>>) -> (TestApp, Calls) {
    let (app, calls) = mount("windows-vm", "view", move |method, params| match method {
        "GetProjectWindowsVm" => state.borrow().clone(),
        "ControlProjectWindowsVm" => match params["action"].as_str().unwrap() {
            "picture" => json!({ "result": { "src": "host:none", "width": 1280, "height": 800, "mark": "a" } }),
            "step" => json!({ "result": { "output": "all of it {1}\n" } }),
            _ => state.borrow().clone(),
        },
        "GetProjectTerminals" => json!({ "config": { "services": [] }, "runs": [], "startups": [] }),
        "ListActiveProjectServices" => json!([]),
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    (app, calls)
}

/// What the panel asked the VM to do, its pictures and lists left out.
fn asked(calls: &Calls) -> Vec<String> {
    calls
        .borrow()
        .iter()
        .filter(|(m, _)| m == "ControlProjectWindowsVm")
        .map(|(_, p)| p["action"].as_str().unwrap().to_string())
        .filter(|a| a != "picture" && a != "step" && a != "snapshots")
        .collect()
}

fn see(app: &mut TestApp, words: &str) {
    assert!(app.wait_until(|a| shows(a, words)), "{words:?} isn't there: {:?} {}", app.error(), app.tree());
}

fn press(app: &mut TestApp, label: &str) {
    let button = format!("role:button \"{label}\"");
    assert!(app.wait_until(|a| a.find(&button).is_some()), "no {label:?}: {:?} {}", app.error(), app.tree());
    // (What just came fades in: a node at no opacity takes no click.)
    app.frames(30);
    app.click(&button);
    app.frames(30);
}

#[test]
fn an_agents_steps_in_a_row_are_one_line() {
    run_luau(
        "vm-lines",
        &[("windows-vm/model.luau", "model.luau"), ("fork_project.luau", "fork_project.luau")],
        r#"
local Model = require("./model")({})
assert(Model.level(50) == "normal" and Model.level(80) == "warning" and Model.level(95) == "critical")
local apps = Model.apps({ { name = "explorer", about = "Windows Explorer" }, { name = "atlas.exe" }, { name = "x", about = "Atlas.EXE" }, { name = "atlas" } })
assert(table.concat(apps, "|") == "File Explorer|atlas|Atlas", table.concat(apps, "|"))
local function step(id, at, who, chat)
	return { id = id, at = at, who = who, agent = if who == "agent" then "codex" else nil, chat = chat, kind = "exec" }
end
local lines = Model.lines({
	step("f", 9000, "agent", "a"), step("e", 8990, "agent", "a"), -- together
	step("d", 8980, "agent", "b"), -- another chat's
	step("c", 8970, "you"), step("b", 8960, "you"), -- the person's stay apart
	step("a", 1000, "agent", "b"),
}, { from = 8000, to = 9500 })
assert(#lines == 5, #lines)
assert(lines[1].kind == "did" and #lines[1].steps == 2 and lines[1].away == true)
-- (Named by its oldest: more done, it is the same line.)
assert(lines[1].id == "did:e" and lines[2].id == "d" and lines[5].id == "a")
-- Long after, it is another line.
assert(#Model.lines({ step("b", 9000, "agent", "a"), step("a", 5000, "agent", "a") }) == 2)
"#,
    );
}

#[test]
fn a_project_without_a_vm_is_offered_one() {
    let (mut app, calls) = panel(json!({ "available": true, "settings": null, "vm": null, "result": null }));
    see(&mut app, "No Windows VM for this project");
    press(&mut app, "Connect in settings");
    assert!(app.wait_until(|_| count(&calls, "open", None) > 0));
    assert_eq!(calls.borrow().iter().find(|(m, _)| m == "open").unwrap().1, json!({ "settings": "project:p1" }));
}

#[test]
fn a_running_vm_says_what_is_open_connected_and_used() {
    let steps = json!([
        { "id": "s3", "at": now() - 20, "who": "agent", "agent": "codex", "chat": "chat-2", "chatTitle": "Tray icon", "kind": "exec", "command": "npm test", "failed": true, "exit": 1, "output": "end\n" },
        { "id": "s2", "at": now() - 30, "who": "agent", "agent": "codex", "chat": "chat-2", "chatTitle": "Tray icon", "kind": "launch", "command": "atlas" },
        { "id": "s1", "at": now() - 3000, "who": "you", "kind": "view" },
    ]);
    let mut state = reply(running(), steps);
    state["link"] = json!({ "chat": "chat-2", "title": "Tray icon", "agent": "codex", "kept": false, "working": true });
    let (mut app, calls) = panel(state);
    for words in ["Windows is running", "used by Tray icon", "Atlas Desktop, File Explorer", "None set up", "CPU 12%, memory 11 of 16 GB", "60 GB free", "You opened the desktop", "Codex is using Windows"] {
        see(&mut app, words);
    }
    // An agent's steps are a line; it opens to them, and a step to all it printed.
    see(&mut app, "Codex did 2 things");
    assert!(!shows(&mut app, "npm test"), "{}", app.tree());
    app.frames(30);
    app.click("role:button ~\"Codex did 2 things\"");
    see(&mut app, "npm test");
    app.frames(60);
    app.click("role:button ~\"npm test\"");
    see(&mut app, "all of it {1}");
    // What went wrong is there without looking for it.
    see(&mut app, "Problems 1");
    // Shutting down says who and what it cuts off, and waits for a yes.
    press(&mut app, "Shut down…");
    see(&mut app, "Tray icon is working in it now and loses what it is doing there.");
    see(&mut app, "Atlas Desktop and File Explorer will close.");
    assert_eq!(asked(&calls), Vec::<String>::new());
    press(&mut app, "Shut down");
    assert!(app.wait_until(|_| asked(&calls) == ["stop"]), "{:?}", asked(&calls));
    assert_eq!(app.error(), None);
}

/// What a command printed opens by itself, as printed (a `{` in JSON or
/// PowerShell isn't a template); the same command again shows its new output.
#[test]
fn a_command_shows_what_it_printed() {
    let runs = Rc::new(Cell::new(0));
    let steps = Rc::new(RefCell::new(Vec::<Value>::new()));
    let (mut app, calls) = mount("windows-vm", "view", move |method, params| {
        let whole = |steps: &Vec<Value>| {
            let mut all = reply(running(), json!(steps));
            all["history"]["revision"] = json!(steps.len());
            all
        };
        match (method, params["action"].as_str()) {
            ("ControlProjectWindowsVm", Some("exec")) => {
                runs.set(runs.get() + 1);
                let (n, mut steps) = (runs.get(), steps.borrow_mut());
                steps.insert(0, json!({ "id": format!("r{n}"), "at": now(), "who": "you", "kind": "exec", "command": params["command"], "exit": 0, "output": format!("{{\"run\":{n}}}\n") }));
                whole(&steps)
            }
            ("ControlProjectWindowsVm", Some("step")) => {
                let steps = steps.borrow();
                let step = steps.iter().find(|s| s["id"] == params["command"]).unwrap();
                json!({ "result": { "output": step["output"] } })
            }
            ("ControlProjectWindowsVm", _) => json!({ "result": {} }),
            ("GetProjectWindowsVm", _) => whole(&steps.borrow()),
            ("ListActiveProjectServices", _) => json!([]),
            _ => json!({ "config": { "services": [] }, "runs": [], "startups": [] }),
        }
    });
    let command = "Get-Process | % { $_.Name }";
    see(&mut app, "Windows is running");
    for n in 1..=2 {
        app.fill("role:textbox \"Run a command in Windows\"", command);
        press(&mut app, "Run in PowerShell");
        see(&mut app, &format!("{{\"run\":{n}}}"));
        see(&mut app, command);
    }
    let sent = calls.borrow().iter().find(|(m, p)| m == "ControlProjectWindowsVm" && p["action"] == "exec").unwrap().1.clone();
    assert_eq!(sent["command"], command);
    assert_eq!(app.error(), None);
}

/// While it's off: started with its desktop, or by a command.
#[test]
fn an_off_vm_starts_with_its_desktop_or_for_a_command() {
    let off = || reply(json!({ "state": "stopped", "usualStart": 26 }), json!([]));
    let (mut app, calls) = panel(off());
    see(&mut app, "Windows is off");
    see(&mut app, "Takes about 25 seconds to start.");
    press(&mut app, "Start and open desktop");
    assert!(app.wait_until(|_| asked(&calls) == ["start", "view"]), "{:?}", asked(&calls));
    let (mut app, calls) = panel(off());
    see(&mut app, "Windows is off");
    app.fill("role:textbox \"Run a command in Windows\"", "hostname");
    press(&mut app, "Run in PowerShell");
    assert!(app.wait_until(|_| asked(&calls) == ["exec"]), "{:?}", asked(&calls));
    assert_eq!(app.error(), None);
}

/// Windows that takes far longer than it usually does says where it stands,
/// and waits on when told to.
#[test]
fn a_start_that_takes_too_long_says_where_it_is_stuck() {
    let vm = |since: i64| json!({ "state": "starting", "step": "signing in", "stepSince": now() - since, "usualStart": 20 });
    let (mut app, _) = panel(reply(vm(10), json!([])));
    see(&mut app, "Windows is starting");
    assert!(app.find("role:button \"Keep waiting\"").is_none(), "{}", app.tree());
    let (mut app, calls) = panel(reply(vm(130), json!([])));
    see(&mut app, "Windows is not up yet");
    see(&mut app, "Stuck at signing in for 2 minutes.");
    press(&mut app, "Ask the agent");
    let opened = calls.borrow().iter().find(|(m, _)| m == "open").unwrap().1.clone();
    assert!(opened["compose"].as_str().unwrap().contains("signing in") && opened["session"] == "chat-1", "{opened}");
    press(&mut app, "Keep waiting");
    see(&mut app, "Windows is starting");
    assert_eq!(asked(&calls), Vec::<String>::new());
    assert_eq!(app.error(), None);
}

/// Services by name: off, a line in passing that starts them; one that broke, a
/// problem. An action that failed: a line that can be put away.
#[test]
fn services_are_named_and_only_a_broken_one_is_a_problem() {
    let web = Rc::new(RefCell::new("running"));
    let seen = web.clone();
    let (mut app, calls) = mount("windows-vm", "view", move |method, params| {
        let status = *seen.borrow();
        match (method, params["action"].as_str()) {
            ("GetProjectWindowsVm", _) => {
                let mut vm = running();
                vm["answering"] = if status == "running" { json!([3000]) } else { json!([]) };
                reply(vm, json!([]))
            }
            ("GetProjectTerminals", _) => json!({ "config": { "services": [{ "id": "w", "name": "web", "command": "dev" }] }, "startups": [],
                "runs": [{ "serviceId": "w", "status": status, "ports": if status == "running" { json!([3000]) } else { json!([]) } }] }),
            ("ListActiveProjectServices", _) => json!([]),
            ("ControlProjectWindowsVm", Some("exec")) => json!({ "refused": "The VM hung up" }),
            ("ControlProjectWindowsVm", _) => json!({ "result": {} }),
            _ => json!({}),
        }
    });
    see(&mut app, "web");
    assert!(!shows(&mut app, "3000") && app.find("role:button \"Start web\"").is_none(), "{}", app.tree());
    *web.borrow_mut() = "stopped";
    run_for(&app, Duration::from_secs(7));
    see(&mut app, "Services are off");
    assert!(!shows(&mut app, "Problems 1"), "off isn't broken: {}", app.tree());
    *web.borrow_mut() = "failed";
    run_for(&app, Duration::from_secs(7));
    see(&mut app, "web stopped with an error, so Windows can't reach it");
    assert!(!shows(&mut app, "Services are off"), "{}", app.tree());
    press(&mut app, "Start web");
    let sent = calls.borrow().iter().find(|(m, _)| m == "ControlProjectTerminals").unwrap().1.clone();
    assert_eq!(sent, json!({ "serviceId": "w", "action": "start" }));
    app.fill("role:textbox \"Run a command in Windows\"", "hostname");
    press(&mut app, "Run in PowerShell");
    see(&mut app, "The VM hung up");
    press(&mut app, "Dismiss");
    assert!(app.wait_until(|a| !shows(a, "The VM hung up")), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// One chat has Windows at a time: another's is taken after a yes while that
/// chat works in it, and given back from the menu.
#[test]
fn one_chat_at_a_time_has_windows() {
    let link = Rc::new(RefCell::new(json!({ "chat": "chat-2", "title": "Tray icon", "agent": "codex", "kept": false, "working": true })));
    let held = link.clone();
    let (mut app, calls) = mount("windows-vm", "view", move |method, params| match method {
        "GetProjectWindowsVm" | "SetProjectWindowsVm" => {
            if let Some(to) = params["link"].as_str() {
                *held.borrow_mut() = if to.is_empty() { Value::Null } else { json!({ "chat": to, "title": "This one", "kept": true, "working": false }) };
            }
            let mut state = reply(running(), json!([]));
            state["link"] = held.borrow().clone();
            state
        }
        "ControlProjectWindowsVm" => json!({ "result": {} }),
        "ListActiveProjectServices" => json!([]),
        _ => json!({ "config": { "services": [] }, "runs": [], "startups": [] }),
    });
    app.ui.scene.borrow_mut().resize(720., 900.);
    let given = |calls: &Calls| calls.borrow().iter().filter(|(m, _)| m == "SetProjectWindowsVm").map(|(_, p)| p["link"].clone()).collect::<Vec<_>>();
    see(&mut app, "used by Tray icon");
    press(&mut app, "Use it in this chat");
    see(&mut app, "Tray icon is working in Windows now and loses it.");
    assert!(given(&calls).is_empty(), "taken without a yes");
    app.click("role:dialog >> role:button \"Use it in this chat\"");
    see(&mut app, "used by this chat");
    assert_eq!(given(&calls), [json!("chat-1")]);
    app.frames(60);
    press(&mut app, "More");
    app.click("role:menuitem \"Release\"");
    assert!(app.wait_until(|a| !shows(a, "used by")), "{}", app.tree());
    assert_eq!(given(&calls), [json!("chat-1"), json!("")]);
    assert_eq!(app.error(), None);
}

/// Every state's bar fits the panel at its narrowest (fit_policy's 360), and
/// what has no room there is in its menu.
#[test]
fn the_bar_fits_the_narrowest_panel() {
    let stuck = json!({ "state": "starting", "step": "signing in", "stepSince": now() - 130 });
    for (vm, title) in [(running(), "Windows is running"), (json!({ "state": "stopped" }), "Windows is off"), (stuck, "Windows is not up yet")] {
        let (mut app, calls) = panel(reply(vm, json!([])));
        app.ui.scene.borrow_mut().resize(360., 900.);
        see(&mut app, title);
        app.frames(60);
        let more = app.bounds("role:button \"More\"");
        assert!(more.x + more.width <= 360., "{title}: the bar runs out of the panel: {more:?}");
        if title == "Windows is not up yet" {
            press(&mut app, "More");
            app.click("role:menuitem \"Force stop…\"");
            see(&mut app, "This is like pulling the plug");
            press(&mut app, "Force stop");
            assert!(app.wait_until(|_| asked(&calls) == ["force_stop"]), "{:?}", asked(&calls));
        }
        assert_eq!(app.error(), None);
    }
}
