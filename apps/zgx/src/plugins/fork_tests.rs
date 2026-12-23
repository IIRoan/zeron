//! The Linux fork's plugins (plugins-fork/): each loads into the shell as a
//! bundled one does, and the logic they share or keep apart from their
//! views (fork_sdk.luau's ports, the sandbox's and the VM's models) reads
//! the engine's replies as the desktop app did.
use std::path::{Path, PathBuf};

use serde_json::json;
use zgx_script::{ScriptHost, testing::TestApp};

use super::Item;
use super::examples_tests::{World, Heard, shell_with_limits};

fn shell_with(items: Vec<Item>, world: World) -> (TestApp, Heard) {
    // The Linux app allows two seconds to load its full shell
    // (main.rs::script_host_at). Keep these full-shell fixtures aligned;
    // handler time budgets remain unchanged.
    let mut limits=zgx_script::Limits::default();
    limits.load=limits.load.max(std::time::Duration::from_secs(2));
    shell_with_limits(items, world, limits)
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
fn disabled_git_history_preserves_commit_tabs_and_handles_restored_history() {
    let mut app = run_fork_script("history");
    assert!(shows(&mut app, "History is off"), "{}", app.tree());
}

#[test]
fn git_reads_only_the_requested_comparison() {
    assert_eq!(run_fork_script("comparisons").text("passed"), "passed");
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
fn the_vm_model_says_its_readings_as_the_desktop_did() {
    run_luau(
        "vm-model",
        &[("windows-vm/model.luau", "model.luau"), ("fork_project.luau", "fork_project.luau")],
        r#"
local Model = require("./model")({})
assert(Model.duration(59) == "0 min")
assert(Model.duration(3 * 3600 + 20 * 60) == "3 h 20 min")
assert(Model.duration(2 * 86400 + 5 * 3600) == "2 d 5 h")
assert(Model.level(50) == "normal" and Model.level(80) == "warning" and Model.level(95) == "critical")
assert(Model.ran({ exitCode = 0 }) == "Finished · exit code 0")
assert(Model.ran({ exitCode = 3 }) == "Failed · exit code 3")
assert(Model.ran({ timedOut = true }) == "Stopped · it ran longer than two minutes")
assert(Model.ran({}) == "Ended without an exit code")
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
}
local vm = require("./vm")(z)
local sandbox = require("./sandbox")(z)
local services = require("./services")(z)
assert(services.context("s").scope.cwd == "/tree")
assert(services.context("s", nil, "/other").key == "d:p:/other:s")
assert(vm.context("s").scope.cwd == "/repo" and sandbox.context("s").key == "d:p")
local v = vm.get(vm.context("s"))
v.refresh()
v.capture()
v.diagnose()
v.disconnect()
calls.SetProjectWindowsVm.yes({})
calls.screenshot.yes({result = {src = "old"}})
calls.diagnostics.yes({result = {uptime = 1}})
calls.GetProjectWindowsVm.yes({settings = {}})
assert(v.reply:peek().settings == nil and not v.screen:peek() and not v.health:peek())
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

type Calls = std::rc::Rc<std::cell::RefCell<Vec<(String, serde_json::Value)>>>;

/// A fork plugin's tab view (`view`), or its section of a project's settings
/// page (`settings`), alone in a window with the design system: the project
/// "Atlas" on device d1, its project tools answered by `reply` (method,
/// params → the engine's reply) and every call kept in order (a
/// `zeron.open` among them, as "open").
fn mount(
    plugin: &str,
    view: &str,
    reply: impl Fn(&str, &serde_json::Value) -> serde_json::Value + 'static,
) -> (TestApp, Calls) {
    let root = bundled(plugin);
    let entry = root.join("app.luau");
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
	toast = function(text) ui.invoke("test.toast", text) end,
	open = function(to) ui.invoke("test.open", to) end,
}}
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
else
	shown = require("./view")(zeron, Model) {{ project = "p1" }}
end
return ui.div {{ w_full = true, h_full = true, shown }}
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
            async move { Ok(super::json_value(&answer)) }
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

#[test]
fn service_rows_follow_the_checkout_after_the_creating_effect_ends() {
    let (mut app, calls) = mount("project-services", "services", |method, _| match method {
        "GetProjectTerminals" => json!({
            "config": {"services": [
                {"id":"web", "name":"Frontend", "command":"dev"},
                {"id":"api", "name":"Backend", "command":"serve"}
            ]},
            "runs": [
                {"serviceId":"web", "status":"running"},
                {"serviceId":"api", "status":"failed", "message":"Build failed"}
            ],
            "startups": []
        }),
        _ => panic!("unexpected service request: {method}"),
    });
    app.ui.scene.borrow_mut().resize(900., 650.);
    app.click("#open-services");
    assert!(app.wait_until(|a| shows(a, "1/2 running")), "{}", app.tree());
    assert!(app.wait_until(|a| a.texts().iter().any(|t| t == "Running") && shows(a, "Failed")), "{}", app.tree());
    assert!(app.find("role:button \"Stop\"").is_some(), "{}", app.tree());
    app.click("role:tab \"Backend\"");
    assert!(app.wait_until(|a| shows(a, "Build failed")), "{}", app.tree());
    assert!(app.find("role:button \"Start\"").is_some());
    assert!(calls.borrow().iter().all(|(m, _)| m == "GetProjectTerminals"));
    assert_eq!(app.error(), None);
}

#[test]
fn running_services_show_checkouts_and_stop_only_the_selected_run() {
    let inventory=std::rc::Rc::new(std::cell::RefCell::new(json!([
        {"name":"Backend","checkoutPath":"/work/atlas/first","shared":false,
            "run":{"serviceId":"api","status":"running","terminal":{"id":"api-first"}}},
        {"name":"Backend","checkoutPath":"/work/atlas/second","shared":false,
            "run":{"serviceId":"api","status":"running","terminal":{"id":"api-second"}}},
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
    assert!(app.wait_until(|a| shows(a,"3 running")),"{} {:?}",app.tree(),app.error());
    assert!(shows(&mut app,"Shared databases"));
    assert!(shows(&mut app,"/work/atlas/first") && shows(&mut app,"/work/atlas/second"));
    app.frames(30);
    inventory.borrow_mut()[2]["run"]["readiness"]=json!("checking");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a,"Checking readiness")),"a retained row must update its live readiness: {}",app.tree());
    inventory.borrow_mut()[2]["run"]["readiness"]=json!("ready");
    app.click("role:button \"Refresh\"");
    assert!(app.wait_until(|a| shows(a,"Ready")),"{}",app.tree());
    app.click("role:button \"Stop Backend in first\"");
    assert!(app.wait_until(|a| shows(a,"2 running")),"{}",app.tree());
    assert_eq!(inventory.borrow().as_array().unwrap().len(),2);
    let stops:Vec<_>=calls.borrow().iter().filter(|(m,_)| m=="StopActiveProjectService").map(|(_,p)| p.clone()).collect();
    assert_eq!(stops,vec![json!({"terminalId":"api-first"})]);
    assert!(!calls.borrow().iter().any(|(m,_)| m=="ControlProjectTerminals"),"inventory must not activate a checkout");
    app.click("role:button \"Stop all\"");
    app.frames(30);
    assert!(shows(&mut app,"Stop all running services?"));
    assert_eq!(inventory.borrow().as_array().unwrap().len(),2,"bulk stop waits for confirmation");
    app.click("role:button \"Cancel\"");
    app.frames(30);
    assert_eq!(inventory.borrow().as_array().unwrap().len(),2);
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
fn the_sandbox_tab_shows_its_container_and_rebuilds_only_when_asked_twice() {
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
    // Rebuild stops what runs in it: a first press only warns.
    app.click("role:button \"Rebuild\"");
    app.frames(5);
    assert!(shows(&mut app, "Press Rebuild again"), "{}", app.tree());
    assert!(!calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox"));
    app.click("role:button \"Rebuild now\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SetProjectSandbox")));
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
fn the_vm_tab_offers_to_connect_a_project_that_has_none() {
    let (mut app, calls) = mount("windows-vm", "view", |method, _| match method {
        "GetProjectWindowsVm" => json!({ "available": true, "settings": null, "vm": null, "result": null }),
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "Connect in settings")), "{}", app.tree());
    assert!(shows(&mut app, "Not connected"));
    app.click("role:button \"Connect in settings\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "open")));
    assert_eq!(calls.borrow().iter().find(|(m, _)| m == "open").unwrap().1, json!({ "settings": "project:p1" }));
}

#[test]
fn the_vm_settings_connect_the_ports_the_form_says() {
    let (mut app, calls) = mount("windows-vm", "settings", |method, _| match method {
        "GetProjectWindowsVm" => json!({ "available": true, "settings": null, "vm": null, "result": null }),
        "SetProjectWindowsVm" => json!({ "available": true, "settings": { "root": "/work/atlas", "toVm": [3000], "fromVm": [], "viewer": true, "startWith": ["web"], "autoPorts": true },
            "vm": { "state": "stopped" }, "result": null }),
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
    app.fill("role:textbox \"Start with services\"", "web");
    app.click("role:button \"Connect\"");
    assert!(app.wait_until(|_| calls.borrow().iter().any(|(m, _)| m == "SetProjectWindowsVm")));
    let sent = calls.borrow().iter().find(|(m, _)| m == "SetProjectWindowsVm").unwrap().1.clone();
    assert_eq!(sent["toVm"], json!([3000]));
    assert_eq!(sent["startWith"], json!(["web"]));
    assert_eq!(sent["autoPorts"], true);
}

#[test]
fn the_vm_tab_shows_a_running_vm_and_runs_a_command_in_it() {
    let (mut app, calls) = mount("windows-vm", "view", |method, params| match method {
        "GetProjectWindowsVm" => json!({
            "available": true,
            "settings": { "root": "/work/atlas", "toVm": [3000], "fromVm": [8080], "viewer": true, "startWith": [], "autoPorts": true },
            "vm": { "state": "running", "toVm": [3000, 5173], "fromVm": [8080], "viewer": true },
            "result": null,
        }),
        "ControlProjectWindowsVm" => match params["action"].as_str().unwrap() {
            "screenshot" => json!({ "result": { "src": "host:plugin/windows-vm/windows-vm/d1/p1", "width": 1280, "height": 800 } }),
            "diagnostics" => json!({ "result": {
                "os": "Windows 11 Pro", "uptimeSeconds": 3600, "loggedOnUser": "ada", "cpuLoadPercent": 12,
                "memoryMB": { "total": 8192, "free": 4096 }, "diskGB": { "total": 64, "free": 32 }, "display": "1280x800",
                "topProcesses": [{ "name": "explorer", "pid": 4242, "memoryMB": 120 }], "listeningPorts": ["3389"],
                "stoppedAutomaticServices": [], "recentErrors": [],
            } }),
            "exec" => json!({ "result": { "exitCode": 0, "timedOut": false, "stdout": "ATLAS-VM\n", "stderr": "" } }),
            _ => json!({}),
        },
        _ => json!({}),
    });
    assert_eq!(app.error(), None);
    assert!(app.wait_until(|a| shows(a, "Windows 11 Pro")), "{}", app.tree());
    assert!(shows(&mut app, "Running"));
    assert!(shows(&mut app, "up 1 h 0 min"));
    assert!(shows(&mut app, "ada signed in"));
    assert!(shows(&mut app, "5173"), "the ports connected into Windows");
    assert!(shows(&mut app, "8080"), "the ports from Windows");
    assert!(shows(&mut app, "Health"));
    // Its screen and health were asked for as it read running.
    assert!(calls.borrow().iter().any(|(m, p)| m == "ControlProjectWindowsVm" && p["action"] == "screenshot"));
    app.fill("role:textbox", "hostname");
    app.click("role:button \"Run in PowerShell\"");
    assert!(app.wait_until(|a| shows(a, "ATLAS-VM")), "{}", app.tree());
    assert!(shows(&mut app, "Finished · exit code 0 · hostname"));
    let sent = calls.borrow().iter().find(|(m, p)| m == "ControlProjectWindowsVm" && p["action"] == "exec").unwrap().1.clone();
    assert_eq!(sent["command"], "hostname");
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
    assert!(app.wait_until(|a| shows(a, "Branch names") && shows(a, "Off · agents run on this machine.")), "{}", app.tree());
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
    let themes = root.join("ds/themes");
    std::fs::create_dir_all(&themes).unwrap();
    for theme in std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/ds/themes")).unwrap().flatten() {
        std::fs::copy(theme.path(), themes.join(theme.file_name())).unwrap();
    }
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
    for name in ["git_changes.luau", "git.luau", "context_menu.luau"] {
        std::fs::copy(dir().join("zeron-git/ui").join(name), ui_copy.join(name)).unwrap();
    }
    let themes = root.join("ds/themes");
    std::fs::create_dir_all(&themes).unwrap();
    for theme in std::fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("ui/ds/themes")).unwrap().flatten() {
        std::fs::copy(theme.path(), themes.join(theme.file_name())).unwrap();
    }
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
            ], "truncated": false, "indexing": false });
            async move { Ok(super::json_value(&answer)) }
        });
    }
    app.click("#shell-sidebar >> role:button \"Fix the build\"");
    app.frames(30);
    app.click("#fork-activity >> role:button \"Find in Files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_some()), "{}", app.tree());
    // (The panel slides in: settled before it's used.)
    app.frames(240);
    app.type_text("#fork-code-search >> role:textbox \"Search code\"", "needle");
    assert!(app.wait_until(|a| shows(a, "2 matching lines in 1 file")), "{}", app.tree());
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
    app.click("#fork-code-search >> role:button \"Match case\"");
    assert!(app.wait_until(|_| asked.borrow().last().unwrap().1["options"]["matchCase"] == true));
    // Files: the tree again.
    app.click("#fork-code-search >> role:button \"Search files\"");
    assert!(app.wait_until(|a| a.find("fork-code-search").is_none()), "{}", app.tree());
    // No band over the tree and the file (its filter, tools and the file's
    // name); the tree's toggle is the directory bar's.
    assert!(app.find("#files-pane >> role:textbox \"Filter files\"").is_none(), "{}", app.tree());
    assert!(!app.shown("file-viewer-head"), "{}", app.tree());
    // Refresh lists the folder again (Workspace.resync): a file added since
    // shows. (The shell fixture answers the listing in Luau.)
    app.click("#fork-files-directory >> role:button \"Refresh\"");
    app.frames(30);
    assert_eq!(app.error(), None);
    assert!(app.find("#file-tree >> role:treeitem \"README.md\"").is_some(), "{}", app.tree());
    let tabs = zgx_script::driver::parse(".file-tab").unwrap();
    let count = |app: &mut TestApp| {
        app.ui.prepare_frame();
        zgx_script::driver::find_all(&app.ui, &app.handle, &tabs).unwrap().len()
    };
    assert_eq!(count(&mut app), 1);
    for pick in 0..2 {
        if pick == 1 {
            app.click("#fork-activity >> role:button \"Explorer\"");
            app.frames(60);
        }
        app.click("#file-tree >> role:treeitem \"README.md\"");
        app.frames(60);
        assert_eq!(app.error(), None);
        assert_eq!(count(&mut app), 2, "{}", app.tree());
        assert!(app.find("role:tab \"README.md\"").is_some(), "{}", app.tree());
        assert!(!app.shown("file-tree"), "{}", app.tree());
    }
    app.click("#fork-files-directory >> role:button \"Toggle file tree\"");
    app.frames(60);
    assert!(app.shown("file-tree"), "{}", app.tree());
    assert_eq!(app.error(), None);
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
    prs={a={closed,live,hidden}, b={closed}}, repos={"repo","fork"},
    open={repo={live,older,newer,{url="red",ci={state="failed"}},{url="draft",isDraft=true,ci={state="failed"}}},
          fork={newer,{url="changes",reviewDecision="changesRequested"},{url="ready",reviewDecision="approved"}}},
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
assert(group({chats={},prs={},repos={},open={},asked={hidden},recent={hidden}}).empty)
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
