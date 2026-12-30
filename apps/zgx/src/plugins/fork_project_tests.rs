use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::Duration;

use serde_json::{Value, json};
use zgx_script::testing::TestApp;

use super::{Calls, mount, sandbox_on, shows};

/// `time` on both clocks: timers go by the test's own (a sixtieth of a
/// second a frame), and a view's "how old is this reply" by the wall's.
pub(super) fn run_for(app: &TestApp, time: Duration) {
    for _ in 0..(time.as_secs_f64() * 60.).ceil() as usize {
        std::thread::sleep(Duration::from_millis(17));
        app.frames(1);
    }
}

fn hide(app: &TestApp, hidden: bool) {
    app.host
        .set_state("test.hidden", super::super::json_value(&json!(hidden)))
        .unwrap();
    app.frames(5);
}

pub(super) fn count(calls: &Calls, method: &str, action: Option<&str>) -> usize {
    calls
        .borrow()
        .iter()
        .filter(|(m, p)| m == method && action.is_none_or(|a| p["action"] == a))
        .count()
}

fn vm_running() -> Value {
    json!({
        "available": true,
        "settings": { "root": "/work/atlas", "toVm": [], "fromVm": [], "viewer": true, "startWith": [], "autoPorts": true },
        "vm": { "state": "running", "toVm": [], "fromVm": [] }, "result": null,
    })
}

/// A closed panel keeps its tab built: each view stops reading (a VM picture
/// starts `winvm`, a sandbox read `podman`) until it can be seen again.
/// `ms`: longer than the view's own interval.
fn reads_only_while_shown(plugin: &str, view: &str, method: &str, action: Option<&str>, ms: u64) {
    let time = Duration::from_millis(ms);
    let (mut app, calls) = mount(plugin, view, |method, params| match method {
        "GetProjectSandbox" => {
            json!({ "available": true, "sandbox": null, "build": { "running": true, "log": "▸ Building the image\n" } })
        }
        "GetProjectTerminals" => {
            json!({ "config": { "services": [] }, "runs": [], "startups": [] })
        }
        "ControlProjectWindowsVm" if params["action"] == "picture" => {
            json!({ "result": { "src": "host:none", "width": 1280, "height": 800 } })
        }
        "ControlProjectWindowsVm" => json!({ "result": { "os": "Windows 11 Pro" } }),
        "ListActiveProjectServices" => json!([]),
        _ => vm_running(),
    });
    let asked = || count(&calls, method, action);
    assert!(app.wait_until(|_| asked() > 0), "{}", app.tree());
    let seen = asked();
    run_for(&app, time);
    assert!(asked() > seen, "it reads on while it shows");
    hide(&app, true);
    run_for(&app, Duration::from_millis(100));
    let before = calls.borrow().len();
    run_for(&app, time);
    assert_eq!(
        calls.borrow().len(),
        before,
        "it read the engine while hidden: {:?}",
        &calls.borrow()[before..]
    );
    hide(&app, false);
    let at = asked();
    run_for(&app, time);
    assert!(asked() > at, "it reads again once shown");
    assert_eq!(app.error(), None);
}

#[test]
fn a_hidden_sandbox_tab_leaves_the_engine_alone() {
    reads_only_while_shown("project-sandbox", "view", "GetProjectSandbox", None, 2_500);
}

#[test]
fn hidden_sandbox_settings_leave_the_engine_alone() {
    reads_only_while_shown(
        "project-sandbox",
        "settings",
        "GetProjectSandbox",
        None,
        2_500,
    );
}

#[test]
fn a_hidden_services_tab_leaves_the_engine_alone() {
    reads_only_while_shown(
        "project-services",
        "view",
        "GetProjectTerminals",
        None,
        3_000,
    );
}

#[test]
fn a_hidden_vm_tab_takes_no_pictures() {
    reads_only_while_shown(
        "windows-vm",
        "view",
        "ControlProjectWindowsVm",
        Some("picture"),
        7_000,
    );
}

