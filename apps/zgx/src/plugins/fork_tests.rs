//! The Linux fork's plugins (plugins-fork/): each loads into the shell as a
//! bundled one does, and the logic they share or keep apart from their
//! views (fork_sdk.luau's ports, the sandbox's and the VM's models) reads
//! the engine's replies as the desktop app did.
use std::path::{Path, PathBuf};

use serde_json::json;
use zgx_script::{ScriptHost, testing::TestApp};

use super::Item;
use super::examples_tests::{World, Heard, shell_with_limits};

/// Project Services, Project Sandbox and Windows VM: what they show and when
/// they read the engine.
#[path = "fork_project_tests.rs"]
mod project;
/// Windows VM's panel.
#[path = "fork_vm_tests.rs"]
mod vm;

fn shell_with(items: Vec<Item>, world: World) -> (TestApp, Heard) {
    shell_with_limits(items, world, crate::script_limits())
}

const FORK_PLUGINS: &[&str] = &["project-services", "zeron-git", "project-sandbox", "windows-vm", "linux-workbench", "pr-review"];

fn dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("plugins-fork")
}

/// Exercise the same self-contained snapshots the installer ships. Each
/// test thread owns its temporary resources until its last window closes.
fn bundled(id: &str) -> PathBuf {
    thread_local! {
        static RESOURCES: tempfile::TempDir = {
            let root = tempfile::tempdir().unwrap();
            let result = std::process::Command::new("python3")
                .arg(Path::new(env!("CARGO_MANIFEST_DIR")).join("scripts/bundle-fork-plugins.py"))
                .args(["--apply", "--resources"])
                .arg(root.path())
                .output().unwrap();
            assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
            root
        };
    }
    RESOURCES.with(|root| root.path().join("plugins-builtin").join(id))
}

/// A fork plugin as the bridge lists a bundled one.
fn fork(id: &str) -> Item {
    let dir = bundled(id);
    let manifest: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(dir.join("zeron-plugin.json")).unwrap()).unwrap();
    Item {
        json: json!({
            "id": id, "name": manifest["name"], "status": "on", "entry": manifest["entry"],
            "snapshot": dir, "permissions": manifest["permissions"], "commands": manifest["commands"],
            "ui": manifest.get("ui").cloned().unwrap_or(json!({})),
        }),
    }
}

/// What loading `items` into the shell said went wrong: a script that
/// failed as it loaded (the window's error), and each plugin's problems.
fn problems(items: Vec<Item>) -> Vec<(String, String)> {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (app, heard) = shell_with(items, world);
    let mut said: Vec<(String, String)> = app.error().map(|e| ("error".to_string(), e)).into_iter().collect();
    said.extend(heard.borrow().iter().filter(|(key, _)| key.ends_with(".problem")).cloned());
    said
}

#[test]
fn direct_windows_uses_the_bundled_workbench_without_host_plugins() {
    let empty = tempfile::tempdir().unwrap();
    assert!(super::direct_workbench(empty.path()).is_none());
    let dir = bundled("linux-workbench");
    let item = Item { json: super::direct_workbench(dir.parent().unwrap()).unwrap() };
    assert_eq!(item.permissions(), ["ui.replace"]);
    assert_eq!(item.plugin().unwrap().entry, dir.join("init.luau"));
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, heard) = shell_with(vec![item], world);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(60);
    assert_eq!(app.error(), None);
    assert!(app.find("fork-activity").is_some());
    assert!(!heard.borrow().iter().any(|(key, _)| key.ends_with(".problem")));
}

#[test]
fn direct_viewer_about_shows_the_host_and_manual_zip_instead_of_update_actions() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let about = app.host.shared("about", zgx_script::Value::Nil);
    let viewer = |connected| super::json_value(&json!({
        "app_version": "0.3.39-2.0", "app_build": "1793000000", "available": false,
        "viewer_host": "192.0.2.1:27816", "connected": connected,
        "engine_build": if connected { Some("abcdef1234.1793000000") } else { None },
    }));
    about.set(viewer(true));
    app.host.reload().unwrap();
    app.ui.scene.borrow_mut().resize(1200., 1200.);
    app.frames(30);
    assert!(!app.host.run_command("shell.check_updates"));
    assert!(app.host.run_command("shell.settings"));
    app.frames(30);
    app.click(r#"#settings-nav >> role:tab "About & updates""#);
    app.frames(30);
    for text in ["Linux host", "192.0.2.1:27816", "Connected · abcdef1", "Windows viewer", "0.3.39-2.0", "Windows ZIP"] {
        assert!(shows(&mut app, text), "missing {text}: {}", app.tree());
    }
    for text in ["Not connected to the engine", "Check for updates", "Not packaged yet", "Linux fork build"] {
        assert!(!shows(&mut app, text), "unexpected {text}");
    }
    about.set(viewer(false));
    app.frames(10);
    assert!(shows(&mut app, "Disconnected"));
    assert!(!shows(&mut app, "abcdef1"));
    assert_eq!(app.error(), None);
}

#[test]
fn every_fork_plugin_loads_into_the_shell() {
    for id in FORK_PLUGINS {
        let said = problems(vec![fork(id)]);
        assert!(said.is_empty(), "{id} reported problems: {said:?}");
    }
    // (One that fails as it loads is told: this test would see it.)
    let broken = tempfile::tempdir().unwrap();
    let broken = broken.path();
    std::fs::copy(bundled("project-sandbox").join("zeron.luau"), broken.join("zeron.luau")).unwrap();
    std::fs::write(broken.join("init.luau"), "local zeron = require(\"./zeron\")(\"project-sandbox\")\nerror(\"boom\")\n").unwrap();
    let mut item = fork("project-sandbox");
    item.json["snapshot"] = json!(broken);
    let said = problems(vec![item]);
    assert!(said.iter().any(|(_, words)| words.contains("boom")), "a broken plugin wasn't told: {said:?}");
}

fn run_fork_script(name: &str) -> TestApp {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let entry = bundled("zeron-git").join("test.luau");
    std::fs::copy(root.join(format!("tests/zeron-git/{name}.luau")), &entry).unwrap();
    let mut app = TestApp::new(move |runtime| {
        super::lend_design_system(ScriptHost::new(runtime, &entry), &root.join("ui/app.luau"))
    });
    app.ui.scene.borrow_mut().resize(700., 500.);
    app.frames(10);
    assert_eq!(app.error(), None, "{name}");
    app
}

#[test]
fn a_commit_opens_in_its_tab_with_its_files_and_parents() {
    let mut app = run_fork_script("commit");
    for said in ["Raise the tide", "Second line", "Ada", "tides.txt"] {
        assert!(app.wait_until(|a| shows(a, said)), "{said}: {}", app.tree());
    }
    app.click("role:link \"history.open_parent\"");
    assert!(app.wait_until(|a| a.text("opened") == "fed4321"), "{}", app.tree());
}

#[test]
fn git_reads_only_the_requested_comparison() {
    assert_eq!(run_fork_script("comparisons").text("passed"), "passed");
}

#[test]
fn git_reads_what_its_watcher_hears_without_reading_all_the_time() {
    let mut app = run_fork_script("watching");
    assert!(app.wait_until(|a| a.text("passed") == "passed"), "{:?}", app.error());
}

#[test]
fn a_turn_starts_with_a_message_and_not_with_an_answer() {
    let mut app = run_fork_script("turns");
    assert!(app.wait_until(|a| a.text("passed") == "passed"), "{:?}", app.error());
}

#[test]
fn reopened_git_comparison_lists_the_new_files_and_shows_their_diff() {
    let mut app = run_fork_script("reopen");
    assert!(shows(&mut app, "branch.txt"), "{}", app.tree());
    app.click("#close-tab");
    assert!(app.wait_until(|a| a.find("#open-tab").is_some()), "{}", app.tree());
    app.click("#open-tab");
    assert!(app.wait_until(|a| shows(a, "turn.txt") && shows(a, "diff.binary")), "{}", app.tree());
    assert!(!shows(&mut app, "branch.txt"), "{}", app.tree());
    assert_eq!(app.error(), None);
}

#[test]
fn fork_selection_ranges_mixed_sides_and_staging_follow_focus() {
    assert_eq!(run_fork_script("selection").text("passed"), "passed");
}
#[test]
fn fork_staging_projects_add_delete_and_partial_files_but_not_gitlinks() {
    assert_eq!(run_fork_script("staging").text("passed"), "passed");
}
#[test]
fn fork_remote_refresh_fetches_then_updates_both_commit_counts() {
    assert_eq!(run_fork_script("refresh").text("passed"), "passed");
}
#[test]
fn fork_staging_queue_reconciles_replies_and_failed_batches() {
    assert_eq!(run_fork_script("queue").text("passed"), "passed");
}

#[test]
fn workbench_status_needs_no_plugin_reply_with_or_without_a_snapshot() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (app, _) = shell_with(vec![fork("linux-workbench"), fork("project-services")], world);
    assert_eq!(app.error(), None);
    let calls = |id| app.host.shared(&format!("plugin.{id}.calls"), super::vlist(vec![]));
    let host = json!({ "on_in_window": true, "contributions": [] });
    for snapshot in [false, true] {
        let reply = super::immediate_status(&host, Some(&calls("linux-workbench")), snapshot).unwrap();
        assert_eq!(reply["on_in_window"], true);
        assert_eq!(reply["contributions"], json!([]));
        assert!(reply["placements_error"].as_str().unwrap().contains("doesn't support"));
        assert_eq!(reply.get("snapshot_error").is_some(), snapshot);
        // An SDK listener still gets the chance to report actual regions.
        assert!(super::immediate_status(&host, Some(&calls("project-services")), snapshot).is_none());
    }
}

/// The Linux Workbench replaces eight of Zeron's screens with the fork's
/// layout, kept in step with upstream's own (three-way merged): with a chat
/// open its panel, page, sidebar and files all run, and none may fail.
#[test]
fn the_workbench_runs_its_screens_with_a_chat_open() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let items = vec![fork("linux-workbench"), fork("project-services"), fork("project-sandbox"), fork("windows-vm")];
    let (mut app, heard) = shell_with(items, world);
    assert_eq!(app.error(), None, "{}", app.tree());
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(60);
    assert_eq!(app.error(), None, "with a chat open: {}", app.tree());
    let problems: Vec<_> = heard.borrow().iter().filter(|(key, _)| key.ends_with(".problem")).cloned().collect();
    assert!(problems.is_empty(), "{problems:?}");
    // The fork's layout: its activity rail is there.
    assert!(app.find("fork-activity").is_some(), "{}", app.tree());
}

#[test]
fn chat_usage_keeps_project_identity_and_shows_delegation_details() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let calls: Calls = Calls::default();
    let kept = calls.clone();
    app.host.async_action("chat.usage", move |asked: zgx_script::Value| {
        kept.borrow_mut().push(("chat.usage".into(), super::value_json(&asked)));
        async move {
            Ok(super::json_value(&json!({
                "cpu": 1., "memory": 1000, "read": 0, "written": 0,
                "processes": 1, "threads": 1, "cores": 4, "groups": [], "top": []
            })))
        }
    });
    assert!(app.host.run_command("delegate"));
    app.frames(30);
    app.hover("#shell-sidebar >> role:button \"Write the docs\"");
    assert!(
        app.wait_until(|_| !calls.borrow().is_empty()),
        "{} {:?}",
        app.tree(),
        app.error()
    );
    assert!(
        calls.borrow().iter().all(|(_, params)| params["project"] == "atlas"),
        "usage needs the stable project id: {:?}",
        calls.borrow()
    );
    assert!(shows(&mut app, "Atlas · docs"), "{}", app.tree());
    assert!(shows(&mut app, "Check the code samples"), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// The hover card's Allow stands only beside a command that is all there, and answers the one read.
#[test]
fn the_hover_card_allows_only_what_it_shows_whole() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let calls: Calls = Calls::default();
    let kept = calls.clone();
    app.host.async_action("chat.respond", move |asked: zgx_script::Value| {
        kept.borrow_mut().push(("chat.respond".into(), super::value_json(&asked)));
        async move { Ok(zgx_script::Value::Nil) }
    });
    app.host.async_action("chat.usage", |_: zgx_script::Value| async move {
        Ok(super::json_value(&json!({
            "cpu": 1., "memory": 1000, "read": 0, "written": 0,
            "processes": 1, "threads": 1, "cores": 4, "groups": [], "top": []
        })))
    });
    let ask = |app: &TestApp, request: &str, approval: serde_json::Value| {
        let session = json!({ "id": "b1", "state": "ready", "ask": { "request": request, "kind": "approval", "approval": approval } });
        app.host.shared("chat.lane.hover-card.session", zgx_script::Value::Nil).set(super::json_value(&session));
    };
    let rest = |app: &mut TestApp| {
        std::thread::sleep(std::time::Duration::from_millis(800));
        app.frames(10);
    };
    app.hover("#shell-sidebar >> role:button \"Ship the release\"");
    assert!(app.wait_until(|a| a.find(".chat-usage-card").is_some()), "{}", app.tree());
    app.frames(10);
    let command = |c: &str| json!({ "title": "Run this command?", "command": c });
    ask(&app, "r1", command("make check"));
    let allow = ".chat-usage-card >> role:button \"Allow\"";
    assert!(app.wait_until(|a| a.find(allow).is_some()), "{} {:?}", app.tree(), app.error());
    for (why, approval) in [
        ("its end is out of sight", command("cd build\nmake\nmake check\nmake install\nrm -rf ~/work")),
        ("it is longer than its three lines", command(&format!("{}rm -rf ~/work", "make check && ".repeat(20)))),
        ("the reviewer's remark on it isn't shown", json!({ "title": "Run this command?", "command": "git push", "detail": "Auto review flagged this: it force-pushes" })),
        ("a plan is read in the chat", json!({ "title": "Allow this?", "detail": "It starts.", "plan": "1. Look" })),
    ] {
        ask(&app, "r2", approval);
        rest(&mut app);
        assert!(app.find(allow).is_none(), "{why}: {}", app.tree());
        assert!(app.find(".chat-usage-card >> role:button \"Open\"").is_some());
    }
    ask(&app, "r3", command("make check"));
    rest(&mut app);
    assert!(app.find(allow).is_some(), "{}", app.tree());
    ask(&app, "r4", command("rm -rf ~/work"));
    app.frames(2);
    app.click(allow);
    app.frames(4);
    assert!(calls.borrow().is_empty(), "a press on its way for another command: {:?}", calls.borrow());
    rest(&mut app);
    app.click(allow);
    assert!(app.wait_until(|_| !calls.borrow().is_empty()));
    assert_eq!(calls.borrow()[0].1["request"], "r4");
    assert_eq!(app.error(), None);
}

/// `script` run in a window of its own, the named fork files beside it: it
/// passes by drawing `passed` (Luau `assert`s fail it).
fn run_luau(name: &str, files: &[(&str, &str)], script: &str) {
    let root = std::env::temp_dir().join(format!("zeron-fork-{name}-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    for (from, to) in files {
        std::fs::copy(dir().join(from), root.join(to)).unwrap();
    }
    let entry = root.join("app.luau");
    std::fs::write(&entry, format!("{script}\nreturn ui.text {{ id = 'passed', 'passed' }}")).unwrap();
    let mut app = TestApp::new(move |runtime| ScriptHost::new(runtime, &entry));
    app.frames(2);
    assert_eq!(app.error(), None, "{name}");
    assert_eq!(app.text("passed"), "passed", "{name}");
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn fork_sdk_reads_and_writes_ports_as_the_engine_does() {
    run_luau(
        "ports",
        &[("fork_sdk.luau", "fork_sdk.luau")],
        r#"
local z = require("./fork_sdk")({}, "test")
local ports, why = z.ports.parse("5432, 6379\n8000-8002")
assert(why == nil and #ports == 5 and ports[1] == 5432 and ports[3] == 8000 and ports[5] == 8002)
assert(#(z.ports.parse("")) == 0)
assert(select(2, z.ports.parse("0")) == "0 isn't a port or a range of ports")
assert(select(2, z.ports.parse("70000")) == "70000 isn't a port or a range of ports")
assert(select(2, z.ports.parse("80,abc")) == "abc isn't a port or a range of ports")
assert(select(2, z.ports.parse("9-3")) == "9-3 isn't a port range")
assert(z.ports.format({ 3001, 3000, 3002, 5432, 3000 }) == "3000-3002, 5432")
assert(z.ports.format(nil) == "")
local words = z.words("api, web\nworker  db")
assert(#words == 4 and words[1] == "api" and words[4] == "db")
assert(type(z.workbench) == "function")
"#,
    );
}

#[test]
fn the_sandbox_model_reads_its_build_log_as_the_desktop_did() {
    run_luau(
        "sandbox-model",
        &[("project-sandbox/model.luau", "model.luau"), ("fork_project.luau", "fork_project.luau")],
        r#"
local Model = require("./model")({})
local log = "▸ Checking the devcontainer config\nok\n▸ Building the image (devcontainer build)\nstep 3/9\n"
assert(Model.last_step(log) == "▸ Building the image (devcontainer build)")
assert(Model.latest(log) == "step 3/9")
assert(not Model.failed({ log = log }))
assert(Model.failed({ log = log .. "▸ Failed: the image didn't build\n" }))
assert(not Model.failed(nil) and Model.last_step(nil) == nil)
assert(Model.tail("a\nb\nc\n", 2) == "b\nc")
assert(Model.tail("", 600) == "")
"#,
    );
}

#[test]
fn project_models_share_reads_and_reject_late_results() {
    run_luau(
        "project-reads",
        &[
            ("fork_project.luau", "fork_project.luau"),
            ("windows-vm/model.luau", "vm.luau"),
            ("project-services/model.luau", "services.luau"),
            ("project-sandbox/model.luau", "sandbox.luau"),
        ],
        r#"
local calls = {}
local z = {
    context_of = function(kind, id)
        if kind == "session" then return { project = "p", cwd = "/tree" } end
        return { name = "Atlas", device = "d", path = "/repo" }
    end,
    workbench = function(method, context, params)
        local key = params.action or method
        return { after = function(_, yes, no)
            calls[key] = { yes = yes, no = no, count = (calls[key] and calls[key].count or 0) + 1 }
        end }
    end,
    toast = function() end,
    devices = function() return { peek = function() return {} end } end,
}
local vm = require("./vm")(z)
local sandbox = require("./sandbox")(z)
local services = require("./services")(z)
assert(services.context("s").scope.cwd == "/tree")
assert(services.context("s", nil, "/other").key == "d:p:/other:s")
assert(vm.context("s").scope.cwd == "/repo" and sandbox.context("s").key == "d:p")
local v = vm.get(vm.context("s"))
v.refresh()
v.disconnect()
calls.SetProjectWindowsVm.yes({})
calls.GetProjectWindowsVm.yes({settings = {}})
assert(v.reply:peek().settings == nil)
assert(calls.GetProjectWindowsVm.count == 2)
calls.GetProjectWindowsVm.yes({})
v.poll()
assert(calls.GetProjectWindowsVm.count == 2)
local s = sandbox.get(sandbox.context("s"))
s.refresh()
s.poll()
assert(calls.GetProjectSandbox.count == 1)
s.apply(true)
calls.GetProjectSandbox.no({message = "stale"})
assert(s.error:peek() == "" and calls.GetProjectSandbox.count == 2)
calls.SetProjectSandbox.yes({sandbox = {state = "ready"}})
calls.GetProjectSandbox.yes({})
assert(s.reply:peek().sandbox.state == "ready")
calls.GetProjectSandbox.no({message = "offline"})
assert(s.error:peek() == "offline")
s.refresh()
calls.GetProjectSandbox.yes({})
assert(s.error:peek() == "")
"#,
    );
}

/// PR Review asks the newest chat on the branch and keeps its answer.
#[test]
fn pr_review_asks_the_chat_on_the_branch_and_keeps_its_answer() {
    run_luau(
        "pr-review-ask",
        &[("pr-review/ask.luau", "ask.luau"), ("pr-review/checkout.luau", "checkout.luau")],
        r#"
local kept, listeners, sent = {}, {}, {}
local zeron = {
	store = function(key, default)
		kept[key] = kept[key] or default
		return {
			get = function(_) return kept[key] end,
			peek = function(_) return kept[key] end,
			set = function(_, v) kept[key] = v end,
		}
	end,
	sessions = function()
		return {
			a = { title = "Older", branch = "feat/x", updated = 1 },
			b = { title = "Newer", branch = "feat/x", updated = 5 },
			c = { title = "Elsewhere", branch = "main", updated = 9 },
		}
	end,
	send_message = function(m)
		table.insert(sent, m)
		return { after = function(self, ok) ok({ status = "sent" }) return self end }
	end,
	on = function(event, fn)
		listeners[event] = fn
		return function() end
	end,
}
local ask = require("./ask")(zeron)
local checkout = { project = "p", cwd = "/project", branch = "feat/x" }
local sessions = zeron.sessions()
for _, s in sessions do s.project = "p" s.cwd = "/project" end
sessions.other = { project = "other", cwd = "/other", branch = "feat/x" }
zeron.sessions = function() return sessions end
local chats = ask.chats("url", checkout)
assert(#chats == 2 and chats[1].id == "b" and chats[2].id == "a")
local pr ={ url = "https://github.com/o/r/pull/7", number = 7, title = "Add x" }
ask.send(pr, "b", { question = "Why?", where = "src/x.rs:3–5", snippet = "+let x = 1;", lang = "rs" })
assert(#sent == 1 and sent[1].chat == "b")
local text = sent[1].text
assert(string.find(text, 'pull request #7 "Add x" (https://github.com/o/r/pull/7)', 1, true))
assert(string.find(text, "`src/x.rs:3–5`", 1, true) and string.find(text, "```rs\n+let x = 1;\n```", 1, true))
assert(string.sub(text, -6) == "\n\nWhy?")
-- (A turn someone else set off isn't the answer.)
listeners["turn.finished"]({ chat = "b", outcome = "completed", reply = "Not this" })
assert(ask.of(pr.url)[1].reply == nil)
listeners["turn.finished"]({ chat = "b", outcome = "completed", by = { plugin = "pr-review" }, reply = "Because." })
local list = ask.of(pr.url)
assert(#list == 1 and list[1].reply == "Because." and list[1].outcome == "completed")
ask.clear(pr.url)
assert(#ask.of(pr.url) == 0)
-- (Questions that waited go as one message, numbered, answered in the chat.)
ask.send(pr, "b", { question = "", items = {
	{ question = "Real hash?", where = "Dockerfile:1", snippet = "+FROM x", lang = "dockerfile" },
	{ question = "Why here?", where = "src/x.rs:9" },
} })
local batch = sent[2].text
assert(string.find(batch, "2 questions", 1, true) and string.find(batch, "**1.** `Dockerfile:1`", 1, true))
assert(string.find(batch, "**2.** `src/x.rs:9`\n\nWhy here?", 1, true) and not string.find(batch, "Also:", 1, true))
assert(string.find(batch, "don't post, reply to or resolve anything on GitHub", 1, true))
-- (Fix: the thread quoted, the change or an answer, nothing on GitHub. A
-- chat has one of ours at a time: it waits for the batch's answer.)
ask.send(pr, "b", { kind = "fix", where = "src/x.rs:9", comments = { { login = "rev", body = "Use y\nplease" } } })
assert(sent[3] == nil and ask.status(ask.of(pr.url)[2]) == "held")
listeners["turn.finished"]({ chat = "b", outcome = "completed", by = { plugin = "pr-review" }, reply = "Both answered." })
local fix = sent[3].text
assert(string.find(fix, "> **@rev:** Use y\n> please", 1, true) and string.find(fix, "just answer it here", 1, true))
assert(ask.of(pr.url)[1].reply == "Both answered." and ask.of(pr.url)[2].kind == "fix")
-- The viewer asks once per diff line. Multiple notes at the same location
-- stay ordered, and an old-side note is distinct from a new-side note.
kept.asks = {
    {id="old", pr=pr.url, kind="review", reply='[{"path":"other","line":2}]'},
    {id="new", pr=pr.url, kind="review", reply='[{"path":"file","line":2},{"path":"file","line":2},{"path":"file","line":2,"side":"old"}]'},
}
local dismissed = ui.state("test.dismissed", {})
local parsed, parse = 0, ask.findings
ask.findings = function(reply) parsed += 1; return parse(reply) end
local notes = ask.notes(pr.url, dismissed)
for i = 1, 1000 do
    local matches = notes:get().lines[`file|n{i}`]
    if i == 2 then assert(#matches == 2) else assert(not matches) end
end
assert(parsed == 1 and notes:get().count == 3)
local lines = notes:get().lines
assert(lines["file|o2"][1].uid == "new|3:file:2")
dismissed:set({[lines["file|n2"][1].uid] = true})
assert(notes:get().count == 2 and notes:get().lines["file|n2"][1].uid == "new|2:file:2")
"#,
    );
}

#[test]
fn pr_review_starts_one_chat_in_the_matching_worktree_and_keeps_the_first_answer() {
    run_luau(
        "pr-review-start",
        &[
            ("pr-review/ask.luau", "ask.luau"),
            ("pr-review/checkout.luau", "checkout.luau"),
            ("pr-review/pulls.luau", "pulls.luau"),
            ("pr-review/github.luau", "github.luau"),
        ],
        r#"
local kept, listeners, sessions, made, sent = {}, {}, {}, {}, {}
local accept, reject
local function ok(value)
    return { after = function(_, done) done(value) end }
end
local zeron = {
    store = function()
        return { get = function() return kept end, peek = function() return kept end,
            set = function(_, v) kept = v end }
    end,
    projects = function() return { p = { here = true, device = "d", path = "/repo" } } end,
    sessions = function() return sessions end,
    run = function(program, args, opts)
        assert(program == "git" and args[1] == "worktree" and opts.cwd == "/repo")
        return ok({ status = 0, stdout = "worktree /repo\0branch refs/heads/main\0\0worktree /linked tree\0HEAD abc\0branch refs/heads/task/TS-1705\0\0" })
    end,
    new_chat = function(args)
        table.insert(made, args)
        return { after = function(_, yes, no) accept, reject = yes, no end }
    end,
    send_message = function(args) table.insert(sent, args) return ok({}) end,
    reason = tostring,
    on = function(event, fn) listeners[event] = fn end,
}
zeron.db = { exec = function() return ok(true) end }
local get_tree = zeron.run
local initialized, remotes = true, 0
zeron.run = function(program, args, opts)
    local lib = opts.cwd == "/repo/lib"
    if args[1] == "remote" then
        remotes += 1
        local repo = if lib and initialized then "O/Lib" else "O/R"
        return ok({status = 0, stdout = "upstream https://github.com/base/main.git\norigin git@github.com:" .. repo .. ".git"})
    elseif args[1] == "config" then
        return ok({status = 0, stdout = if lib then "" else "submodule.lib.path lib\nsubmodule.lib.url ../Lib.git"})
    elseif lib then
        assert(initialized and args[1] == "worktree")
        return ok({status = 0, stdout = "worktree /repo/lib\0branch refs/heads/not-checked-out\0\0"})
    end
    return get_tree(program, args, opts)
end
local pulls = require("./pulls")(zeron, {})
pulls.folder("/repo"):after(function(f)
    assert(f.preferred == "base/main" and f.own == "O/R" and f.subs[1].repo == "O/Lib")
end)
local ask = require("./ask")(zeron, pulls)
local pr = { url = "https://github.com/o/r/pull/899", headRefName = "task/TS-1705", number = 899 }
local found
ask.checkout(pr, function(c) found = c end)
assert(found and found.cwd == "/linked tree" and found.project == "p")
local q = { kind = "checks", checks = { {name = "Translation check"} } }
local why
assert(ask.send(pr, nil, q, function(err) why = err end, found))
assert(not ask.send(pr, nil, q, nil, found))
assert(#made == 1 and made[1].cwd == found.cwd and made[1].device == "d" and made[1].project == "p")
assert(string.find(made[1].prompt, "Translation check", 1, true))
reject("declined")
assert(why == "declined" and #kept == 0)
assert(ask.send(pr, nil, q, nil, found))
accept({chat = "new"})
assert(not ask.send(pr, nil, q, nil, found) and #made == 2)
assert(#sent == 0 and kept[1].chat == "new")
sessions.new = { project = "p", cwd = found.cwd, title = "Checks" }
listeners["turn.finished"]({chat = "new", by = {plugin = "pr-review"}, outcome = "completed", reply = "Fixed."})
assert(kept[1].reply == "Fixed.")
assert(ask.chats(pr.url, found)[1].id == "new")
assert(ask.send(pr, "new", {question = "How?"}))
assert(#made == 2 and #sent == 1 and sent[1].chat == "new")
pr.headRefName = "not-checked-out"
ask.checkout(pr, function(c) found = c end)
assert(found.prepare and found.cwd == "/repo" and #ask.chats(pr.url, found) == 0)
assert(ask.send(pr, nil, q, nil, found))
assert(string.find(made[3].prompt, "isolated worktree", 1, true))
pr.headRepo = "other/fork"
ask.checkout(pr, function(c) found = c end)
assert(not found)
pr.headRepo = "o/lib"
ask.checkout(pr, function(c) found = c end)
assert(found and found.cwd == "/repo/lib" and not found.prepare and remotes == 2)
-- An uninitialized submodule sees the parent Git repository.
initialized = false
pulls.forget()
ask.checkout(pr, function(c) found = c end)
assert(not found)
"#,
    );
}

/// (Fork.) An AI review: the model chosen reviews in a chat of its own, in
/// the checkout of the chat on the branch, and its findings go on GitHub as
/// one review: each on its line where the diff has it (new or old side),
/// the rest in the review's own words; every finding there when GitHub
/// refuses a line.
#[test]
fn pr_review_posts_an_ai_review_on_its_lines() {
    run_luau(
        "pr-review-ai",
        &[("pr-review/ask.luau", "ask.luau"), ("pr-review/checkout.luau", "checkout.luau")],
        r#"
local kept, listeners, made, posted = {}, {}, {}, {}
local refuse = false
local function ok(v) return { after = function(self, good) good(v) return self end } end
local zeron = {
	store = function(key, default)
		kept[key] = kept[key] or default
		return { get = function(_) return kept[key] end, peek = function(_) return kept[key] end, set = function(_, v) kept[key] = v end }
	end,
	sessions = function()
		return { a = { title = "Wrote it", branch = "feat/x", project = "p1", cwd = "/w/feat-x", device = "d1", updated = 1 } }
	end,
	on = function(event, fn) listeners[event] = fn return function() end end,
	s = function(key) return key end,
	reason = function(e) return tostring(e) end,
	new_chat = function(o) table.insert(made, o) return ok({ status = "sent", chat = `r{#made}` }) end,
}
local DIFF = table.concat({
	"diff --git a/src/x.rs b/src/x.rs", "index 1..2 100644", "--- a/src/x.rs", "+++ b/src/x.rs",
	"@@ -10,4 +10,4 @@ fn x() {", " ctx", "-old", "---- gone", "+new", "+added", " ctx2",
	"diff --git a/new.txt b/new.txt", "new file mode 100644", "--- /dev/null", "+++ b/new.txt",
	"@@ -0,0 +1,2 @@", "+one", "+two", "",
}, "\n")
local pulls = {
	diff = function(_, _) return ok(DIFF) end,
	submit_review = function(id, commit, event, body, threads)
		table.insert(posted, { id = id, commit = commit, event = event, body = body, threads = threads })
		if refuse and #threads > 0 then
			return { after = function(self, _, bad) bad("Line could not be resolved") return self end }
		end
		return ok({})
	end,
}
local ask = require("./ask")(zeron, pulls)
-- (Where a comment can stand: the hunk's lines, by side; not the header.)
local can = ask.commentable(DIFF)
local x = can["src/x.rs"]
assert(x.R10 and x.L10 and x.L11 and x.L12 and x.R11 and x.R12 and x.R13 and x.L13)
assert(not x.R14 and not x.L14 and not x.R9 and can["new.txt"].R2 and not can["new.txt"].L1)
local pr = { url = "https://github.com/o/r/pull/7", number = 7, title = "Add x", id = "PR_1", headRefName = "feat/x", baseRefName = "main", headRefOid = "h1", baseRefOid = "b1" }
local choice = { harness = "codex", model = "gpt-x", effort = "high", label = "GPT X", checkout = zeron.sessions().a }
assert(ask.ai_review(pr, choice))
assert(not ask.ai_review(pr, choice), "one at a time")
local m = made[1]
assert(#made == 1 and m.harness == "codex" and m.model == "gpt-x" and m.effort == "high")
assert(m.cwd == "/w/feat-x" and m.project == "p1" and m.device == "d1")
assert(string.find(m.prompt, "git diff b1...h1", 1, true) and string.find(m.prompt, "o/r", 1, true))
local e = ask.latest(pr.url, "ai_review")
assert(e.chat == "r1" and ask.status(e) == "sent" and #ask.of(pr.url) == 0)
-- (Another's turn there isn't the review.)
listeners["turn.finished"]({ chat = "r1", outcome = "completed", reply = "Not this" })
assert(#posted == 0)
local REPLY = table.concat({
	"Read the diff.", "```json", "[",
	'{"path": "src/x.rs", "line": 12, "side": "new", "severity": "bug", "title": "T1", "body": "B1"},',
	'{"path": "src/x.rs", "line": 12, "side": "old", "severity": "nit", "title": "T2", "body": "B2"},',
	'{"path": "src/x.rs", "line": 40, "side": "new", "severity": "risk", "title": "T3", "body": "B3"}',
	"]", "```", "", "Looks fine overall.",
}, "\n")
listeners["turn.finished"]({ chat = "r1", outcome = "completed", by = { plugin = "pr-review" }, reply = REPLY })
assert(#posted == 1)
local p = posted[1]
assert(p.id == "PR_1" and p.commit == "h1" and p.event == "COMMENT" and #p.threads == 2)
assert(p.threads[1].path == "src/x.rs" and p.threads[1].line == 12 and p.threads[1].side == "RIGHT")
assert(p.threads[2].line == 12 and p.threads[2].side == "LEFT")
assert(string.find(p.threads[1].body, "**Bug: T1**\n\nB1", 1, true) and string.find(p.threads[1].body, "AI review · GPT X", 1, true))
assert(string.find(p.body, "Looks fine overall.", 1, true) and string.find(p.body, "**Risk: T3** (`src/x.rs:40`) B3", 1, true))
e = ask.latest(pr.url, "ai_review")
assert(ask.status(e) == "posted" and e.posted.n == 2 and e.posted.off == 1)
-- (GitHub refuses a line: every finding in the review's own words.)
refuse = true
assert(ask.ai_review(pr, choice) and made[2] and ask.latest(pr.url, "ai_review").chat == "r2")
listeners["turn.finished"]({ chat = "r2", outcome = "completed", by = { plugin = "pr-review" }, reply = REPLY })
assert(#posted == 3 and #posted[3].threads == 0 and string.find(posted[3].body, "Findings:", 1, true))
assert(string.find(posted[3].body, "(`src/x.rs:12`) B1", 1, true) and string.find(posted[3].body, "(`src/x.rs:40`) B3", 1, true))
e = ask.latest(pr.url, "ai_review")
assert(ask.status(e) == "posted" and e.posted.n == 0 and e.posted.off == 3)
-- (An answer with no findings in it: said, nothing posted.)
refuse = false
choice.checkout = { project = "p", cwd = "/linked tree", device = "d" }
assert(ask.ai_review(pr, choice))
assert(made[3].cwd == "/linked tree" and made[3].project == "p")
listeners["turn.finished"]({ chat = "r3", outcome = "completed", by = { plugin = "pr-review" }, reply = "I couldn't read it." })
e = ask.latest(pr.url, "ai_review")
assert(#posted == 3 and ask.status(e) == "post_failed" and e.post_failed == "ai.no_findings")
"#,
    );
}

/// A plugin's words by their dotted names, as the plugin host hands them on.
fn flat(prefix: &str, words: &serde_json::Value, out: &mut serde_json::Map<String, serde_json::Value>) {
    for (key, value) in words.as_object().unwrap() {
        let key = format!("{prefix}{key}");
        if value.is_object() { flat(&format!("{key}."), value, out) } else { out.insert(key, value.clone()); }
    }
}

/// The design system's themes beside a test's script, which `setup` reads.
fn lend_themes(root: &Path) {
    let to = root.join("ds/themes");
    std::fs::create_dir_all(&to).unwrap();
    for theme in std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/ds/themes")).unwrap().flatten() {
        std::fs::copy(theme.path(), to.join(theme.file_name())).unwrap();
    }
}

/// PR Review as it ships, over tests/pr-review's GitHub and computer.
/// `script` sets `world` up first and may add to `steps`, which [`step`]
/// runs while the page is open. SQL is run by the plugins' own SQLite.
fn review_app(script: &str, width: f32) -> TestApp {
    let root = tempfile::tempdir().unwrap();
    let from = bundled("pr-review");
    for file in std::fs::read_dir(&from).unwrap().flatten().filter(|f| f.path().is_file()) {
        std::fs::copy(file.path(), root.path().join(file.file_name())).unwrap();
    }
    std::fs::rename(root.path().join("github.luau"), root.path().join("github_real.luau")).unwrap();
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    for file in std::fs::read_dir(ui_dir.join("../tests/pr-review")).unwrap().flatten() {
        std::fs::copy(file.path(), root.path().join(file.file_name())).unwrap();
    }
    lend_themes(root.path());
    let mut words = serde_json::Map::new();
    flat("", &serde_json::from_str(&std::fs::read_to_string(from.join("locales/en.json")).unwrap()).unwrap(), &mut words);
    std::fs::write(root.path().join("catalog.luau"), format!("return ui.json.decode([==[{}]==])", serde_json::Value::Object(words))).unwrap();
    let entry = root.path().join("test.luau");
    std::fs::write(&entry, format!(r#"
local world = require("./world")
local steps: {{ [string]: () -> () }} = {{}}
{script}
local step = ui.state("test.step", "")
ui.effect(function()
    local name = step:get()
    if name ~= "" then assert(steps[name], name)() end
end)
return require("./app")
"#)).unwrap();
    let mut app = TestApp::new(move |runtime| {
        let host = super::lend_design_system(ScriptHost::new(runtime, &entry), &ui_dir.join("app.luau"));
        // (Nobody's picture is fetched.)
        host.fetcher(|_: zgx_script::Request| async { Ok(zgx_script::Response { status: 404, headers: Vec::new(), body: Vec::new() }) });
        // (The function owns the fixture's folder: it lives as long as the app.)
        host.function("fixture.db", move |asked: zgx_script::Value| {
            super::json_value(&super::db::call(&root.path().join("db.sqlite"), &super::value_json(&asked)).unwrap())
        });
        host
    });
    app.ui.scene.borrow_mut().resize(width, 900.);
    app.frames(30);
    assert_eq!(app.error(), None, "{}", app.tree());
    app
}

/// Run one of the script's `steps`, and let what it changed be drawn.
fn step(app: &mut TestApp, name: &str) {
    app.host.set_state("test.step", super::json_value(&json!(name))).unwrap();
    app.frames(30);
    assert_eq!(app.error(), None, "{name}: {}", app.tree());
}

#[test]
fn pr_review_since_last_look_tracks_pushes_and_ignores_late_comparisons() {
    let mut app = review_app(r#"
world.view = "tab"
local baseline, b, c = string.rep("f", 40), string.rep("b", 40), string.rep("c", 40)
world.stored = { seen_heads = { [world.pr.url] = { head = baseline } } }
function world.compare(path)
    local prefix = `repos/acme/atlas/compare/{baseline}...`
    assert(string.sub(path, 1, #prefix) == prefix, path)
    local head = string.sub(path, #prefix + 1)
    local files = { { filename = "src/sync/queue.ts" } }
    if head == c then table.insert(files, { filename = "src/sync/added.ts" }) end
    return { files = files }
end
local older
function steps.push_b()
    world.hold.compare = true
    world.pr = table.clone(world.pr)
    world.pr.headRefOid = b
end
function steps.push_c()
    older = assert(world.held.compare)
    world.pr = table.clone(world.pr)
    world.pr.headRefOid = c
    world.pr.files = { world.pr.files[1], world.pr.files[2], world.file("src/sync/added.ts") }
    world.diff ..= world.patch({ { path = "src/sync/added.ts", lines = { "added line" } } })
end
function steps.newer() assert(world.asked.compare == 3); world.held.compare() end
function steps.older() older() end
"#, 1200.);
    app.click("role:tab \"Code\"");
    app.frames(30);
    app.click("role:button \"Since last look · 1\"");
    app.frames(20);
    assert!(shows(&mut app, "old queue line") && !shows(&mut app, "socket line"), "{}", app.tree());
    for push in ["push_b", "push_c"] {
        step(&mut app, push);
        app.click("role:button \"Refresh\"");
        app.frames(30);
        assert!(shows(&mut app, "socket line") && !shows(&mut app, "Since last look"), "{}", app.tree());
    }
    assert!(shows(&mut app, "added line"), "{}", app.tree());
    for reply in ["newer", "older"] {
        step(&mut app, reply);
        assert!(shows(&mut app, "Since last look · 2"), "{}", app.tree());
        assert!(shows(&mut app, "added line") && !shows(&mut app, "socket line"), "{}", app.tree());
    }
}

#[test]
fn pr_review_follows_a_push_and_keeps_what_it_showed_when_github_is_away() {
    let mut app = review_app(r#"
world.view = "tab"
world.pr.files[2].viewerViewedState = "VIEWED"
function steps.push()
    world.pr = table.clone(world.pr)
    world.pr.headRefOid = string.rep("b", 40)
    world.pr.files = { world.file("src/sync/queue.ts", 1), world.file("src/sync/socket.ts"), world.file("src/sync/added.ts") }
    world.diff = world.patch({ { path = "src/sync/queue.ts", lines = { "new queue line" } }, { path = "src/sync/socket.ts", lines = { "socket again" } }, { path = "src/sync/added.ts", lines = { "added line" } } })
end
function steps.asked_twice() assert(world.asked.diff == 2, tostring(world.asked.diff)) end
function steps.away() world.fail.all = "GitHub is away" end
function steps.back() world.fail.all = nil end
"#, 1200.);
    app.click("role:tab \"Code\"");
    assert!(app.wait_until(|a| shows(a, "old queue line")), "{}", app.tree());
    // A file already viewed stays folded.
    assert!(!shows(&mut app, "socket line"), "{}", app.tree());
    step(&mut app, "push");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a, "new queue line")), "the old diff stayed: {}", app.tree());
    assert!(!shows(&mut app, "old queue line"), "{}", app.tree());
    // The push's new file, and the one it took your mark off, stand open.
    assert!(shows(&mut app, "added line") && shows(&mut app, "socket again"), "{}", app.tree());
    step(&mut app, "asked_twice");

    step(&mut app, "away");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a, "GitHub is away")), "a failed refresh said nothing: {}", app.tree());
    assert!(shows(&mut app, "new queue line"), "{}", app.tree());
    // Refresh was just pressed: what went wrong opens over the page.
    assert!(app.wait_until(|a| a.find("role:button \"Try again\"").is_some()), "{}", app.tree());
    app.frames(30);
    app.keys("Escape");
    app.frames(30);
    step(&mut app, "back");
    app.click("#pr-review-problem");
    app.frames(10);
    app.click("role:button \"Try again\"");
    assert!(app.wait_until(|a| !shows(a, "GitHub is away")), "{}", app.tree());
    // The same commits: the diff isn't asked for again.
    step(&mut app, "asked_twice");
}

#[test]
fn a_line_comment_goes_to_the_commit_whose_lines_are_shown() {
    let mut app = review_app(r#"
world.view = "tab"
function steps.push()
    world.pr = table.clone(world.pr)
    world.pr.headRefOid = string.rep("b", 40)
    world.hold.diff = true
end
function steps.sent()
    for _, asked in world.log do
        if asked.name == "POST rest" then
            assert(asked.detail.body.commit_id == string.rep("a", 40), asked.detail.body.commit_id)
            return
        end
    end
    error("no comment was sent")
end
"#, 1200.);
    app.click("role:tab \"Code\"");
    assert!(app.wait_until(|a| shows(a, "old queue line")), "{}", app.tree());
    // The push is known, its diff still on the way: these are the old lines.
    step(&mut app, "push");
    app.click("role:button \"Refresh\"");
    app.frames(30);
    app.hover("#pr-review-diff >> .diff-line ~\"old queue line\"");
    app.frames(10);
    app.click("role:button \"Comment on line 2\"");
    app.frames(30);
    app.fill("role:textbox \"Comment\"", "Bound this");
    app.click("role:button \"Comment now\"");
    app.frames(30);
    step(&mut app, "sent");
}

/// The wide page's head is one line: what it cuts, its tooltips say whole.
#[test]
fn pr_review_says_a_cut_title_and_branch_whole() {
    let title = "Keep sync steady when the network drops, and say so in the status bar until every queued edit has gone out again";
    let mut app = review_app(&format!(r#"
world.view = "tab"
world.pr.title = "{title}"
world.pr.headRefName = "fix/sync-that-keeps-its-queue-while-offline-and-retries"
"#), 900.);
    assert!(app.wait_until(|a| a.find("github-pr-head").is_some()), "{}", app.tree());
    app.frames(30);
    let said = |app: &mut TestApp, words: &str| app.texts().iter().filter(|t| t.contains(words)).count();
    let end = app.bounds("#github-pr-head >> role:text \"→ main\"");
    assert!(end.x + end.width < 900., "the title pushed the branch out of the page: {end:?}");
    for (over, words) in [(title, title), ("→ main", "fix/sync-that-keeps-its-queue-while-offline-and-retries → main")] {
        let before = said(&mut app, words);
        // (Where it starts: the rest of it is cut.)
        let b = app.bounds(&format!("#github-pr-head >> role:text ~\"{over}\""));
        app.ui.dispatch(zgx::input::InputEvent::PointerMove { x: b.x + 8., y: b.y + b.height / 2. });
        assert!(app.wait_until(|a| said(a, words) > before), "nothing says {words}: {}", app.tree());
        app.hover("#github-pr-tabs");
        app.frames(60);
    }
}

#[test]
fn pr_review_lists_every_file_of_a_large_pull_request() {
    let mut app = review_app(r#"
world.pr.files = {}
for i = 1, 230 do table.insert(world.pr.files, world.file(`src/file_{i}.ts`)) end
local files = ui.state("test.files", 0)
local failed = ui.state("test.failed", "")
function steps.read()
    world.pulls.pr(world.pr.url):after(function(d) files:set(#d.files) end)
end
function steps.counted() assert(files:peek() == 230 and world.asked.files == 2, `{files:peek()} {world.asked.files}`) end
function steps.fails()
    world.fail.files = "GitHub is away"
    world.pulls.pr(world.pr.url):after(function() failed:set("resolved") end, function(why) failed:set(tostring(why)) end)
end
function steps.failed() assert(failed:peek() == "GitHub is away", failed:peek()) end
function steps.mid_push()
    world.fail.files = nil
    world.hold.files = true
    failed:set("")
    world.pulls.pr(world.pr.url):after(function() failed:set("resolved") end, function() failed:set("rejected") end)
end
function steps.release_page()
    world.pr.headRefOid = "new-head"
    world.held.files()
end
function steps.rejected() assert(failed:peek() == "rejected", failed:peek()) end
"#, 1000.);
    for name in ["read", "counted", "fails", "failed", "mid_push", "release_page", "rejected"] {
        step(&mut app, name);
    }
}

const REVIEW_HOME: &str = r#"
for i = 1, 8 do
    world.projects[`p{i}`] = { name = `Repo {i}`, path = `/work/r{i}`, here = true }
    world.remotes[`/work/r{i}`] = `acme/r{i}`
end
world.authored = { world.found("acme/r1", 1, "Steady row"), world.found("acme/r2", 2, "Changing row", { ci = "PENDING" }) }
world.requested = { world.found("acme/r3", 3, "Please look") }
"#;

#[test]
fn review_home_asks_once_for_every_repository_and_rebuilds_only_what_changed() {
    let mut app = review_app(&format!(r#"{REVIEW_HOME}
function steps.asked_once() assert(world.asked.search == 2, tostring(world.asked.search)) end
function steps.checks_fail()
    world.authored = {{ world.authored[1], world.found("acme/r2", 2, "Changing row", {{ ci = "FAILURE" }}) }}
end
function steps.watch()
    world.authored = {{ world.authored[1] }}
    world.requested = {{}}
    world.watch()
    local last = world.log[#world.log]
    assert(last.name == "search" and last.detail.background, "the watch isn't in the background")
end
"#), 900.);
    assert!(app.wait_until(|a| shows(a, "Steady row") && shows(a, "Changing row") && shows(a, "Please look")), "{}", app.tree());
    step(&mut app, "asked_once");
    let steady = app.target(".pr-review-row ~\"Steady row\"").unwrap();
    assert!(!shows(&mut app, "Checks failing"), "{}", app.tree());
    step(&mut app, "checks_fail");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a, "Checks failing")), "{}", app.tree());
    assert_eq!(app.target(".pr-review-row ~\"Steady row\"").unwrap(), steady, "an unchanged row was built again");
    // What the two-minute watch hears is shown without another request.
    step(&mut app, "watch");
    assert!(!shows(&mut app, "Please look"), "{}", app.tree());
    assert!(shows(&mut app, "Steady row"), "{}", app.tree());
}

#[test]
fn review_home_says_when_github_fails_and_when_there_is_nothing_to_ask() {
    let mut app = review_app(&format!("{REVIEW_HOME}\nworld.fail.search = 'GitHub is away'\nfunction steps.back() world.fail.search = nil end"), 900.);
    assert!(app.wait_until(|a| shows(a, "GitHub is away")), "{}", app.tree());
    assert!(!shows(&mut app, "No pull requests"), "a failure isn't an empty list: {}", app.tree());
    step(&mut app, "back");
    app.click("role:button \"Try again\"");
    assert!(app.wait_until(|a| shows(a, "Steady row") && !shows(a, "GitHub is away")), "{}", app.tree());

    // No project on GitHub: nothing is asked, and nothing keeps loading.
    let mut app = review_app("world.projects.p = { name = 'Local', path = '/work/local', here = true }", 900.);
    assert!(app.wait_until(|a| a.find("role:status").is_none()), "still loading: {}", app.tree());
}

#[test]
fn review_home_counts_checks_and_folds_what_is_done_last() {
    let mut app = review_app(&format!(r#"{REVIEW_HOME}
local function ci(state, ok, bad, running)
    return {{ state = state, contexts = {{ totalCount = ok + bad + running, checkRunCountsByState = {{
        {{ state = "SUCCESS", count = ok - 1 }}, {{ state = "SKIPPED", count = 1 }}, {{ state = "FAILURE", count = bad }}, {{ state = "IN_PROGRESS", count = running }},
    }} }} }}
end
world.authored = {{
    world.found("acme/r1", 1, "Two fail", {{ ci = ci("FAILURE", 12, 2, 0) }}),
    world.found("acme/r2", 2, "Still going", {{ ci = ci("PENDING", 6, 0, 3) }}),
    world.found("acme/r2", 4, "All good", {{ ci = ci("SUCCESS", 14, 0, 0) }}),
}}
world.sessions.s1 = {{ title = "Shipped chat", branch = "done", cwd = "/work/r1", updated = 5 }}
world.branches.done = world.found("acme/r1", 9, "Shipped", {{ state = "MERGED" }})
"#), 1100.);
    assert!(app.wait_until(|a| shows(a, "Two fail") && shows(a, "Closed and merged (1)")), "{}", app.tree());
    let tree = app.tree();
    for (row, said) in [("Two fail", "2 failing"), ("Still going", "6/9"), ("All good", "14/14")] {
        let from = tree.find(&format!("text \"{row}\"")).unwrap_or_else(|| panic!("no {row}: {tree}"));
        let of_row = tree[from..].split("button \"acme/").next().unwrap();
        assert!(of_row.contains(&format!("text \"{said}\"")), "{row} doesn't say {said}: {of_row}");
    }
    // One header, its name once; what is done after everything still open.
    assert_eq!(tree.matches("text \"Pull requests\"").count(), 1, "{tree}");
    assert!(tree.find("Closed and merged (1)") > tree.find("Waiting for review"), "{tree}");
    // The page has the keys as it opens: `/` goes to the field.
    app.keys("/");
    app.frames(10);
    assert!(app.tree().lines().any(|l| l.contains("textbox") && l.contains("focused")), "{}", app.tree());
}

#[test]
fn pr_review_lists_the_threads_under_the_files_and_shows_one_pressed() {
    let mut app = review_app(r#"
world.view = "tab"
local lines = {}
for i = 1, 80 do lines[i] = `queue {i}` end
world.pr.files = { world.file("src/sync/queue.ts", 80), world.file("src/sync/socket.ts", 1) }
world.diff = world.patch({ { path = "src/sync/queue.ts", lines = lines }, { path = "src/sync/socket.ts", lines = { "socket line" } } })
local function thread(id, path, line, login, more)
    local t = { id = id, path = path, line = line, originalLine = line, diffSide = "RIGHT", isResolved = false, isOutdated = false,
        comments = { nodes = { { id = `c{id}`, author = { login = login }, body = `Said by {login}`, createdAt = world.iso(600) } } } }
    for k, v in more or {} do t[k] = v end
    return t
end
world.pr.reviewThreads = { nodes = {
    thread("t2", "src/sync/socket.ts", 2, "maya"),
    thread("t1", "src/sync/queue.ts", 3, "linus", { isResolved = true }),
    thread("t3", "src/sync/queue.ts", nil, "grace", { originalLine = 40, isOutdated = true }),
} }
"#, 1200.);
    app.click("role:tab \"Code\"");
    assert!(app.wait_until(|a| shows(a, "queue 1")), "{}", app.tree());
    app.frames(30);
    let list = app.tree();
    assert!(list.contains("2 of 3 open"), "{list}");
    // In the files' order, each with where it stands.
    let at = |words: &str| list.find(words).unwrap_or_else(|| panic!("no {words}: {list}"));
    assert!(at("queue.ts:3 · linus · resolved") < at("queue.ts:40 · grace · outdated"), "{list}");
    assert!(at("queue.ts:40 · grace · outdated") < at("socket.ts:2 · maya · open"), "{list}");
    assert!(!shows(&mut app, "Said by maya"), "{}", app.tree());
    app.click(".pr-review-thread-row ~\"socket.ts:2\"");
    assert!(app.wait_until(|a| shows(a, "Said by maya")), "the thread wasn't shown: {}", app.tree());
}

#[test]
fn pr_review_keeps_a_bounded_number_of_diffs() {
    let mut app = review_app(r#"
local zeron = { s = function(k) return k end, db = {} }
for _, op in { "exec", "query" } do
    zeron.db[op] = function(sql, params)
        local rows = ui.call_sync("fixture.db", { op = op, sql = sql, params = params })
        return { after = function(self, ok) ok(rows); return self end }
    end
end
local gh = require("./github_real")(zeron, { token = function() return nil end })
function steps.keep()
    gh.keep("pr:kept", { title = "Kept" })
    for i = 1, 60 do gh.keep(`diff:{i}`, `patch {i}`) end
    local count = ui.call_sync("fixture.db", { op = "query", sql = "SELECT key FROM cache WHERE key LIKE 'diff:%'" })
    assert(#count == 40, tostring(#count))
    local function read(key)
        local found
        gh.cached(key, function(value) found = value end)
        return found
    end
    assert(read("diff:60") == "patch 60" and read("diff:1") == nil and read("pr:kept").title == "Kept")
end
"#, 900.);
    step(&mut app, "keep");
}

/// The Git panel's working tree as it ships (tests/zeron-git/working.luau).
fn working_tree(case: &str) -> TestApp {
    let root = bundled("zeron-git");
    lend_themes(&root);
    let mut words = serde_json::Map::new();
    flat("", &serde_json::from_str(&std::fs::read_to_string(root.join("locales/en.json")).unwrap()).unwrap(), &mut words);
    std::fs::write(root.join("catalog.luau"), format!("return ui.json.decode([==[{}]==])", serde_json::Value::Object(words))).unwrap();
    let mut app = run_fork_script("working");
    app.host.set_state("working.case", super::json_value(&json!(case))).unwrap();
    app.frames(30);
    assert_eq!(app.error(), None, "{}", app.tree());
    app
}

#[test]
fn git_says_what_went_wrong_and_when_nothing_changed() {
    let mut app = working_tree("clean");
    assert!(app.find("#git-fork-clean").is_some(), "{}", app.tree());
    let mut app = working_tree("error");
    assert!(shows(&mut app, "Remove .git/index.lock"), "{}", app.tree());
    // The files stay under it, and it can be put away.
    assert!(shows(&mut app, "queue.ts"), "{}", app.tree());
    if app.find("role:button \"Dismiss\"").is_none() {
        app.click("#git-problem");
        app.frames(10);
    }
    app.click("role:button \"Dismiss\"");
    app.frames(30);
    assert!(!shows(&mut app, "Remove .git/index.lock"), "{}", app.tree());
    assert!(app.find("#git-problem").is_none(), "{}", app.tree());
    // Never read: the page says so itself, not that nothing changed.
    let mut app = working_tree("unread");
    assert!(app.find("#git-fork-failed").is_some() && app.find("#git-fork-clean").is_none(), "{}", app.tree());
    assert!(app.find("role:button \"Try again\"").is_some() && app.find("#git-problem").is_none(), "{}", app.tree());
}

#[test]
fn git_discard_staged_warns_about_both_sides_and_can_unstage_instead() {
    let mut app = working_tree("partial");
    let row = app.bounds("role:button \"staged partial.ts\"");
    zgx_script::driver::right_click_at(&mut app.ui, (row.x + row.width / 2., row.y + row.height / 2.));
    app.frames(20);
    app.click("\"Discard selected…\"");
    app.frames(30);
    assert!(shows(&mut app, "staged and unstaged changes"), "{}", app.tree());
    app.click("role:button \"Unstage\"");
    app.frames(30);
    let calls = app.host.states().iter().find(|(k, _)| k.ends_with("working.asked")).map(|(_, v)| super::value_json(v)).unwrap();
    assert_eq!(calls["SetCheckoutStaged"].as_f64(), Some(1.));
    assert!(calls.get("DiscardCheckoutChanges").is_none());
    assert!(app.find("role:button \"unstaged partial.ts\"").is_some(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// Its toolbar names the checkout, which opens the app's Worktrees tab.
#[test]
fn git_names_the_checkout_and_opens_the_worktrees() {
    let mut app = working_tree("clean");
    assert!(app.wait_until(|a| a.find("#git-checkout >> \"keen-falcon\"").is_some()), "{}", app.tree());
    app.click("#git-checkout");
    app.frames(5);
    let opened = app.host.states().iter().find(|(name, _)| name.ends_with("working.opened")).map(|(_, v)| super::value_json(v));
    assert_eq!(opened, Some(json!("worktrees")));
    assert_eq!(app.error(), None);
}

/// However narrow the panel, its bar folds: Refresh and More stay in it.
#[test]
fn git_keeps_refresh_and_more_in_a_narrow_panel() {
    let mut app = working_tree("clean");
    for width in [650., 480., 400., 360.] {
        app.ui.scene.borrow_mut().resize(width, 800.);
        app.frames(20);
        let bar = app.bounds("#git-head");
        assert!(bar.x + bar.width <= width + 0.5, "{width}: {bar:?}");
        for button in ["Refresh", "More"] {
            let at = app.bounds(&format!("#git-head >> role:button \"{button}\""));
            assert!(at.width > 0. && at.x + at.width <= bar.x + bar.width + 1., "{width}: {button} at {at:?} in {bar:?}");
        }
    }
    assert_eq!(app.error(), None);
}

#[test]
fn git_diff_clears_the_previous_patch_and_retries_only_the_selected_row() {
    let mut app = working_tree("slow");
    app.ui.scene.borrow_mut().resize(1000., 800.);
    app.frames(20);
    let reply = |app: &mut TestApp, step: &str| {
        app.host.set_state("working.reply", super::json_value(&json!(step))).unwrap();
        app.frames(10);
        assert_eq!(app.error(), None);
    };
    for _ in 0..2 {
        app.click("role:button \"staged src/sync/offline.ts\"");
        app.frames(10);
        assert!(shows(&mut app, "offline line") && shows(&mut app, "Partial diff"), "{}", app.tree());
        app.click("role:button \"staged src/sync/queue.ts\"");
        app.frames(10);
        assert!(shows(&mut app, "Loading the diff"), "{}", app.tree());
        assert!(app.find("#git-fork-diff >> .diff-line").is_none() && !shows(&mut app, "Partial diff"));
    }
    reply(&mut app, "fail");
    assert!(shows(&mut app, "Cannot read queue.ts"), "{}", app.tree());
    assert!(app.find("#git-fork-diff >> .diff-line").is_none());
    app.click("role:button \"Try again\"");
    app.frames(10);
    reply(&mut app, "late");
    assert!(shows(&mut app, "Loading the diff") && !shows(&mut app, "obsolete line"));
    reply(&mut app, "retry");
    assert!(shows(&mut app, "queue line") && !shows(&mut app, "offline line"), "{}", app.tree());
}

#[test]
fn git_walks_a_large_selection_once_not_once_a_row() {
    let mut app = working_tree("many");
    app.host.set_state("working.select_all", super::json_value(&json!(true))).unwrap();
    app.frames(10);
    let walked = |app: &TestApp| app.host.states().iter().find(|(name, _)| name.ends_with("working.walked")).map(|(_, v)| super::value_json(v));
    let n = walked(&app).unwrap().as_f64().unwrap();
    assert!((1. ..=12.).contains(&n), "380 rows walked the selection {n} times");
    assert_eq!(app.error(), None, "{}", app.tree());
}

type Calls = std::rc::Rc<std::cell::RefCell<Vec<(String, serde_json::Value)>>>;

/// A fork plugin's tab view (`view`), or its section of a project's settings
/// page (`settings`), alone in a window with the design system: the project
/// "Atlas" on device d1, its project tools answered by `reply` (method,
/// params → the engine's reply) and every call kept in order (a
/// `zeron.open` or `zeron.compose` among them, as "open").
fn mount(
    plugin: &str,
    view: &str,
    reply: impl Fn(&str, &serde_json::Value) -> serde_json::Value + 'static,
) -> (TestApp, Calls) {
    let root = bundled(plugin);
    let entry = root.join("app.luau");
    // (@ds/tokens reads the themes from the app's own folder.)
    let themes = root.join("ds/themes");
    std::fs::create_dir_all(&themes).unwrap();
    for theme in std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/ds/themes")).unwrap() {
        let theme = theme.unwrap().path();
        std::fs::copy(&theme, themes.join(theme.file_name().unwrap())).unwrap();
    }
    std::fs::write(
        &entry,
        format!(
            r#"
local fake = {{
	projects = function() return {{p1={{name="Atlas",device="d1"}}}} end,
	context_of = function(kind, id)
		if kind == "project" then
			return {{ id = id, name = "Atlas", path = "/work/atlas", device = "d1" }}
		end
		return {{ id = id }}
	end,
	window = function() return {{ shown = true, active = true }} end,
	context = function(name) return if name == "session" then {{ id = "chat-1" }} else nil end,
	compose = function(text, to) ui.invoke("test.open", {{ compose = text, session = to.session }}) end,
	toast = function(text) ui.invoke("test.toast", text) end,
	open = function(to) ui.invoke("test.open", to) end,
	devices = function() return ui.state("test.devices", {{ {{ id = "d1", name = "Workstation", here = true }} }}) end,
}}
-- (The app's own, @ds/tokens: without them a row has no height to click, a
-- toolbar's button no size and a dialog no width.)
if "{plugin}" == "windows-vm" then
	require("@ds/tokens").setup()
else
	ui.theme.tokens {{ zeron = {{ size = {{ row = 28, two = 44, bar = 36, button = 28, button_sm = 24, icon = 16, dot = 6 }}, menu = {{ row = 28 }}, icon_button = {{ sm = 24 }}, dialog = {{ sm = 400 }} }} }}
end
local zeron = require("./fork_sdk")(fake, "{plugin}")
local Model = require("./model")(zeron)
local shown
if "{view}" == "settings" then
	local Settings = require("./settings")(zeron, Model)
	shown = ui.scroll {{ w_full = true, h_full = true, Settings {{ model = Model.get(Model.context(nil, "p1")) }} }}
elseif "{view}" == "setup" then
	local Setup = require("./editor")(zeron, Model).Setup
	shown = ui.scroll {{ w_full = true, h_full = true, Setup {{ model = Model.get(Model.context(nil, "p1")) }} }}
elseif "{view}" == "running" then
	shown = ui.scroll {{ w_full = true, h_full = true, require("./running")(zeron, Model) {{}} }}
elseif "{view}" == "services" then
	local View = require("./view")(zeron, Model)
	local open = ui.state("test.services.open", false)
	-- The foreground chat can create the checkout model in an effect before the pane opens.
	ui.effect(function()
		if not open:get() then Model.get(Model.context("chat", "p1")) end
	end)
	shown = ui.presence(function() return if open:get() then "services" else "chat" end, function(route)
		if route == "services" then return View {{ project = "p1" }} end
		return ui.button {{ id = "open-services", on_click = function() open:set(true) end, ui.text {{ "Open services" }} }}
	end, {{ w_full = true, h_full = true }})
elseif "{view}" == "log" then
	local Log = require("./log")(zeron, Model)
	local open = ui.state("test.log.open", true)
	shown = ui.presence(function() return if open:get() then "log" else "" end, function(which)
		return if which == "log" then Log.Log {{ service = "web", project = "p1" }} else ui.div {{}}
	end, {{ w_full = true, h_full = true }})
else
	shown = require("./view")(zeron, Model) {{ project = "p1" }}
end
-- (`test.hidden`: as the panel keeps its tab, built, while it's closed.)
return ui.div {{ w_full = true, h_full = true, hidden = ui.state("test.hidden", false), shown }}
"#
        ),
    )
    .unwrap();
    let calls: Calls = Calls::default();
    let kept = calls.clone();
    let reply = std::rc::Rc::new(reply);
    let action = format!("plugin.{plugin}.workbench");
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let app = TestApp::new(move |runtime| {
        let host = super::lend_design_system(ScriptHost::new(runtime, entry.clone()), &ui_dir.join("app.luau"));
        host.action("test.toast", |_| {});
        let opened = kept.clone();
        host.action("test.open", move |to: zgx_script::Value| opened.borrow_mut().push(("open".into(), super::value_json(&to))));
        let (calls, reply) = (kept.clone(), reply.clone());
        host.async_action(action.clone(), move |asked: zgx_script::Value| {
            let asked = super::value_json(&asked);
            let method = asked["method"].as_str().unwrap_or_default().to_string();
            calls.borrow_mut().push((method.clone(), asked["params"].clone()));
            let answer = reply(&method, &asked["params"]);
            // (`refused`: the call's error, not its reply.)
            async move {
                match answer["refused"].as_str() {
                    Some(why) => Err(why.to_string()),
                    None => Ok(super::json_value(&answer)),
                }
            }
        });
        host
    });
    app.ui.scene.borrow_mut().resize(520., 900.);
    app.frames(20);
    (app, calls)
}

fn rand_suffix() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

fn shows(app: &mut TestApp, words: &str) -> bool {
    app.texts().iter().any(|t| t.contains(words))
}

/// The list's keys go down it as it's drawn: this checkout's services, then
/// the shared databases, wherever the project's settings have them.
#[test]
fn the_services_keys_follow_the_list_as_drawn() {
    let (mut app, _) = mount("project-services", "view", |method, _| match method {
        "GetProjectTerminals" => json!({
            "config": {"services": [
                {"id":"db", "name":"postgres", "command":"podman", "setupPrerequisite": true},
                {"id":"web", "name":"web", "command":"dev"},
                {"id":"api", "name":"api", "command":"serve"},
            ]},
            "runs": [], "startups": []
        }),
        _ => json!([]),
    });
    let row = |name: &str| format!("#services-list >> role:tab \"{name}\"");
    assert!(app.wait_until(|a| a.find(&row("postgres")).is_some()), "{}", app.tree());
    app.frames(30);
    let (web, api, db) = (app.bounds(&row("web")).y, app.bounds(&row("api")).y, app.bounds(&row("postgres")).y);
    assert!(web < api && api < db, "drawn at {web}, {api}, {db}");
    app.click(&row("web"));
    for (key, name) in [("arrowdown", "api"), ("arrowdown", "postgres"), ("arrowup", "api"), ("home", "web"), ("end", "postgres")] {
        app.keys(key);
        app.frames(10);
        assert!(app.find(&format!("#service-output-toolbar >> \"{name}\"")).is_some(), "{key} didn't go to {name}: {}", app.tree());
    }
}

/// A service's log only watches: its bridge is asked for as one that passes
/// nothing typed on, and closing it asks nothing of the service.
#[test]
fn a_services_log_watches_and_closing_it_leaves_the_service() {
    let (mut app, calls) = mount("project-services", "log", |method, _| match method {
        "GetProjectTerminals" => json!({
            "config": {"services": [{"id":"web", "name":"Frontend", "command":"dev"}]},
            "runs": [{"serviceId":"web", "status":"running", "terminal":{"id":"t1"}}],
            "startups": []
        }),
        // (No terminal in a test: what it says instead stands in the log.)
        "ProjectServiceTerminal" => json!({ "refused": "No terminals here" }),
        _ => panic!("a log asked for {method}"),
    });
    assert!(app.wait_until(|a| shows(a, "Frontend · Running") && shows(a, "No terminals here")), "{}", app.tree());
    assert!(calls.borrow().iter().any(|(m, p)| m == "ProjectServiceTerminal" && p["serviceId"] == "web" && p["watch"] == true), "{:?}", calls.borrow());
    app.host.set_state("test.log.open", zgx_script::Value::Bool(false)).unwrap();
    app.frames(60);
    assert!(app.find("service-log").is_none(), "{}", app.tree());
    assert!(calls.borrow().iter().all(|(m, _)| m == "GetProjectTerminals" || m == "ProjectServiceTerminal"));
    assert_eq!(app.error(), None);
}

/// A log's tab in the shell dock beside its shells: named after its service,
/// closed without a question, the shells left as they are.
#[test]
fn a_services_log_is_a_tab_of_the_dock() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let items = vec![fork("linux-workbench"), fork("project-services")];
    let (mut app, _) = shell_with(items.clone(), world);
    app.host.async_action("plugin.project-services.workbench", |v: zgx_script::Value| {
        let answer = match super::value_json(&v)["method"].as_str() {
            Some("GetProjectTerminals") => json!({ "config": { "services": [{ "id": "web", "name": "Frontend", "command": "dev" }] }, "runs": [], "startups": [] }),
            _ => json!({}),
        };
        async move { Ok(super::json_value(&answer)) }
    });
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Shell terminal\"");
    app.frames(60);
    let (name, sessions) = app.host.states().iter().find(|(name, _)| name.ends_with("panel_sessions")).map(|(n, v)| (n.clone(), super::value_json(v))).unwrap();
    let mut sessions = sessions;
    let dock = sessions.as_object().unwrap().keys().find(|k| k.starts_with("dock:")).unwrap().clone();
    let tab = json!({ "id": "tab90", "kind": "plugin", "plugin": "project-services", "plugin_kind": "service-log", "title": "Frontend", "icon": "document",
        "data": { "key": "service:web", "service": "web" } });
    sessions[&dock]["tabs"].as_array_mut().unwrap().push(tab);
    sessions[&dock]["active"] = json!("tab90");
    app.host.set_state(&name, super::json_value(&sessions)).unwrap();
    app.frames(60);
    assert_eq!(app.error(), None);
    assert!(app.find("#fork-terminal-toolbar >> role:tab \"Frontend\"").is_some(), "{}", app.tree());
    // Its chat's project is told only now, as when the app starts with the log in front.
    assert!(app.find("service-log").is_none() && shows(&mut app, "No project open"), "{}", app.tree());
    publish(&app, &items);
    assert!(app.wait_until(|a| a.find("#dock-plugin >> #service-log").is_some() && shows(a, "Frontend · Stopped")), "{}", app.tree());
    // (A tab's cross stands in its icon's place under the pointer.)
    app.hover("#dock-tab-tab90");
    app.frames(30);
    app.click("#dock-tab-tab90 >> role:button \"Close tab\"");
    app.frames(60);
    assert!(app.find("#fork-terminal-toolbar >> role:tab \"Frontend\"").is_none(), "{}", app.tree());
    assert!(app.find("#fork-terminal-toolbar >> role:tab \"Terminal 1\"").is_some() && app.find("role:dialog").is_none(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

#[test]
fn service_rows_follow_the_checkout_after_the_creating_effect_ends() {
    let (mut app, calls) = mount("project-services", "services", |method, _| match method {
        "GetProjectTerminals" => json!({
            "config": {"services": [
                {"id":"web", "name":"Frontend", "command":"dev"},
                {"id":"api", "name":"Backend", "command":"serve"}
            ]},
            "runs": [
                {"serviceId":"web", "status":"running", "ports":[5173]},
                {"serviceId":"api", "status":"failed", "exitCode":3, "message":"Service exited with status 3. Check the terminal output.", "cause":"Build failed"}
            ],
            "startups": []
        }),
        // (One of this checkout's, a database, and another checkout's.)
        "ListActiveProjectServices" => json!([
            {"name":"Frontend","checkoutPath":"/work/atlas","shared":false,"run":{"serviceId":"web","status":"running","terminal":{"id":"t1"}}},
            {"name":"Postgres","checkoutPath":"/work/atlas","shared":true,"run":{"serviceId":"db","status":"running","terminal":{"id":"t2"}}},
            {"name":"Frontend","checkoutPath":"/trees/keen-falcon","shared":false,"run":{"serviceId":"web","status":"running","terminal":{"id":"t3"}}}
        ]),
        "StopActiveProjectService" => json!([]),
        "ProjectServiceUsage" => json!({"web":{"cpu":2.4,"memory":184000000}}),
        _ => panic!("unexpected service request: {method}"),
    });
    app.ui.scene.borrow_mut().resize(900., 650.);
    app.click("#open-services");
    assert!(app.wait_until(|a| shows(a, "2 services · 1 running · 1 failed")), "{}", app.tree());
    // Not all up: starting them is what's offered.
    assert!(app.find("role:button \"Start all\"").is_some() && app.find("role:button \"Stop all\"").is_none(), "{}", app.tree());
    assert!(app.wait_until(|a| a.texts().iter().any(|t| t == "Running") && shows(a, "Failed")), "{}", app.tree());
    assert!(app.find("role:button \"Stop\"").is_some(), "{}", app.tree());
    app.click("role:tab \"Backend\"");
    // (Why it failed is under its row from the start.)
    assert!(shows(&mut app, "exited 3 · Build failed"), "its own words, not the engine's: {}", app.tree());
    // Every row's port, CPU and memory, from one request.
    for words in ["Port", "CPU", "Memory", ":5173"] { assert!(shows(&mut app, words), "{words}: {}", app.tree()); }
    assert!(app.wait_until(|a| shows(a, "184 MB") && shows(a, "2%")), "{}", app.tree());
    assert!(app.find("role:button \"Actions for Backend\"").is_some());
    assert!(app.wait_until(|a| a.find("role:button \"Start\"").is_some()), "{}", app.tree());
    assert!(calls.borrow().iter().all(|(m, _)| ["GetProjectTerminals", "ListActiveProjectServices", "ProjectServiceUsage"].contains(&m.as_str())));
    assert_eq!(calls.borrow().iter().filter(|(m, _)| m == "ProjectServiceUsage").count(), 1, "one for all, five seconds apart");
    // What runs in the other checkouts is folded under them, and stops there.
    assert!(app.wait_until(|a| shows(a, "Other checkouts") && a.texts().iter().any(|t| t == "1 running")), "{}", app.tree());
    assert!(!shows(&mut app, "keen-falcon"));
    app.click("role:button \"Other checkouts\"");
    app.frames(30);
    app.click("role:button \"Stop Frontend in keen-falcon\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, p)| m == "StopActiveProjectService" && p["terminalId"] == "t3")), "{}", app.tree());
    assert_eq!(app.error(), None);
}

#[test]
fn running_services_show_checkouts_and_stop_only_the_selected_run() {
    let inventory=std::rc::Rc::new(std::cell::RefCell::new(json!([
        {"name":"Backend","checkoutPath":"/work/atlas/first","shared":false,
            "run":{"serviceId":"api","status":"running","terminal":{"id":"api-first"}}},
        {"name":"Backend","checkoutPath":"/work/atlas/second","shared":false,
            "run":{"serviceId":"api","status":"running","terminal":{"id":"api-second"}}},
        {"name":"Worker","checkoutPath":"/work/atlas/second","shared":false,
            "run":{"serviceId":"worker","status":"failed","exitCode":1,"cause":"REDIS_URL not set","terminal":{"id":"worker-second"}}},
        {"name":"Postgres","checkoutPath":"/work/atlas","shared":true,
            "run":{"serviceId":"db","status":"running","readiness":"ready","terminal":{"id":"db"}}}
    ])));
    let rows=inventory.clone();
    let (mut app,calls)=mount("project-services","running",move |method,params| {
        if method=="StopActiveProjectService" {
            rows.borrow_mut().as_array_mut().unwrap().retain(|r| r["run"]["terminal"]["id"]!=params["terminalId"]);
        }
        rows.borrow().clone()
    });
    assert!(app.wait_until(|a| shows(a,"3 running in 3 checkouts")),"{} {:?}",app.tree(),app.error());
    // One that failed is in its checkout's card with its reason, and isn't counted.
    assert!(app.wait_until(|a| shows(a,"exited 1 · REDIS_URL not set")),"{}",app.tree());
    assert_eq!(calls.borrow()[0].1["failed"],json!(true));
    assert!(shows(&mut app,"Shared databases"));
    assert!(shows(&mut app,"/work/atlas/first") && shows(&mut app,"/work/atlas/second"));
    app.frames(30);
    inventory.borrow_mut()[3]["run"]["readiness"]=json!("checking");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a,"Checking readiness")),"a retained row must update its live readiness: {}",app.tree());
    inventory.borrow_mut()[3]["run"]["readiness"]=json!("ready");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a,"Ready")),"{}",app.tree());
    app.click("role:button \"Stop Backend in first\"");
    assert!(app.wait_until(|a| shows(a,"2 running")),"{}",app.tree());
    assert_eq!(inventory.borrow().as_array().unwrap().len(),3);
    let stops:Vec<_>=calls.borrow().iter().filter(|(m,_)| m=="StopActiveProjectService").map(|(_,p)| p.clone()).collect();
    assert_eq!(stops,vec![json!({"terminalId":"api-first"})]);
    assert!(!calls.borrow().iter().any(|(m,_)| m=="ControlProjectTerminals"),"inventory must not activate a checkout");
    app.click("role:button \"Stop all\"");
    app.frames(30);
    assert!(shows(&mut app,"Stop all running services?"));
    assert_eq!(inventory.borrow().as_array().unwrap().len(),3,"bulk stop waits for confirmation");
    app.click("role:button \"Cancel\"");
    app.frames(30);
    assert_eq!(inventory.borrow().as_array().unwrap().len(),3);
    assert_eq!(app.error(),None);
}

fn sandbox_on() -> serde_json::Value {
    json!({
        "available": true,
        "sandbox": {
            "root": "/work/atlas", "config": "/work/atlas/.devcontainer/devcontainer.json",
            "hostPorts": [5432], "publishPorts": [], "readOnly": ["compose.yaml"],
            "shareGithub": true, "signCommits": false,
            "container": "zeron-sandbox-atlas", "state": "running", "imageBuilt": true,
        },
        "build": { "running": false, "log": "▸ Checking the devcontainer config\n▸ Building the image (devcontainer build)\n▸ Starting the container\n▸ Ready\n" },
        "suggestedConfig": null,
    })
}

#[test]
fn the_sandbox_tab_says_off_and_offers_to_set_it_up() {
    let (mut app, calls) = mount("project-sandbox", "view", |method, _| match method {
        "GetProjectSandbox" => json!({ "available": true, "sandbox": null, "build": { "running": false, "log": "" },
            "suggestedConfig": "/work/atlas/.devcontainer/devcontainer.json" }),
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "Set up")), "{}", app.tree());
    assert!(shows(&mut app, "Off"));
    assert!(shows(&mut app, "run on this machine"));
    // Project-wide: it asks with the project's context, nothing else.
    assert_eq!(calls.borrow()[0].0, "GetProjectSandbox");
    // Set up: the project's settings page, where its sandbox section is.
    app.click("role:button \"Set up\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "open")));
    let to = calls.borrow().iter().find(|(m, _)| m == "open").unwrap().1.clone();
    assert_eq!(to, json!({ "settings": "project:p1" }));
}

#[test]
fn the_sandbox_tab_shows_its_container_and_rebuilds_only_when_confirmed() {
    let (mut app, calls) = mount("project-sandbox", "view", |method, params| match method {
        "GetProjectSandbox" => sandbox_on(),
        "SetProjectSandbox" => {
            assert_eq!(params["enabled"], true);
            sandbox_on()
        }
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "zeron-sandbox-atlas")), "{}", app.tree());
    assert!(shows(&mut app, "Running"));
    assert!(shows(&mut app, "5432"), "the host ports it reaches");
    assert!(shows(&mut app, "Every port a server opens"), "no published ports: automatic");
    assert!(shows(&mut app, "compose.yaml"));
    // Rebuild stops what runs in it: it asks first.
    app.click("role:button \"Rebuild…\"");
    app.frames(30);
    assert!(shows(&mut app, "Rebuild the sandbox?"), "{}", app.tree());
    assert!(!calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox"));
    app.click("role:button \"Rebuild now\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox")), "{}", app.tree());
    let sent = calls.borrow().iter().find(|(m, _)| m == "SetProjectSandbox").unwrap().1.clone();
    // Built again with what it has: the same config, ports and files.
    assert_eq!(sent["config"], "/work/atlas/.devcontainer/devcontainer.json");
    assert_eq!(sent["hostPorts"], json!([5432]));
    assert_eq!(sent["readOnly"], json!(["compose.yaml"]));
    assert_eq!(sent["shareGithub"], true);
}

#[test]
fn the_sandbox_settings_refuse_a_relative_config_and_send_what_the_form_says() {
    let (mut app, calls) = mount("project-sandbox", "settings", |method, _| match method {
        "GetProjectSandbox" => json!({ "available": true, "sandbox": null, "build": { "running": false, "log": "" },
            "suggestedConfig": "/work/atlas/.devcontainer/devcontainer.json" }),
        "SetProjectSandbox" => sandbox_on(),
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "Turn on")), "{}", app.tree());
    assert!(shows(&mut app, "Off · agents run on this machine."));
    // Filled with the project's own devcontainer, as the engine suggests.
    assert!(shows(&mut app, "/work/atlas/.devcontainer/devcontainer.json"));
    app.fill("role:textbox \"Devcontainer config\"", "devcontainer.json");
    app.click("role:button \"Turn on\"");
    app.frames(5);
    assert!(shows(&mut app, "Devcontainer config: give its full path"), "{}", app.tree());
    assert!(!calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox"));
    app.fill("role:textbox \"Devcontainer config\"", "/work/atlas/.devcontainer/devcontainer.json");
    app.click("role:button \"Turn on\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox")));
    let sent = calls.borrow().iter().find(|(m, _)| m == "SetProjectSandbox").unwrap().1.clone();
    assert_eq!(sent["enabled"], true);
    assert_eq!(sent["config"], "/work/atlas/.devcontainer/devcontainer.json");
    assert_eq!(sent["hostPorts"], json!([]));
    assert_eq!(sent["publishPorts"], json!([]));
    assert_eq!(sent["shareGithub"], false);
}

#[test]
fn the_vm_settings_connect_the_ports_the_form_says() {
    let (mut app, calls) = mount("windows-vm", "settings", |method, _| match method {
        "GetProjectWindowsVm" => json!({ "available": true, "settings": null, "vm": null, "result": null }),
        "SetProjectWindowsVm" => json!({ "available": true, "settings": { "root": "/work/atlas", "toVm": [3000], "fromVm": [], "viewer": true, "startWith": [], "services": ["a"], "autoPorts": true },
            "vm": { "state": "stopped" }, "result": null }),
        "GetProjectTerminals" => json!({ "config": { "services": [{ "id": "w", "name": "web" }, { "id": "a", "name": "api" }] }, "runs": [], "startups": [] }),
        "ListActiveProjectServices" => json!([]),
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "Off · this project's agents have no Windows VM.")), "{}", app.tree());
    app.fill("role:textbox \"More ports into the VM\"", "3000, nope");
    app.click("role:button \"Connect\"");
    app.frames(5);
    assert!(shows(&mut app, "More ports into the VM: nope isn't a port or a range of ports"), "{}", app.tree());
    assert!(!calls.borrow().iter().any(|(m, _)| m == "SetProjectWindowsVm"));
    app.fill("role:textbox \"More ports into the VM\"", "3000");
    // Every service starts with Windows, until one is turned off.
    assert!(app.wait_until(|a| shows(a, "Start web with Windows")), "{}", app.tree());
    app.frames(30);
    app.click("role:switch \"Start web with Windows\"");
    app.click("role:button \"Connect\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SetProjectWindowsVm")));
    let sent = calls.borrow().iter().find(|(m, _)| m == "SetProjectWindowsVm").unwrap().1.clone();
    assert_eq!(sent["toVm"], json!([3000]));
    assert_eq!(sent["services"], json!(["a"]));
    assert_eq!(sent["autoPorts"], true);
}

/// Each plugin's records, from the shell's sessions (as the bridge's).
fn publish(app: &TestApp, items: &[Item]) {
    let sessions = app.host.shared("sessions", zgx_script::Value::Nil).signal().with_untracked(zgx_script::Value::clone);
    let sources = super::records::Sources { sessions: super::value_json(&sessions), ..Default::default() };
    for item in items {
        let value = super::records::records_with(&item.permissions(), &item.change(), &sources);
        app.host.shared(&format!("plugin.{}.records", item.id()), zgx_script::Value::Nil).set(super::json_value(&value));
    }
    app.frames(10);
}

/// Settings → Projects is Linux Workbench's: a project's row, its gear in
/// the sidebar and a plugin's `zeron.open { settings = "project:<id>" }`
/// open its page, where Sandbox, Windows VM and Project Services each put
/// their section, asked for that project.
#[test]
fn a_project_s_settings_page_holds_each_fork_plugin_s_section() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let items = vec![fork("linux-workbench"), fork("project-services"), fork("project-sandbox"), fork("windows-vm")];
    let (mut app, heard) = shell_with(items.clone(), world);
    publish(&app, &items);
    let asked: Calls = Calls::default();
    for id in ["project-services", "project-sandbox", "windows-vm"] {
        let asked = asked.clone();
        app.host.async_action(format!("plugin.{id}.workbench"), move |v: zgx_script::Value| {
            let v = super::value_json(&v);
            let method = v["method"].as_str().unwrap_or_default().to_string();
            asked.borrow_mut().push((method.clone(), v["project"].clone()));
            let answer = match method.as_str() {
                "GetProjectSandbox" => json!({ "available": true, "sandbox": null, "build": { "running": false, "log": "" }, "suggestedConfig": null }),
                "GetProjectWindowsVm" => json!({ "available": true, "settings": null, "vm": null, "result": null }),
                "GetWorktreeSettings" => json!({ "settings": { "branchPrefix": "zeron/" }, "databases": [], "worktrees": [] }),
                _ => json!({}),
            };
            async move { Ok(super::json_value(&answer)) }
        });
    }
    // A plugin's link (the sandbox tab's Set up): Atlas's page.
    app.host.shared("app.link", zgx_script::Value::Nil).set(super::json_value(&json!({ "seq": 1, "settings": "project:atlas" })));
    assert!(app.wait_until(|a| a.find("project-settings").is_some() && shows(a, "Worktrees and services")), "{}", app.tree());
    assert!(app.wait_until(|a| shows(a, "Shared databases") && shows(a, "Off · agents run on this machine.")), "{}", app.tree());
    for words in ["/work/atlas", "Sandbox", "Windows VM", "Devcontainer config", "More ports into the VM", "Project defaults"] {
        assert!(shows(&mut app, words), "{words}: {}", app.tree());
    }
    for method in ["GetProjectSandbox", "GetProjectWindowsVm", "GetWorktreeSettings"] {
        assert!(asked.borrow().iter().any(|(m, project)| m == method && project == "atlas"), "{method}: {:?}", asked.borrow());
    }
    // Back to the list; a row opens its own project's page (its tile still
    // only changes its icon).
    app.click("#project-settings-back");
    assert!(app.wait_until(|a| a.find("project-settings").is_none() && shows(a, "Borealis")), "{}", app.tree());
    // (The list fades back in: a node still at no opacity takes no click.)
    app.frames(30);
    app.click("role:button \"Change icon for Borealis\"");
    app.frames(30);
    assert!(app.find("project-settings").is_none(), "the tile opened the page: {}", app.tree());
    app.keys("Escape");
    app.frames(30);
    app.click("role:button \"Project settings: Borealis\"");
    assert!(app.wait_until(|a| a.find("project-settings").is_some() && shows(a, "/srv/borealis")), "{}", app.tree());
    assert_eq!(app.error(), None);
    let problems: Vec<_> = heard.borrow().iter().filter(|(key, _)| key.ends_with(".problem")).cloned().collect();
    assert!(problems.is_empty(), "{problems:?}");
}

/// A prompt on its way says what it waits for (Linux Workbench's turn
/// state: "Preparing worktree …: installing dependencies (npm ci)…"): the
/// transcript draws a turn state's words in the reply's place. (Upstream's
/// waiting line called its line-drawer before declaring it, and failed.)
#[test]
fn a_sending_prompt_says_what_it_waits_for() {
    let root = std::env::temp_dir().join(format!("zeron-fork-waiting-{}-{}", std::process::id(), rand_suffix()));
    std::fs::create_dir_all(&root).unwrap();
    // (`ds.setup` reads its themes beside the script, as the app's own does.)
    lend_themes(&root);
    let entry = root.join("app.luau");
    std::fs::write(
        &entry,
        r#"
require("@ds").setup()
local T = require("@ds/transcript")
local messages = ui.state("waiting.messages", { { id = "m1", role = "user", text = "hi", attachments = {}, waiting = "sending" } } :: any)
local Chat = ui.component(function(): Node
	return T.Transcript {
		messages = messages,
		turn_state = function(m: any, sending: boolean): any
			return if sending then { text = "Preparing worktree quiet-falcon: installing dependencies (npm ci)…", spinner = true } else nil
		end,
	}
end)
return ui.div { w_full = true, h_full = true, Chat {} }
"#,
    )
    .unwrap();
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let mut app = TestApp::new(move |runtime| super::lend_design_system(ScriptHost::new(runtime, entry.clone()), &ui_dir.join("app.luau")));
    app.ui.scene.borrow_mut().resize(700., 500.);
    app.frames(20);
    assert_eq!(app.error(), None, "{}", app.tree());
    assert!(app.wait_until(|a| shows(a, "installing dependencies (npm ci)")), "{}", app.tree());
    let _ = std::fs::remove_dir_all(root);
}

/// The fork's moving lists (plugins-fork/fork_motion.luau, Source
/// control's files among them): a row whose item changes under its key
/// (a file staged: same path, another group) shows it as it is now, though
/// a moving `ui.each` builds a row once; a row that goes fades out before
/// it's gone.
#[test]
fn a_moving_list_row_follows_its_item_and_fades_out() {
    let root = std::env::temp_dir().join(format!("zeron-fork-motion-{}-{}", std::process::id(), rand_suffix()));
    std::fs::create_dir_all(&root).unwrap();
    std::fs::copy(dir().join("fork_motion.luau"), root.join("fork_motion.luau")).unwrap();
    let entry = root.join("app.luau");
    std::fs::write(
        &entry,
        r#"
local fm = require("./fork_motion")
local rows = ui.state("rows", { { id = "notes.txt", group = "Changes" }, { id = "README.md", group = "Changes" } } :: any)
local View = ui.component(function(): Node
	return ui.column {
		w = 300,
		h = 200,
		ui.button { label = "Stage notes", on_click = function() rows:set({ { id = "notes.txt", group = "Staged" }, { id = "README.md", group = "Changes" } }) end },
		ui.button { label = "Discard readme", on_click = function() rows:set({ { id = "notes.txt", group = "Staged" } }) end },
		fm.each(rows, function(r: any): string return r.id end, function(r: any): Node
			return ui.text { `{r.id} in {r.group}` }
		end, { w_full = true }),
	}
end)
return View {}
"#,
    )
    .unwrap();
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let mut app = TestApp::new(move |runtime| super::lend_design_system(ScriptHost::new(runtime, entry.clone()), &ui_dir.join("app.luau")));
    app.frames(5);
    assert_eq!(app.error(), None, "{}", app.tree());
    assert!(shows(&mut app, "notes.txt in Changes"), "{}", app.tree());
    app.click("role:button \"Stage notes\"");
    app.frames(30);
    assert!(shows(&mut app, "notes.txt in Staged") && !shows(&mut app, "notes.txt in Changes"), "{}", app.tree());
    app.click("role:button \"Discard readme\"");
    app.frames(2);
    assert!(shows(&mut app, "README.md in Changes"), "it went at once, no fade: {}", app.tree());
    app.frames(40);
    assert!(!shows(&mut app, "README.md in Changes"), "{}", app.tree());
    assert_eq!(app.error(), None, "{}", app.tree());
    let _ = std::fs::remove_dir_all(root);
}

/// Zeron Git's diff never wraps: a line longer than its room scrolls
/// sideways (a trackpad's swipe or Shift and the wheel), the line numbers
/// staying put, as far as the line's end and no further.
#[test]
fn a_long_diff_line_scrolls_sideways_to_its_end() {
    let root = std::env::temp_dir().join(format!("zeron-fork-sideways-{}-{}", std::process::id(), rand_suffix()));
    let ui_copy = root.join("ui");
    std::fs::create_dir_all(&ui_copy).unwrap();
    for name in ["git_changes.luau", "git.luau"] {
        std::fs::copy(dir().join("zeron-git/ui").join(name), ui_copy.join(name)).unwrap();
    }
    lend_themes(&root);
    let entry = root.join("app.luau");
    std::fs::write(
        &entry,
        r#"
require("@ds").setup()
local Changes = require("./ui/git_changes")
local git = require("./ui/git")
local patch = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,1 +1,1 @@\n-short\n+begin_" .. string.rep("very_long_identifier_", 30) .. "_end\n"
local lines, cut = git.parse(patch, 3)
assert(#lines == 3 and not cut)
local partial, more = git.parse(patch, 2)
assert(#partial == 2 and more)
local request = git.paint_request("x", {oldText = "before", newText = "after"}, lines)
assert(request.oldLines[1] == 1 and request.newLines[1] == 1 and request.pairs[1][2] == 1)
local conflict = git.parse("@@@ -3,1 -4,1 +5,1 @@@\n -other parent\n++added", 3)
assert(#conflict == 2 and conflict[2].new == 5 and conflict[2].text == "added")
local View = ui.component(function(): Node
	return Changes.list { id = "t", bare = true, columns = 1, files = { Changes.file("a.ts", "modified", 1, 1) }, lines = function() return lines end }
end)
return ui.div { w = 520, h = 300, View {} }
"#,
    )
    .unwrap();
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let mut app = TestApp::new(move |runtime| super::lend_design_system(ScriptHost::new(runtime, entry.clone()), &ui_dir.join("app.luau")));
    app.ui.scene.borrow_mut().resize(520., 300.);
    app.frames(30);
    assert_eq!(app.error(), None, "{}", app.tree());
    let x_of = |app: &mut TestApp, target: &str| {
        let node = app.target(target).unwrap_or_else(|e| panic!("{e}: {}", app.tree()));
        app.ui.scene.borrow().bounds(node).x
    };
    let long = "#t >> .diff-line >> role:text ~\"begin_very\"";
    // (The added line's sign, in the gutter before its text.)
    let number = "#t >> .diff-line >> role:text \"+\"";
    let (text_at, number_at) = (x_of(&mut app, long), x_of(&mut app, number));
    let list = app.target("t").unwrap();
    zgx_script::driver::wheel(&mut app.ui, list, 400., 0., None);
    app.frames(10);
    let moved = x_of(&mut app, long);
    assert!(moved < text_at - 300., "the code didn't scroll sideways: {text_at} → {moved}");
    assert_eq!(x_of(&mut app, number), number_at, "the line numbers moved with it");
    // (Far past its end: it stops where the line's end is in view.)
    for _ in 0..20 {
        zgx_script::driver::wheel(&mut app.ui, list, 2000., 0., None);
    }
    app.frames(10);
    let end = x_of(&mut app, long);
    let node = app.target(long).unwrap();
    let width = app.ui.scene.borrow().bounds(node).width;
    assert!(end + width <= 521. && end + width > 300., "it scrolled past the line's end: x {end}, width {width}");
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn workbench_search_marks_old_and_partial_counts_until_the_current_reply() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let indexing = std::cell::Cell::new(true);
    app.host.async_action("files.search_content", move |v: zgx_script::Value| {
        let query = super::value_json(&v)["query"].as_str().unwrap().to_string();
        let partial = query == "new" && indexing.replace(false);
        async move {
            if query == "bad(" {
                return Err("bad params: Invalid regular expression".into());
            }
            Ok(super::json_value(&json!({
                "matches": [{"path":"a.txt","line":1,"column":1,"text":query,"ranges":[{"from":0,"to":3}]}],
                "indexing": partial, "truncated": query == "cut"
            })))
        }
    });
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Find in Files\"");
    app.frames(240);
    let field = "#fork-code-search >> role:textbox \"Search code\"";
    let count = "1 matching line in 1 file";
    app.fill(field, "old");
    assert!(app.wait_until(|a| shows(a, count)));
    app.fill(field, "new");
    assert!(shows(&mut app, &format!("Updating… · {count}")), "{}", app.tree());
    assert!(app.find("role:button \"a.txt:1 old\"").is_some());
    assert!(app.wait_until(|a| shows(a, &format!("Partial results · {count}"))));
    assert!(app.wait_until(|a| a.texts().iter().any(|t| t == count)));
    assert!(app.find("role:button \"a.txt:1 new\"").is_some());
    app.fill(field, "bad(");
    assert!(app.wait_until(|a| shows(a, &format!("Previous results · {count}"))));
    app.fill(field, "cut");
    assert!(app.wait_until(|a| shows(a, &format!("Partial results · {count}"))));
    assert_eq!(app.error(), None);
}

/// Find in Files is the Explorer's Code view, as the desktop app's: the
/// rail's search opens it in the tree's place, a query lists its matching
/// lines under their files (what it found said over them), the files fold
/// and unfold, and Files brings the tree back.
#[test]
fn find_in_files_is_the_explorer_s_code_view() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let asked: Calls = Calls::default();
    {
        let asked = asked.clone();
        app.host.async_action("files.search_content", move |v: zgx_script::Value| {
            let v = super::value_json(&v);
            asked.borrow_mut().push(("search".into(), v.clone()));
            let answer = json!({ "matches": [
                { "path": "src/app.ts", "line": 3, "column": 7, "text": "const needle = 1;", "ranges": [{ "from": 6, "to": 12 }] },
                { "path": "src/app.ts", "line": 9, "column": 1, "text": "needle();", "ranges": [{ "from": 0, "to": 6 }] },
                { "path": "src/app.ts", "line": 12, "column": 41, "text": "        élan(before_the_match_by_a_long_way, needle);", "ranges": [{ "from": 46, "to": 52 }] },
            ], "truncated": false, "indexing": false });
            let answer = if v["query"] == "nothing" { json!({ "matches": [], "truncated": false, "indexing": false }) } else { answer };
            async move { Ok(super::json_value(&answer)) }
        });
    }
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    // (The mark's artwork is called something else; the app is Zeron.)
    assert!(app.find("#fork-activity >> role:img \"Zeron\"").is_some(), "{}", app.tree());
    app.click("#fork-activity >> role:button \"Find in Files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_some()), "{}", app.tree());
    // (The panel slides in: settled before it's used.)
    app.frames(240);
    app.type_text("#fork-code-search >> role:textbox \"Search code\"", "needle");
    assert!(app.wait_until(|a| shows(a, "3 matching lines in 1 file")), "{}", app.tree());
    // A line starts near its match, not at the indentation before it: the
    // narrow Explorer showed no match at all.
    app.target("#fork-code-search >> role:text ~\"by_a_long_way, needle\"").unwrap_or_else(|e| panic!("{e}: {}", app.tree()));
    let said = app.tree();
    assert!(said.contains("…") && !said.contains("\"        élan"), "{said}");
    assert!(shows(&mut app, "const needle = 1;") || shows(&mut app, "needle"), "{}", app.tree());
    let sent = asked.borrow().last().unwrap().1.clone();
    assert_eq!(sent["query"], "needle");
    assert_eq!(sent["options"]["matchCase"], false);
    // The file folds its lines away, and back. (Its rows fade in first: a
    // node still at no opacity takes no click.)
    app.frames(30);
    app.click("#fork-code-search >> .code-search-file");
    // (Its lines fade out as the rows after them close up.)
    app.frames(30);
    assert!(app.find("#fork-code-search >> role:button \"src/app.ts:3 const needle = 1;\"").is_none(), "{}", app.tree());
    // (Past a double click's time: another click.)
    app.frames(60);
    app.click("#fork-code-search >> .code-search-file");
    app.frames(30);
    assert!(app.find("#fork-code-search >> role:button \"src/app.ts:3 const needle = 1;\"").is_some(), "{}", app.tree());
    // Aa asks again with the case matched.
    app.click("#fork-code-search >> role:checkbox \"Match case\"");
    assert!(app.wait_until(|_| asked.borrow().last().unwrap().1["options"]["matchCase"] == true));
    // Nothing found is said in words.
    app.fill("#fork-code-search >> role:textbox \"Search code\"", "nothing");
    assert!(app.wait_until(|a| shows(a, "No results for “nothing”")), "{}", app.tree());
    // Files: the tree again, the filter and tools in the band over it.
    app.click("#fork-code-search >> role:radio \"Files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_none()), "{}", app.tree());
    assert!(app.wait_until(|a| a.find("#files-pane >> role:textbox \"Filter files\"").is_some()), "{}", app.tree());
    app.frames(30);
    // Refresh lists the folder again (Workspace.resync): a file added since
    // shows. (The shell fixture answers the listing in Luau.)
    app.click("#fork-files-directory >> role:button \"Folder actions\"");
    app.frames(30);
    app.click("role:button \"Refresh files\"");
    app.frames(30);
    assert_eq!(app.error(), None);
    assert!(app.find("#file-tree >> role:treeitem \"README.md\"").is_some(), "{}", app.tree());
}

#[test]
fn workbench_search_reveals_hits_in_the_dirty_editor() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(2200., 800.);
    let text = "sample line\n".repeat(200);
    app.host.shared("fixture.file", zgx_script::Value::Nil).set(zgx_script::Value::from(text.as_str()));
    app.host.async_action("files.search_content", |_: zgx_script::Value| async {
        Ok(super::json_value(&json!({ "matches": [
            {"path":"README.md", "line":180, "column":8, "text":"sample line", "ranges":[{"from":7,"to":11}]}
        ] })))
    });
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(240);
    app.click("#file-tree >> role:treeitem \"README.md\"");
    app.frames(60);
    app.click("role:radio \"Source\"");
    app.frames(60);
    let go_to_start = |app: &mut TestApp| {
        // Position the caret by file line, independent of the virtual editor window.
        app.click("role:button \"Go to line\"");
        app.frames(30);
        app.fill("role:textbox \"Line\"", "20:1");
        app.keys("Enter");
        app.frames(30);
        assert_eq!(app.text("role:button \"Go to line\""), "Ln 20, Col 1");
    };
    go_to_start(&mut app);
    app.ui.dispatch(zgx::input::InputEvent::Text("unsaved".into()));
    app.frames(60);
    assert!(app.find("role:img \"Unsaved changes\"").is_some(), "{}", app.tree());
    for enter in [false, true] {
        go_to_start(&mut app);
        app.click("#fork-activity >> role:button \"Find in Files\"");
        app.frames(60);
        app.fill("#fork-code-search >> role:textbox \"Search code\"", "line");
        let hit = "#fork-code-search >> role:button \"README.md:180 sample line\"";
        assert!(app.wait_until(|a| a.find(hit).is_some()), "{}", app.tree());
        app.frames(30);
        if enter {
            app.keys("Enter");
        } else {
            app.click(hit);
        }
        app.frames(60);
        assert_eq!(app.text("role:button \"Go to line\""), "Ln 180, Col 8", "enter={enter}");
        let (_, drafts) = app.host.states().into_iter().find(|(k, _)| k.ends_with("files_drafts")).unwrap();
        let draft = super::value_json(&drafts);
        assert!(draft["mac:/work/atlas"]["README.md"]["text"].as_str().is_some_and(|text| text.contains("unsaved")), "enter={enter}, drafts={draft}");
        assert_eq!(app.error(), None);
    }
}

/// A file picked in the Explorer's tree opens in a tab of its own, or goes to
/// the tab that has it. The tree's own tab is the tree, across the whole pane;
/// a file's tab is the file, across the whole pane, its tree hidden until the
/// toggle asks for it, however wide the panel. Asked for, not incidental
/// (43de5bc39, 8dd76f26a), and lost once in a rewrite (5af699095) whose test
/// was changed to match (bbd4d047e): don't make this one expect one tab, or
/// the tree beside the file.
#[test]
fn a_file_picked_in_the_explorer_opens_in_its_own_tab() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    // (Room for the tree beside a file: the file has it all the same.)
    app.ui.scene.borrow_mut().resize(2400., 900.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    let tabs = zgx_script::driver::parse(".file-tab").unwrap();
    let count = |app: &mut TestApp| {
        app.ui.prepare_frame();
        zgx_script::driver::find_all(&app.ui, &app.handle, &tabs).unwrap().len()
    };
    // Twice: the second goes to the tab the first opened.
    for _ in 0..2 {
        app.click("#fork-activity >> role:button \"Explorer\"");
        // (The panel slides in: settled before it's used.)
        app.frames(240);
        assert!(app.shown("file-tree"), "the tree's tab is gone: {}", app.tree());
        let (tree, pane) = (app.bounds("file-tree"), app.bounds("files-pane"));
        assert!(pane.width > 700., "no room for both: {pane:?}");
        assert!((tree.width - pane.width).abs() < 2., "the tree's tab isn't the tree across the pane: {tree:?} in {pane:?}");
        assert!(app.find("#files-pane >> role:button \"Toggle file tree\"").is_none(), "a toggle with nothing to toggle: {}", app.tree());
        app.click("#file-tree >> role:treeitem \"README.md\"");
        app.frames(60);
        assert_eq!(app.error(), None);
        assert_eq!(count(&mut app), 2, "the tree's tab, and the file's: {}", app.tree());
        assert!(app.find("role:tab \"README.md\"").is_some() && app.find("role:tab \"Files\"").is_some(), "{}", app.tree());
        // The file has the pane; the toggle brings the tree beside it.
        assert!(app.shown("file-viewer-head") && !app.shown("file-tree"), "{}", app.tree());
    }
    app.click("#files-pane >> role:button \"Toggle file tree\"");
    app.frames(60);
    assert!(app.shown("file-tree") && app.shown("file-viewer-head"), "{}", app.tree());
    app.click("#files-pane >> role:button \"Toggle file tree\"");
    app.frames(60);
    assert!(!app.shown("file-tree"), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// The panel's Files tab saved with a file, as 2.0's first builds left it (a
/// file took the tree's place): it is the tree's again, and the file picked
/// there opens in its own tab.
#[test]
fn a_files_tab_saved_with_a_file_is_the_tree_s_again() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(240);
    let (name, mut panels) = app
        .host
        .states()
        .iter()
        .map(|(n, v)| (n.clone(), super::value_json(v)))
        .find(|(_, v)| v.as_object().is_some_and(|m| m.values().any(|s| s["tabs"][0]["kind"] == "files")))
        .expect("the panel's tabs");
    for panel in panels.as_object_mut().unwrap().values_mut() {
        if panel["tabs"][0]["kind"] == "files" {
            panel["tabs"][0]["file"] = json!("README.md");
        }
    }
    app.host.set_state(&name, super::json_value(&panels)).unwrap();
    app.frames(60);
    assert!(app.find("role:tab \"Files\"").is_some(), "{}", app.tree());
    assert!(app.find("role:tab \"README.md\"").is_none(), "{}", app.tree());
    app.click("#file-tree >> role:treeitem \"README.md\"");
    app.frames(60);
    assert!(app.find("role:tab \"Files\"").is_some() && app.find("role:tab \"README.md\"").is_some(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

#[test]
fn workbench_focuses_the_unsaved_editor_in_its_original_chat() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(2200., 800.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(240);
    app.click("#file-tree >> role:treeitem \"README.md\"");
    app.frames(60);
    app.click("role:radio \"Source\"");
    app.frames(60);
    let editor = "role:textbox \"README.md\"";
    app.type_text(editor, "unsaved");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(30);
    app.click("#shell-sidebar >> role:button \"Write the docs\"");
    app.frames(60);
    assert!(app.host.run_command("shell.settings"));
    app.frames(60);
    assert!(app.shown("shell-settings"));
    let editors = app.host.shared("files.unsaved_editors", zgx_script::Value::Nil);
    let files = editors.signal().with_untracked(super::value_json);
    assert_eq!(files.as_array().unwrap().len(), 1);
    let file = &files[0];
    assert_eq!(file["device"], "mac");
    assert_eq!(file["root"], "/work/atlas");
    assert_eq!(file["path"], "README.md");
    assert_eq!(file["chat"], "a1");
    app.host.shared("files.focus_editor", zgx_script::Value::Nil).set(super::json_value(&file["tab"]));
    app.frames(60);
    assert!(app.shown(editor) && !app.shown("shell-settings"), "{}", app.tree());
    assert!(editors.signal().with_untracked(super::value_json)[0]["tab"] == file["tab"]);
    let (_, drafts) = app.host.states().into_iter().find(|(k, _)| k.ends_with("files_drafts")).unwrap();
    let draft = super::value_json(&drafts);
    assert!(draft["mac:/work/atlas"]["README.md"]["text"].as_str().unwrap().contains("unsaved"));
    assert_eq!(app.error(), None);
}

/// What goes wrong with a file is said from a bar beside the files, which
/// stay where they are (plugins-fork/README.md, Problems; 3fe05fe90): from the
/// directory's row, or from the file's own bar while the tree is hidden.
#[test]
fn an_explorer_problem_takes_no_room_from_the_files() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(240);
    let slots: Vec<String> = app.host.states().iter().map(|(n, _)| n.clone()).filter(|n| n.contains("slot") && n.ends_with(".problem")).collect();
    assert!(!slots.is_empty(), "no workspace says its problems");
    let say = |app: &mut TestApp, problem: serde_json::Value| {
        for slot in &slots {
            app.host.set_state(slot, super::json_value(&problem)).unwrap();
        }
        app.frames(60);
    };
    let problem = json!({ "what": "files.workspace.not_saved", "name": "README.md", "why": "No space left on device" });
    let (tree, pane) = (app.bounds("file-tree"), app.bounds("files-pane"));
    say(&mut app, problem.clone());
    assert_eq!(app.error(), None);
    assert!(app.shown("files-problem"), "{}", app.tree());
    assert_eq!((app.bounds("file-tree"), app.bounds("files-pane")), (tree, pane), "the problem moved the files");
    say(&mut app, json!(null));
    // A file with the pane to itself: the tree, and its row, are hidden.
    app.click("#file-tree >> role:treeitem \"README.md\"");
    app.frames(240);
    assert!(!app.shown("file-tree"), "{}", app.tree());
    let viewer = app.bounds("file-viewer-head");
    say(&mut app, problem);
    assert_eq!(app.bounds("file-viewer-head"), viewer, "the problem moved the file");
    if app.find("role:button \"Dismiss\"").is_none() {
        app.click("#file-problem");
        app.frames(30);
    }
    assert!(shows(&mut app, "No space left on device"), "{}", app.tree());
    app.click("role:button \"Dismiss\"");
    app.frames(60);
    assert!(app.find("file-problem").is_none(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// Replace all acts on what the search in the field found, never on an
/// earlier one's matches while a new one runs or its pattern fails; a match
/// skipped stays skipped as the same search answers again.
#[test]
fn replace_all_never_acts_on_an_earlier_search() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let searches = Calls::default();
    let file = app.host.shared("fixture.file", zgx_script::Value::Nil);
    file.set(zgx_script::Value::from("foo one\nfoo two\nfoo three"));
    let file = file.signal();
    let text = move || super::value_json(&file.with_untracked(zgx_script::Value::clone)).as_str().unwrap().to_string();
    {
        let (searches, text) = (searches.clone(), text.clone());
        app.host.async_action("files.search_content", move |v: zgx_script::Value| {
            let v = super::value_json(&v);
            searches.borrow_mut().push(("search".into(), v.clone()));
            let query = v["query"].as_str().unwrap_or("").to_string();
            let matches: Vec<_> = text()
                .lines()
                .enumerate()
                .filter_map(|(i, l)| {
                    l.find(&query)
                        .map(|at| json!({ "path": "a.txt", "line": i + 1, "column": at + 1, "text": l, "ranges": [{ "from": at, "to": at + query.len() }] }))
                })
                .collect();
            async move {
                if query == "foo(" {
                    return Err("bad params: Invalid regular expression".into());
                }
                Ok(super::json_value(&json!({ "matches": matches, "truncated": false, "indexing": false })))
            }
        });
    }
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Find in Files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_some()), "{}", app.tree());
    app.frames(240);
    let field = "#fork-code-search >> role:textbox \"Search code\"";
    app.fill(field, "foo");
    assert!(app.wait_until(|a| shows(a, "3 matching lines in 1 file")), "{}", app.tree());
    app.click("#fork-code-search >> role:button \"Replace\"");
    app.frames(30);
    app.fill("#fork-code-search >> role:textbox \"Replace with\"", "bar");
    app.frames(30);
    // Another query, and at once the key.
    app.fill(field, "foobar");
    app.keys("ctrl+alt+Enter");
    app.frames(60);
    assert_eq!(text(), "foo one\nfoo two\nfoo three", "replaced an earlier search's matches");
    // One that fails: its matches before stay listed, and stay as they are.
    app.fill(field, "foo");
    assert!(app.wait_until(|a| shows(a, "3 matching lines in 1 file")), "{}", app.tree());
    app.frames(60);
    // Enter too: it waits for what these words find, which is nothing.
    app.fill(field, "foobar");
    app.keys("Enter");
    app.frames(60);
    assert!(app.find("role:tab \"a.txt\"").is_none(), "opened an earlier search's match: {}", app.tree());
    app.fill(field, "foo");
    assert!(app.wait_until(|a| shows(a, "3 matching lines in 1 file")), "{}", app.tree());
    app.frames(60);
    app.fill(field, "foo(");
    assert!(app.wait_until(|a| a.find("fork-code-search-error").is_some()), "{}", app.tree());
    app.keys("ctrl+alt+Enter");
    app.frames(60);
    assert_eq!(text(), "foo one\nfoo two\nfoo three");
    // The first line skipped, another replaced and the search asked again:
    // Replace all still leaves the first.
    let asked = searches.borrow().len();
    app.fill(field, "foo");
    // (The lines from before are listed until it answers.)
    assert!(app.wait_until(|_| searches.borrow().len() > asked), "{}", app.tree());
    app.frames(30);
    app.hover("#fork-code-search >> role:button \"a.txt:1 foo one\"");
    app.frames(30);
    app.click("#fork-code-search >> role:button \"Skip\"");
    assert!(app.wait_until(|a| shows(a, "2 matching lines in 1 file")), "{}", app.tree());
    app.frames(30);
    let asked = searches.borrow().len();
    app.hover("#fork-code-search >> role:button \"a.txt:2 foo two\"");
    app.frames(30);
    app.click("#fork-code-search >> role:button \"Replace this\"");
    assert!(app.wait_until(|_| text() == "foo one\nbar two\nfoo three" && searches.borrow().len() > asked), "{}", app.tree());
    app.frames(60);
    assert!(shows(&mut app, "1 matching line in 1 file"), "a skipped match came back: {}", app.tree());
    app.click(field);
    app.keys("ctrl+alt+Enter");
    assert!(app.wait_until(|_| text() == "foo one\nbar two\nbar three"), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// The panel is up to 840 wide while the Explorer is in front, the page
/// keeping 480, and is what it was without it: the Explorer's room is never
/// kept as the person's width, however often it comes and goes.
#[test]
fn the_panel_widens_for_the_explorer_and_goes_back() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1700., 900.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(120);
    let wide = app.bounds("#shell-files").width;
    let page = app.bounds("#fork-conversation-column").width;
    assert!(wide <= 840.5 && page >= 479.5, "the panel is {wide}, the page {page}");
    let new_tab = |app: &mut TestApp| {
        app.click("#panel-head >> role:button \"New tab\"");
        app.frames(120);
        app.bounds("#shell-files").width
    };
    let own = new_tab(&mut app);
    assert!(own < wide - 40., "no wider for the Explorer: {own} → {wide}");
    for round in 0..3 {
        app.click("#panel-head >> role:tab \"Files\"");
        app.frames(120);
        assert!((app.bounds("#shell-files").width - wide).abs() < 1., "round {round}: {}", app.bounds("#shell-files").width);
        let back = new_tab(&mut app);
        assert!((back - own).abs() < 1., "round {round}: it added up, {own} → {back}");
    }
    app.click("#panel-head >> role:tab \"Files\"");
    app.frames(120);
    // Back from settings it stands as it was left, not opened again: the
    // composer slid out from over it.
    let composer = app.bounds("#chat-composer").x;
    assert!(app.host.run_command("shell.settings"));
    app.frames(60);
    assert!(app.find("shell-settings").is_some(), "{}", app.tree());
    app.keys("Escape");
    app.frames(2);
    assert!((app.bounds("#chat-composer").x - composer).abs() < 1., "the composer is at {}, not {composer}", app.bounds("#chat-composer").x);
    assert_eq!(app.error(), None);
}

#[test]
fn workbench_remembers_terminal_maximisation_per_chat() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1500., 900.);
    let visit = |app: &mut TestApp, name: &str| {
        app.click(&format!("#shell-sidebar >> role:button \"{name}\""));
        app.frames(60);
    };
    let shell = |app: &mut TestApp| {
        app.click("#fork-activity >> role:button \"Shell terminal\"");
        app.frames(60);
    };
    let height = |app: &mut TestApp| app.bounds("#fork-terminal-container").height;
    visit(&mut app, "Write the docs");
    shell(&mut app);
    let normal = height(&mut app);
    visit(&mut app, "Fix the build");
    shell(&mut app);
    app.click("#fork-terminal-toolbar >> role:button \"Maximise terminals\"");
    app.frames(60);
    let full = height(&mut app);
    assert!(full > normal);
    visit(&mut app, "Write the docs");
    assert_eq!(height(&mut app), normal);
    visit(&mut app, "Fix the build");
    assert_eq!(height(&mut app), full);
    shell(&mut app);
    shell(&mut app);
    assert_eq!(height(&mut app), full);
    app.click("#fork-terminal-edge");
    app.keys("ArrowDown");
    app.frames(60);
    assert!(height(&mut app) < full);
    assert!(app.find("role:button \"Maximise terminals\"").is_some());
    assert_eq!(app.error(), None);
}

/// The tools rail says which tool is in front, and the shell dock which
/// terminal: one of its tabs selected, moved by click and by arrow, its
/// height by its edge's keys.
#[test]
fn the_rail_and_the_shell_dock_say_what_is_in_front() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    let selected = |app: &mut TestApp, name: &str| {
        let node = app.target(name).unwrap_or_else(|e| panic!("{e}: {}", app.tree()));
        let semantics = app.ui.semantics.borrow();
        let said = semantics.get(node).unwrap();
        said.selected.or(said.pressed) == Some(true)
    };
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Find in Files\"");
    app.frames(60);
    assert!(selected(&mut app, "#fork-activity >> role:button \"Find in Files\"") && !selected(&mut app, "#fork-activity >> role:button \"Explorer\""), "{}", app.tree());
    // Explorer is the tree, from the search too.
    app.click("#fork-activity >> role:button \"Explorer\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_none()), "{}", app.tree());
    assert!(selected(&mut app, "#fork-activity >> role:button \"Explorer\"") && !selected(&mut app, "#fork-activity >> role:button \"Find in Files\""), "{}", app.tree());

    app.click("#fork-activity >> role:button \"Shell terminal\"");
    app.frames(60);
    assert!(selected(&mut app, "#fork-activity >> role:button \"Shell terminal\""), "{}", app.tree());
    app.click("#fork-terminal-toolbar >> role:button \"New terminal\"");
    app.frames(60);
    assert!(selected(&mut app, "#fork-terminal-toolbar >> role:tab \"Terminal 2\"") && !selected(&mut app, "#fork-terminal-toolbar >> role:tab \"Terminal 1\""), "{}", app.tree());
    app.click("#fork-terminal-toolbar >> role:tab \"Terminal 1\"");
    app.frames(30);
    assert!(selected(&mut app, "#fork-terminal-toolbar >> role:tab \"Terminal 1\""), "{}", app.tree());
    app.keys("ArrowRight");
    app.frames(30);
    assert!(selected(&mut app, "#fork-terminal-toolbar >> role:tab \"Terminal 2\""), "{}", app.tree());

    let height = |app: &mut TestApp| {
        let node = app.target("fork-terminal-container").unwrap();
        app.ui.scene.borrow().bounds(node).height
    };
    let before = height(&mut app);
    app.click("#fork-terminal-edge");
    app.keys("ArrowUp");
    app.frames(5);
    assert_eq!(height(&mut app), before + 16., "{}", app.tree());
    app.click("#fork-terminal-toolbar >> role:button \"Hide terminals\"");
    app.frames(60);
    assert!(app.find("fork-terminal-dock").is_none(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// The frame: the rail, the panel, the page at its right and the chat list,
/// with the window's controls over the list. No bar and no header over a chat:
/// the page and the panel start at the window's edge.
#[test]
fn the_frame_puts_the_page_between_the_panel_and_the_chats() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1500., 900.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(90);
    let (rail, bar) = (app.bounds("#fork-activity"), app.bounds("#titlebar"));
    let (page, panel, list) = (app.bounds("#fork-conversation-column"), app.bounds("#shell-files"), app.bounds("#shell-sidebar"));
    assert_eq!((rail.x, rail.width, bar.height, bar.x + bar.width), (0., 44., 36., 1500.), "{}", app.tree());
    assert!((panel.x - 44.).abs() <= 1. && (panel.x + panel.width - page.x).abs() <= 1. && list.x >= page.x + page.width - 1., "page {page:?}, panel {panel:?}, list {list:?}");
    assert!(page.width >= 300. && panel.width >= 360. && page.y < 12. && panel.y == page.y, "page {page:?}, panel {panel:?}");
    assert!(bar.x >= list.x - 8., "the controls reach over the page: {bar:?}, list {list:?}");
    assert!(app.find("session-header").is_none(), "{}", app.tree());
    // Its menu has the chat's actions and the page's own.
    app.click("#page-more");
    app.frames(30);
    for item in ["Rename…", "New side chat", "Fork chat", "Toggle panel", "Toggle terminal", "Archive"] {
        assert!(app.find(&format!("role:menuitem \"{item}\"")).is_some(), "{item}: {}", app.tree());
    }
    app.keys("Escape");
    app.frames(30);
    // Without the list they have a bar of their own, over the page.
    app.click("#titlebar-list");
    app.frames(90);
    let (page, bar) = (app.bounds("#fork-conversation-column"), app.bounds("#titlebar"));
    assert!(page.y >= bar.height, "the bar covers the page: {page:?}, {bar:?}");
    assert_eq!(app.error(), None);
}

/// A chat with side chats or subagents has its details a press away: a button
/// in the title bar counting those at work, and the page menu's entry.
#[test]
fn a_chat_with_side_chats_has_its_session_details() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1500., 900.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    assert!(app.find("#titlebar-session-details").is_none(), "{}", app.tree());
    let sessions = app.host.shared("sessions", super::json_value(&json!({})));
    let mut now = super::value_json(&sessions.signal().with_untracked(Clone::clone));
    now["children"] = json!({ "a1": [{ "id": "s1", "parent": "a1", "title": "Read the log", "device": "mac", "updated": 1, "created": 1 }] });
    now["chats"].as_array_mut().unwrap().iter_mut().find(|c| c["id"] == "a1").unwrap()["working_side_chats"] = json!(1);
    sessions.set(super::json_value(&now));
    app.frames(30);
    assert_eq!(app.text("#titlebar-session-count"), "1", "{}", app.tree());
    app.click("#page-more");
    app.frames(30);
    app.click("role:menuitem \"Show chat details\"");
    app.frames(90);
    assert!(app.find("#shell-files").is_some(), "{}", app.tree());
    app.click("#titlebar-session-details");
    app.frames(90);
    assert!(app.find("role:button \"Show chat details\"").is_some(), "{}", app.tree());
    assert_eq!(app.error(), None);
}

/// A tool that is off says what it needs, under the pointer.
#[test]
fn a_rail_tool_that_is_off_says_why() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.frames(30);
    app.hover("#fork-activity >> role:button \"Explorer\"");
    let says = |app: &mut TestApp| app.texts().iter().any(|t| t.contains("open a chat to use its checkout"));
    assert!(app.wait_until(says), "{:?}", app.texts());
    assert_eq!(app.error(), None);
}

/// Esc ends the chat's run only as a press of its own from outside a text field: in one it is that
/// field's, and held down it is still the press before.
#[test]
fn esc_in_a_text_field_never_ends_the_run() {
    use zgx::input::{InputEvent, Key, Modifiers};
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    // (The fixture counts what the window hands the chat; what that ends is `store.escape`'s own.)
    let taken = |app: &TestApp| app.host.shared("fixture_escapes", zgx_script::Value::Num(0.)).signal().with_untracked(zgx_script::Value::as_f64);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    let esc = |app: &mut TestApp, repeat: bool| {
        app.ui.dispatch(InputEvent::KeyDown { key: Key::Escape, modifiers: Modifiers::default(), repeat });
        app.settle();
        app.frames(4);
    };
    app.click("#fork-activity >> role:button \"Find in Files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_some()), "{}", app.tree());
    app.frames(240);
    app.click("#fork-code-search >> role:textbox \"Search code\"");
    esc(&mut app, false);
    assert_eq!(taken(&app), Some(0.), "Esc in a text field went to the run");
    // From a control that has no use for it: a tool on the rail.
    let row = app.find("#fork-activity >> role:button \"Find in Files\"");
    assert!(row.is_some(), "{}", app.tree());
    app.ui.input.focus(&app.ui.scene, row);
    app.frames(4);
    esc(&mut app, true);
    assert_eq!(taken(&app), Some(0.), "a held Esc went to the run");
    esc(&mut app, false);
    assert_eq!(taken(&app), Some(1.), "a press of its own does: {}", app.tree());
    assert_eq!(app.error(), None);
}

#[test]
fn workbench_stacks_two_chats_beside_explorer_and_restores_the_split() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1900., 900.);
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    let tree = json!([{ "kind": "row", "shares": [0.4, 0.6],
        "children": [{ "kind": "leaf", "id": "a1" }, { "kind": "leaf", "id": "a2" }] }]);
    app.host.set_state("screens/shell/split.luau::inset_split_trees", super::json_value(&tree)).unwrap();
    app.frames(60);
    app.click("#fork-activity >> role:button \"Explorer\"");
    app.frames(120);
    let panes = |app: &mut TestApp| (app.bounds("#split-pane-a1"), app.bounds("#split-pane-a2"));
    let wide = panes(&mut app);
    assert!(wide.0.width < wide.1.width && wide.0.x + wide.0.width <= wide.1.x);
    app.ui.scene.borrow_mut().resize(760., 900.);
    app.frames(120);
    assert!(app.shown("files-pane"));
    let (top, bottom) = panes(&mut app);
    assert!(top.width >= 288. && bottom.width >= 288., "{top:?} {bottom:?}");
    assert!(top.y + top.height <= bottom.y && top.x == bottom.x);
    app.click("#split-head-a2");
    app.frames(60);
    assert_eq!(app.bounds("#shell-page"), bottom);
    app.click("#split-head-a1");
    app.frames(60);
    app.ui.scene.borrow_mut().resize(1900., 900.);
    app.frames(120);
    assert_eq!(panes(&mut app), wide);
    assert_eq!(app.error(), None);
}

/// A split's side stands as it was as it gains focus: its composer (the
/// window's own, once focused) in the same place, still saying where it works.
#[test]
fn a_side_gaining_focus_keeps_its_composer_and_where_it_works() {
    let world: World = std::rc::Rc::new(std::cell::RefCell::new(json!({ "viewer": "ada" })));
    let (mut app, _) = shell_with(vec![fork("linux-workbench")], world);
    app.ui.scene.borrow_mut().resize(1900., 900.);
    // The host says whose session each pane shows, of what project and agent.
    let shows = |app: &TestApp, pane: &str, id: &str| {
        app.host.shared(&format!("chat.{pane}session"), zgx_script::Value::Nil).set(super::json_value(&json!({ "id": id, "state": "ready", "harness": "claude-code", "project": "atlas", "device": "mac" })));
    };
    shows(&app, "", "a1");
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    let tree = json!([{ "kind": "row", "children": [{ "kind": "leaf", "id": "a1" }, { "kind": "leaf", "id": "a3" }] }]);
    app.host.set_state("screens/shell/split.luau::inset_split_trees", super::json_value(&tree)).unwrap();
    app.frames(30);
    // (As the engine answers: once the side is open.)
    shows(&app, "lane.split-a3.", "a3");
    app.frames(60);
    let at = |app: &mut TestApp, composer: &str| {
        let place = app.target(&format!("{composer} >> #composer-place-project[1]")).map(|_| app.bounds(&format!("{composer} >> #composer-place-project[1]")));
        (app.bounds(&format!("{composer} >> #composer-box")), place.map(|p| (p.x, p.y, p.width)).ok())
    };
    let (window, side) = ("#chat-composer-dock", |id: &str| format!("#lane-composer-split-{id}"));
    let (a1_on, a3_off) = (at(&mut app, window), at(&mut app, &side("a3")));
    assert!(a3_off.1.is_some(), "a3, not focused, doesn't say where it works: {}", app.tree());
    app.click("#split-head-a3");
    shows(&app, "", "a3");
    shows(&app, "lane.split-a1.", "a1");
    app.frames(60);
    let (a1_off, a3_on) = (at(&mut app, &side("a1")), at(&mut app, window));
    for (id, on, off) in [("a1", a1_on, a1_off), ("a3", a3_on, a3_off)] {
        assert!(on.1.is_some_and(|(_, _, w)| w > 1.), "{id}, focused, doesn't say where it works: {on:?}");
        assert_eq!(on, off, "{id} focused, then not: {}", app.tree());
    }
    assert_eq!(app.error(), None);
}

/// A file outside the checkout (an absolute link in a chat) opens to read:
/// the file viewer, Zeron's and the Workbench's, keeps it from being edited.
#[test]
fn a_file_outside_the_checkout_is_read_only_in_the_workbench_viewer() {
    let root = std::env::temp_dir().join(format!("zeron-fork-readonly-{}-{}", std::process::id(), rand_suffix()));
    std::fs::create_dir_all(root.join("ds/themes")).unwrap();
    for theme in std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/ds/themes")).unwrap().flatten() {
        std::fs::copy(theme.path(), root.join("ds/themes").join(theme.file_name())).unwrap();
    }
    let entry = root.join("app.luau");
    std::fs::write(
        &entry,
        r#"
require("@ds").setup()
local Viewer = require("@ds/file_viewer")
local saved = ui.state("saved", "")
local function view(id: string, readonly: boolean): Node
	return ui.div { id = id, w = 500, h = 200, Viewer {
		doc = ui.state(id, { path = "notes.txt", state = "ready", readonly = readonly, text = "first line" }),
		w_full = true, h_full = true,
		on_save = function(_, text: string) saved:set(`{saved:peek()}{id}={text};`) end,
	} }
end
return ui.column { view("outside", true), view("inside", false), ui.text { id = "saved", saved } }
"#,
    )
    .unwrap();
    let ui_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("ui");
    let mut app = TestApp::new(move |runtime| super::lend_design_system(ScriptHost::new(runtime, entry.clone()), &ui_dir.join("app.luau")));
    app.ui.scene.borrow_mut().resize(600., 500.);
    app.frames(30);
    assert_eq!(app.error(), None, "{}", app.tree());
    for id in ["outside", "inside"] {
        app.click(&format!("#{id} >> role:textbox \"notes.txt\""));
        app.keys("x");
        app.keys("cmd+s");
        app.frames(10);
    }
    let saved = app.text("saved");
    assert!(saved.contains("inside=") && !saved.contains("outside="), "{saved}: {}", app.tree());
    let _ = std::fs::remove_dir_all(root);
}

/// Project Services' worktree settings: in a Muute checkout (the engine's
/// `detectedWorkflow`), Apply preset fills in what the old app's
/// apply_muute_preset did and Save sends it, keeping what it doesn't name;
/// a variables line Save can't keep stops Save, as the old app's did.
#[test]
fn the_muute_preset_saves_what_the_desktop_did() {
    let settings = json!({
        "branchPrefix": "zeron/", "envFiles": [{ "path": ".env", "mode": "copy" }], "envProfile": "shared",
        "dependencies": "install", "dependencyPaths": ["node_modules"], "installCommand": "bun install",
        "variables": { "APP_VALUE": "a=b" }, "createCommand": "echo create", "setupCommand": "echo setup",
        "activateCommand": "echo activate", "cleanupCommand": "echo cleanup", "removeCommand": "echo remove",
        "commandsInProject": false, "commandTimeoutSeconds": 600, "serviceMode": "followActive",
    });
    let snapshot = json!({ "defaults": settings, "settings": settings, "hasOverrides": false, "detectedWorkflow": "muute",
        "detectedEnvFiles": [], "databases": [], "appServices": [], "worktrees": [] });
    let (mut app, calls) = mount("project-services", "setup", move |method, _| match method {
        // (Saving refreshes the project's services.)
        "GetProjectTerminals" => json!({ "config": { "services": [] }, "runs": [], "startups": [] }),
        _ => snapshot.clone(),
    });
    app.ui.scene.borrow_mut().resize(720., 1600.);
    assert!(app.wait_until(|a| shows(a, "Project defaults apply")), "{}", app.tree());
    app.click("role:tab \"Setup workflow\"");
    assert!(app.wait_until(|a| shows(a, "Muute workflow")), "{}", app.tree());
    // (The section fades in: a node still at no opacity takes no click.)
    app.frames(30);
    app.click("role:button \"Apply Muute worktree preset\"");
    app.frames(10);
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SaveWorktreeSettings")), "{}", app.tree());
    let sent = calls.borrow().iter().find(|(m, _)| m == "SaveWorktreeSettings").unwrap().1["settings"].clone();
    for (key, value) in [
        ("setupCommand", json!(r#"bun run worktrees codex-sync --mode setup --source "$ZERON_PROJECT_ROOT" --worktree "$ZERON_CHECKOUT_ROOT""#)),
        ("cleanupCommand", json!(r#"bun run worktrees codex-sync --mode cleanup --source "$ZERON_PROJECT_ROOT" --worktree "$ZERON_CHECKOUT_ROOT""#)),
        ("createCommand", json!("")), ("removeCommand", json!("")), ("activateCommand", json!("")), ("installCommand", json!("")),
        ("dependencies", json!("skip")), ("commandsInProject", json!(true)),
        // Kept: what the preset doesn't name.
        ("variables", json!({ "APP_VALUE": "a=b" })), ("commandTimeoutSeconds", json!(600)), ("branchPrefix", json!("zeron/")),
    ] {
        assert_eq!(sent[key], value, "{key}: {sent}");
    }
    assert!(sent["envFiles"].as_array().is_some_and(Vec::is_empty) || sent["envFiles"].as_object().is_some_and(|o| o.is_empty()), "{sent}");
    // A variables line without `=` stops Save; a name's spaces are trimmed.
    app.click("role:tab \"Advanced\"");
    app.frames(30);
    app.fill("role:textbox \"Variables (NAME=value, one per line)\"", "APP_VALUE=a=c\nBROKEN");
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|a| shows(a, "Use NAME=value, one environment variable per line.")), "{}", app.tree());
    assert_eq!(calls.borrow().iter().filter(|(m, _)| m == "SaveWorktreeSettings").count(), 1);
    app.fill("role:textbox \"Variables (NAME=value, one per line)\"", "APP_VALUE=a=c\n NEW = x");
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|_| calls.borrow().iter().filter(|(m, _)| m == "SaveWorktreeSettings").count() == 2), "{}", app.tree());
    let sent = calls.borrow().iter().filter(|(m, _)| m == "SaveWorktreeSettings").nth(1).unwrap().1["settings"].clone();
    assert_eq!(sent["variables"], json!({ "APP_VALUE": "a=c", "NEW": " x" }));
    assert_eq!(app.error(), None);
}

#[test]
fn review_inbox_preserves_chat_priority_and_groups_each_authored_pr_once() {
    run_luau("review-inbox", &[("pr-review/inbox.luau", "inbox.luau")], r#"
local inbox = require("./inbox")
local function group(data)
    return inbox(data, function(pr) return not pr.hidden end, function(pr) return pr.state or "open" end)
end
local live = {url="chat",state="OPEN"}
local closed = {url="closed",state="MERGED"}
local hidden = {url="hidden",hidden=true}
local older = {url="older",updatedAt="2026-01-01"}
local newer = {url="newer",updatedAt="2026-02-01"}
local data = {
    chats={{key="a",s={}}, {key="b",s={}}},
    prs={a={closed,live,hidden}, b={closed}},
    authored={live,older,newer,{url="red",ci={state="failed"}},{url="draft",isDraft=true,ci={state="failed"}},
              newer,{url="changes",reviewDecision="changesRequested"},{url="ready",reviewDecision="approved"},hidden},
    asked={live,hidden,{url="request"}}, recent={live,older,hidden,{url="request"}},
}
for i=1,7 do table.insert(data.recent,{url=tostring(i)}) end
local g = group(data)
assert(#g.open==1 and #g.open[1].prs==2 and #g.done==1)
assert(#g.review==1 and g.review[1].url=="request")
assert(#g.waiting==2 and g.waiting[1]==newer and g.waiting[2]==older)
assert(g.failing[1].url=="red" and g.drafts[1].url=="draft")
assert(g.changes[1].url=="changes" and g.ready[1].url=="ready")
assert(#g.recent==5 and g.recent[5].url=="5" and not g.empty)
assert(group({chats={},prs={},authored={hidden},asked={hidden},recent={hidden}}).empty)
"#);
}

#[test]
fn service_drafts_preserve_snapshots_and_pending_saves() {
    run_luau("service-drafts", &[
        ("project-services/model.luau", "model.luau"),
        ("fork_project.luau", "fork_project.luau"),
    ], r#"
local model = require("./model")({})
local db = {id="db",setupPrerequisite={command="check",timeoutSeconds=120}}
local app = {id="app",name="Web",dependsOn={"db"}}
local original = {db, app}
local sent = model.edit(original, "db", "timeout", "30")
local next = model.edit(sent, "db", "readiness", "other")
assert(db.setupPrerequisite.timeoutSeconds==120 and sent[1].setupPrerequisite.timeoutSeconds==30)
assert(sent[1].setupPrerequisite.command=="check" and next[1].setupPrerequisite.command=="other")
assert(sent[2]==app and next[2]==app and not model.edit(next,"db","timeout","30"))
local updated = model.edit(next, "app", "name", "Server")
assert(updated[2].name=="Server" and app.name=="Web" and updated[2].dependsOn[1]=="db")
assert(not model.edit(updated,"gone","name","ignored"))
-- Saved over what is there by then: another's edits, order and additions stay.
local function s(id, name) return {id=id,name=name} end
local before = {s("a","A"), s("b","B"), s("c","C")}
local mine = {s("a","A2"), s("b","B"), s("new","N")}
local now = {s("b","B2"), s("a","A"), s("c","C"), s("d","D")}
local out = {}
for _, x in model.merge(before, mine, now) do table.insert(out, x.id .. "=" .. x.name) end
assert(table.concat(out, " ") == "b=B2 a=A2 d=D new=N", table.concat(out, " "))
assert(#model.merge(before, before, {}) == 0 and #model.merge(before, {}, now) == 1)
assert(model.reason({status="failed",exitCode=1,cause="REDIS_URL not set",message="generic"}) == "exited 1 · REDIS_URL not set")
assert(model.reason({status="failed",message="older engine's words"}) == "older engine's words" and model.reason({status="running"}) == "")
"#);
}

#[test]
fn worktree_database_edits_save_the_selected_fields() {
    let (mut app, calls) = mount("project-services", "setup", |method, _| match method {
        "GetProjectTerminals" => json!({"config":{"services":[]}, "runs":[], "startups":[]}),
        _ => json!({
            "settings":{"branchPrefix":"keep","envFiles":[{"path":".env","mode":"copy"}]}, "worktrees":[],
            "databases":[{"id":"db","name":"Postgres","command":"start","directory":"","restartOnFailure":false,
                "setupPrerequisite":{"command":"check","timeoutSeconds":120}}]
        }),
    });
    app.ui.scene.borrow_mut().resize(800., 1200.);
    assert!(app.wait_until(|a| shows(a, "Project defaults apply")), "{}", app.tree());
    app.click("role:tab \"Environment files\"");
    app.frames(30);
    app.fill("role:textbox \"Environment file\"", ".env.local");
    app.click("role:button \"Add env file\"");
    app.frames(30);
    app.click("role:tab \"Shared databases\"");
    app.frames(30);
    app.fill("role:textbox \"Readiness command\"", "check-db");
    app.fill("role:textbox \"Readiness timeout (seconds)\"", "45");
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SaveWorktreeSettings")), "{}", app.tree());
    let sent = calls.borrow().iter().find(|(m, _)| m == "SaveWorktreeSettings").unwrap().1.clone();
    assert_eq!(sent["settings"]["branchPrefix"], "keep");
    assert_eq!(sent["settings"]["envFiles"], json!([
        {"path":".env.local","mode":"copy"}, {"path":".env","mode":"copy"}
    ]));
    assert_eq!(sent["databases"][0]["setupPrerequisite"], json!({"command":"check-db","timeoutSeconds":45}));
    assert_eq!(app.error(), None);
}

/// What the page's own rows or the Services tab saved while this form was open
/// stays: Save sends what was changed in it, over the settings as they are.
#[test]
fn worktree_settings_save_only_what_the_form_changed() {
    let elsewhere = std::rc::Rc::new(std::cell::Cell::new(false));
    let later = elsewhere.clone();
    let (mut app, calls) = mount("project-services", "setup", move |method, _| match method {
        "GetProjectTerminals" => json!({"config":{"services":[]}, "runs":[], "startups":[]}),
        _ => json!({
            "settings": {
                "branchPrefix": if later.get() { "team/" } else { "zeron/" },
                "serviceMode": if later.get() { "parallel" } else { "followActive" },
                "installCommand": "npm ci", "dependencies": "install", "envFiles": [], "variables": {},
            },
            "databases": [], "worktrees": []
        }),
    });
    app.ui.scene.borrow_mut().resize(800., 1200.);
    assert!(app.wait_until(|a| shows(a, "Project defaults apply")), "{}", app.tree());
    assert!(!shows(&mut app, "Branch names"), "the prefix has its own row on the page");
    app.click("role:tab \"Dependencies\"");
    app.frames(30);
    app.fill("role:textbox \"Install command\"", "make deps");
    elsewhere.set(true);
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SaveWorktreeSettings")), "{}", app.tree());
    let sent = calls.borrow().iter().find(|(m, _)| m == "SaveWorktreeSettings").unwrap().1.clone();
    assert_eq!(sent["changes"], json!({ "installCommand": "make deps" }), "{sent}");
    assert_eq!(sent["settings"]["branchPrefix"], "team/");
    assert_eq!(sent["settings"]["serviceMode"], "parallel");
    assert_eq!(sent["settings"]["installCommand"], "make deps");
    assert_eq!(app.error(), None);
}

#[test]
fn a_service_s_last_lines_are_plain_words() {
    run_luau("service-log", &[
        ("project-services/model.luau", "model.luau"),
        ("fork_project.luau", "fork_project.luau"),
    ], r#"
local last = require("./model")({}).last_lines
local shown = last("\27]0;title\7\27[2J\27[1;31mError:\27[0m no REDIS_URL\r\n10%\r50%\r100%\r\nbye  \r\n\r\n", 40)
assert(shown == "Error: no REDIS_URL\n100%\nbye", shown)
assert(last("a\nb\nc", 2) == "b\nc")
assert(last("", 40) == "" and last("\n\n", 40) == "")
"#);
}

/// The edit sheet: an empty field is marked and nothing is sent; a save goes
/// over what is there by then, so a service added elsewhere stays, in place.
#[test]
fn the_edit_sheet_marks_what_is_empty_and_loses_no_service() {
    let later = std::rc::Rc::new(std::cell::Cell::new(false));
    let grown = later.clone();
    let (mut app, calls) = mount("project-services", "view", move |method, _| match method {
        "GetProjectTerminals" => {
            let mut services = vec![
                json!({"id":"db","name":"postgres","command":"start-db","directory":"","restartOnFailure":false,"setupPrerequisite":{"command":"check","timeoutSeconds":20}}),
                json!({"id":"web","name":"web","command":"dev","directory":"","restartOnFailure":false,"dependsOn":[]}),
                json!({"id":"worker","name":"worker","command":"work","directory":"","restartOnFailure":false,"dependsOn":["db"]}),
            ];
            if grown.get() { services.insert(2, json!({"id":"mail","name":"mail","command":"mail","directory":"","restartOnFailure":false,"dependsOn":[]})); }
            json!({"config":{"services":services},"runs":[],"startups":[]})
        }
        "ListActiveProjectServices" => json!([]),
        _ => json!({"config":{"services":[]},"runs":[],"startups":[]}),
    });
    app.ui.scene.borrow_mut().resize(1000., 800.);
    assert!(app.wait_until(|a| shows(a, "2 services") || shows(a, "3 services")), "{}", app.tree());
    app.click("role:button \"Edit services\"");
    assert!(app.wait_until(|a| a.find("role:tab \"Edit worker\"").is_some()), "{}", app.tree());
    app.frames(30);
    app.click("role:tab \"Edit worker\"");
    app.frames(30);
    app.fill("role:textbox \"Command\"", "");
    app.click("role:button \"Save\"");
    assert!(app.wait_until(|a| shows(a, "Needed")), "{}", app.tree());
    assert!(!calls.borrow().iter().any(|(m, _)| m == "SaveProjectTerminals"));
    app.fill("role:textbox \"Command\"", "work --fast");
    app.frames(5);
    assert!(!shows(&mut app, "Needed"), "{}", app.tree());
    later.set(true);
    app.click("role:textbox \"Command\"");
    app.keys("ctrl+s");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SaveProjectTerminals")), "{}", app.tree());
    let sent = calls.borrow().iter().find(|(m, _)| m == "SaveProjectTerminals").unwrap().1["config"]["services"].clone();
    let said: Vec<_> = sent.as_array().unwrap().iter().map(|s| format!("{}={}", s["id"].as_str().unwrap(), s["command"].as_str().unwrap())).collect();
    assert_eq!(said, ["db=start-db", "web=dev", "mail=mail", "worker=work --fast"]);
    assert_eq!(app.error(), None);
}