/// One place for them all: a page, opened from the tab's toolbar, which reads
/// nothing of the others itself.
#[test]
fn all_running_opens_the_page() {
    let (mut app, calls) = mount("project-services", "view", |_, _| json!({ "config": { "services": [] }, "runs": [], "startups": [] }));
    app.ui.scene.borrow_mut().resize(900., 650.);
    run_for(&app, Duration::from_millis(500));
    app.click("role:button \"All running\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "open")), "{}", app.tree());
    assert_eq!(calls.borrow().iter().find(|(m, _)| m == "open").unwrap().1, json!({ "page": "project-services/running-services" }));
    assert_eq!(count(&calls, "ListActiveProjectServices", None), 0);
    assert_eq!(app.error(), None);
}

#[test]
fn the_running_services_page_reads_only_while_shown() {
    reads_only_while_shown("project-services", "running", "ListActiveProjectServices", None, 3_500);
}

#[test]
fn a_sandbox_never_built_has_no_finished_build() {
    let (mut app, _) = mount(
        "project-sandbox",
        "view",
        |_, _| json!({ "available": false, "sandbox": null, "build": { "running": false, "log": "" }, "suggestedConfig": null }),
    );
    assert!(
        app.wait_until(|a| shows(a, "need Linux and rootless podman")),
        "{}",
        app.tree()
    );
    app.frames(30);
    // (The log's section is kept in the tree, hidden.)
    let finished = app
        .tree()
        .lines()
        .any(|l| l.contains("Finished") && !l.contains("hidden"));
    assert!(!finished, "{}", app.tree());
    assert!(
        app.find("role:button \"Set up\"").is_none(),
        "nothing to set up here: {}",
        app.tree()
    );
}

#[test]
fn services_that_cannot_be_read_say_why_and_try_again() {
    let up = Rc::new(Cell::new(false));
    let ready = up.clone();
    let (mut app, _) = mount("project-services", "view", move |_, _| {
        if ready.get() {
            json!({ "config": { "services": [{ "id": "web", "name": "Frontend", "command": "dev" }] }, "runs": [], "startups": [] })
        } else {
            json!({ "refused": "The project's device is offline" })
        }
    });
    assert!(
        app.wait_until(|a| shows(a, "Couldn't read this project's services")),
        "{} {:?}",
        app.tree(),
        app.error()
    );
    assert!(shows(&mut app, "The project's device is offline"));
    assert!(!shows(&mut app, "Loading services…"), "{}", app.tree());
    up.set(true);
    app.frames(30);
    app.click("role:button \"Try again\"");
    assert!(
        app.wait_until(|a| shows(a, "Frontend is stopped")),
        "{}",
        app.tree()
    );
    assert!(!shows(&mut app, "offline"));
}

fn worktree(phase: &str, step: &str) -> Value {
    json!({
        "settings": { "branchPrefix": "atlas/" }, "defaults": {}, "databases": [], "appServices": [], "hasOverrides": false,
        "worktrees": [{ "path": "/work/trees/falcon", "branch": "falcon", "state": { "phase": phase, "step": step } }],
    })
}

/// The worktree page of Project Services' settings, opened from Services in
/// that checkout.
fn worktree_page(answer: Rc<RefCell<Value>>) -> (TestApp, Calls) {
    let (mut app, calls) = mount("project-services", "setup", move |method, _| match method {
        "GetProjectTerminals" => {
            json!({ "config": { "services": [] }, "runs": [], "startups": [] })
        }
        "GetWorktreeSetupLog" => json!({ "output": "npm ci\n" }),
        _ => answer.borrow().clone(),
    });
    app.ui.scene.borrow_mut().resize(800., 1000.);
    assert!(
        app.wait_until(|a| shows(a, "Project defaults apply")),
        "{}",
        app.tree()
    );
    app.host
        .set_state(
            "services.settings_checkout",
            super::super::json_value(&json!("/work/trees/falcon")),
        )
        .unwrap();
    assert!(
        app.wait_until(|a| a.find("role:button \"Prepare worktree\"").is_some()),
        "{}",
        app.tree()
    );
    app.frames(40);
    (app, calls)
}

#[test]
fn worktree_removal_only_waits_for_its_own_editors_and_writes() {
    let (mut app, calls) = worktree_page(Rc::new(RefCell::new(worktree("notPrepared", ""))));
    let editors = app.host.shared("files.unsaved_editors", zgx_script::Value::Nil);
    let unrelated = json!([
        {"device":"other", "root":"/work/trees/falcon", "path":"remote.txt"},
        {"device":"d1", "root":"/work/trees/falcon-other", "path":"other.txt"}
    ]);
    let mut blocked = unrelated.clone();
    blocked.as_array_mut().unwrap().extend([
        json!({"device":"d1", "root":"/work/trees/falcon", "path":"draft.txt", "chat":"a", "tab":"t"}),
        json!({"device":"d1", "root":"/work/trees/falcon", "path":"pending.txt", "saving":true}),
    ]);
    editors.set(super::super::json_value(&blocked));
    app.click("role:button \"Remove worktree…\"");
    app.frames(30);
    assert!(shows(&mut app, "Unsaved changes in draft.txt"), "{}", app.tree());
    assert!(shows(&mut app, "Saving pending.txt"));
    assert!(!shows(&mut app, "remote.txt") && !shows(&mut app, "other.txt"));
    app.click("role:checkbox \"Discard uncommitted changes\"");
    app.keys("ctrl+Enter");
    app.frames(10);
    assert_eq!(count(&calls, "DeleteWorktree", None), 0);
    app.click("role:button \"Open editor\"");
    app.frames(30);
    let focus = app.host.shared("files.focus_editor", zgx_script::Value::Nil);
    assert_eq!(focus.signal().with_untracked(super::super::value_json), json!("t"));
    // A pending write alone still blocks removal. Its completion unblocks
    // the same dialog even with other worktrees and devices still dirty.
    editors.set(super::super::json_value(&json!([blocked[3]])));
    app.click("role:button \"Remove worktree…\"");
    app.frames(30);
    app.keys("ctrl+Enter");
    app.frames(10);
    assert_eq!(count(&calls, "DeleteWorktree", None), 0);
    editors.set(super::super::json_value(&unrelated));
    app.frames(10);
    app.click("role:button \"Remove worktree\"");
    assert!(app.wait_until(|_| count(&calls, "DeleteWorktree", None) == 1));
    assert_eq!(app.error(), None);
}

/// A setup is minutes long: its status follows the poll, and Cancel and the
/// log answer while it runs.
#[test]
fn a_worktree_s_setup_status_follows_the_engine() {
    let answer = Rc::new(RefCell::new(worktree("notPrepared", "")));
    let (mut app, calls) = worktree_page(answer.clone());
    assert!(shows(&mut app, "Not prepared"), "{}", app.tree());
    app.click("role:button \"Cancel setup\"");
    app.frames(5);
    assert_eq!(
        count(&calls, "CancelWorktreeSetup", None),
        0,
        "there is no setup to cancel"
    );
    *answer.borrow_mut() = worktree("preparing", "Installing dependencies");
    run_for(&app, Duration::from_millis(2_500));
    assert!(
        app.wait_until(|a| shows(a, "Preparing… · Installing dependencies")),
        "the status stayed as it was built: {}",
        app.tree()
    );
    app.click("role:button \"Cancel setup\"");
    assert!(
        app.wait_until(|_| count(&calls, "CancelWorktreeSetup", None) == 1),
        "{}",
        app.tree()
    );
    app.click("role:button \"Show setup log\"");
    assert!(app.wait_until(|a| shows(a, "npm ci")), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// A read slower than the poll is waited for, not superseded: superseded,
/// no answer would ever show.
#[test]
fn a_slow_worktree_read_is_not_piled_on() {
    let answer = Rc::new(RefCell::new(worktree("ready", "")));
    let (app, _) = worktree_page(answer);
    let asked = Rc::new(Cell::new(0));
    let heard = asked.clone();
    app.host.async_action(
        "plugin.project-services.workbench",
        move |_: zgx_script::Value| {
            heard.set(heard.get() + 1);
            std::future::pending::<Result<zgx_script::Value, String>>()
        },
    );
    run_for(&app, Duration::from_millis(6_500));
    assert_eq!(asked.get(), 1);
}

/// Every fork plugin's problems are said by the same control
/// (plugins-fork/fork_notice.luau): the page stays where it is, a read in
/// the background doesn't take the focus, and what was just pressed answers.
#[test]
fn a_problem_opens_for_a_press_not_a_poll_and_leaves_the_page_in_place() {
    let refused = Rc::new(Cell::new(""));
    let building = Rc::new(Cell::new(true));
    let (said, busy) = (refused.clone(), building.clone());
    let (mut app, calls) = mount("project-sandbox", "view", move |method, _| {
        if said.get() == method {
            return json!({ "refused": "The engine is away" });
        }
        let mut sandbox = sandbox_on();
        sandbox["build"]["running"] = json!(busy.get());
        if busy.get() {
            sandbox["build"]["step"] = json!(4);
            sandbox["build"]["since"] = json!(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() - 61);
        }
        sandbox
    });
    // (Closed, the panel stays built, hidden.)
    let details = |a: &mut TestApp| {
        a.tree().lines().any(|l| (l.contains("button \"Dismiss\"") || l.contains("button \"Try again\"")) && !l.ends_with("hidden"))
    };
    let place = |app: &mut TestApp, target: &str| {
        let node = app.target(target).unwrap_or_else(|e| panic!("{e}: {}", app.tree()));
        let b = app.ui.scene.borrow().bounds(node);
        (b.x, b.y, b.width, b.height)
    };
    // While it builds: which step, and its log, open by itself.
    let row = "role:text \"Build log\"";
    assert!(app.wait_until(|a| shows(a, "Ready") && shows(a, "step 4 · 1:0") && shows(a, "Building the image")), "{}", app.tree());
    app.frames(30);
    let (at, settings) = (place(&mut app, row), place(&mut app, "role:button \"Settings\""));

    // A poll fails while the build runs: the control only comes.
    refused.set("GetProjectSandbox");
    assert!(app.wait_until(|a| a.find("#sandbox-problem").is_some()), "{}", app.tree());
    app.frames(30);
    assert!(shows(&mut app, "The engine is away"), "it isn't announced: {}", app.tree());
    assert!(!details(&mut app), "a poll took the focus: {}", app.tree());
    assert_eq!((place(&mut app, row), place(&mut app, "role:button \"Settings\"")), (at, settings), "the page moved");

    // By keyboard: open, close, open, try again.
    app.click("#sandbox-problem");
    app.frames(30);
    assert!(details(&mut app), "{}", app.tree());
    assert_eq!(place(&mut app, row), at, "its panel moved the page");
    app.keys("Escape");
    app.frames(30);
    assert!(!details(&mut app), "{}", app.tree());
    app.keys("Enter");
    app.frames(30);
    assert!(details(&mut app), "the focus didn't come back to it: {}", app.tree());
    // Still away: the retry's answer opens too.
    app.click("role:button \"Try again\"");
    app.frames(5);
    assert!(app.wait_until(|a| details(a)), "a failed retry said nothing: {}", app.tree());
    app.frames(30);
    refused.set("");
    building.set(false);
    let asked = count(&calls, "GetProjectSandbox", None);
    app.click("role:button \"Try again\"");
    assert!(app.wait_until(|a| a.find("#sandbox-problem").is_none()), "{}", app.tree());
    assert!(count(&calls, "GetProjectSandbox", None) > asked);

    // What was just pressed fails: it opens by itself, and is put away.
    refused.set("SetProjectSandbox");
    assert!(app.wait_until(|a| a.find("role:button \"Rebuild…\"").is_some()), "{}", app.tree());
    app.frames(30);
    app.click("role:button \"Rebuild…\"");
    app.frames(30);
    app.click("role:button \"Rebuild now\"");
    assert!(app.wait_until(|a| details(a)), "a refused rebuild said nothing: {}", app.tree());
    app.click("role:button \"Dismiss\"");
    assert!(app.wait_until(|a| a.find("#sandbox-problem").is_none()), "{}", app.tree());
    assert_eq!(app.error(), None);
}
