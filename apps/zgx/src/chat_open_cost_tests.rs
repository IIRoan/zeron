//! What opening a chat with a long history costs this app's own thread, and
//! what a plugin that may read its messages is given of it.
//!
//! `ZERON_SPEED_FRAMES` is a folder of frames an engine sent, each a
//! `WatchDocMessages` item: `<chat>-full.json`, and beside it `-tail.json` (a
//! first open's end) and `-live.json` (a list: a reply being written). Without
//! it what needs them does nothing. Never a word of a chat is printed.
use super::*;
use crate::plugins::records::{Messages, Sources, records};
use zgx_script::testing::TestApp;

/// The folder's chats, by the names of their files.
fn chats() -> Vec<String> {
    let Ok(dir) = std::env::var("ZERON_SPEED_FRAMES") else { return Vec::new() };
    let names = std::fs::read_dir(&dir).expect("ZERON_SPEED_FRAMES").flatten().map(|file| file.file_name());
    let mut chats: Vec<String> = names.filter_map(|name| Some(name.to_str()?.strip_suffix("-full.json")?.to_owned())).collect();
    assert!(!chats.is_empty(), "no chat in {dir}");
    chats.sort();
    chats
}

fn frame(chat: &str, kind: &str) -> Option<Json> {
    let dir = std::env::var("ZERON_SPEED_FRAMES").ok()?;
    let bytes = std::fs::read(format!("{dir}/{chat}-{kind}.json")).ok()?;
    Some(serde_json::from_slice(&bytes).expect("a frame"))
}

/// The app's own view of a chat, its rows published to the states the
/// interface reads, its slices taken by whoever drives it.
struct Driver {
    view: Rc<View>,
}

impl Driver {
    fn new(host: &ScriptHost) -> Self {
        let view = Rc::new(View {
            session: host.shared("chat.session", Value::Nil),
            messages: host.shared("chat.messages", Value::List(zgx_script::List::from([]))),
            subagents: host.shared("chat.subagents", Value::List(zgx_script::List::from([]))),
            switches: host.shared("chat.switches", Value::List(zgx_script::List::from([]))),
            draft: host.shared("chat.draft", draft_value("", "")),
            rpc: RefCell::default(),
            open: RefCell::default(),
            pending: RefCell::default(),
            generation: Cell::new(0),
            snapshot: Cell::new(false),
        });
        CHATS.with(|chats| chats.views.borrow_mut().push(Rc::downgrade(&view)));
        Self { view }
    }

    fn open(&self, id: &str) {
        CHATS.with(|chats| {
            if chats.chat(id).is_none() {
                chats.chats.borrow_mut().insert(
                    id.to_owned(),
                    json!({ "id": id, "config": { "harness": "claude-code", "model": "opus" } }),
                );
            }
        });
        self.view.open_chat(Some(id.to_owned()));
    }

    fn hear(&self, frame: Json) {
        self.view.heard_frame(frame);
    }

    /// One slice of `build_in_steps`; false once the rows are published.
    fn step(&self) -> bool {
        if !self.view.open.borrow().as_ref().is_some_and(|o| o.stepping) {
            return false;
        }
        if self.view.step() {
            return true;
        }
        if let Some(open) = self.view.open.borrow_mut().as_mut() {
            open.stepping = false;
            open.builds = false;
        }
        self.view.publish_messages();
        self.view.publish_session();
        false
    }

    fn settle(&self) {
        while self.step() {
            std::thread::sleep(BUILD_REST);
        }
    }

    fn rows(&self) -> Value {
        self.view.messages.signal().with_untracked(Clone::clone)
    }
}

fn bare() -> TestApp {
    TestApp::new(|runtime| ScriptHost::inline(runtime, "app", "return ui.text { \"x\" }"))
}

/// This thread's own time, in ms.
fn cpu(work: impl FnOnce()) -> f64 {
    let at = zgx_script::thread_cpu_time();
    work();
    (zgx_script::thread_cpu_time() - at).as_secs_f64() * 1e3
}

/// Each step of opening a chat and of coming back to it, and what a plugin's
/// records add once its rows are written: medians of several runs.
#[test]
#[ignore = "a measurement"]
fn what_opening_a_long_chat_costs_this_thread() {
    const STEPS: [&str; 7] = ["tail", "whole", "longest_slice", "records", "back", "records_back", "rows_opened"];
    for chat in &chats() {
        let (Some(tail), Some(full)) = (frame(chat, "tail"), frame(chat, "full")) else { continue };
        let mut runs: [Vec<f64>; STEPS.len()] = Default::default();
        for _ in 0..7 {
            CHATS.with(|chats| chats.let_go.borrow_mut().clear());
            let app = bare();
            let driver = Driver::new(&app.host);
            let given = app.host.shared("plugin.p.records", Value::record(Vec::<(&str, Value)>::new()));
            let mut messages = Messages::default();
            let mut write = || {
                cpu(|| {
                    messages.hear(&driver.rows());
                    messages.give(&given);
                })
            };
            let (first, whole, opened) = (tail.clone(), full.clone(), UNFOLDED.get());
            driver.open(chat);
            let tail = cpu(|| driver.hear(first));
            let whole = cpu(|| driver.hear(whole));
            let (mut longest, mut more) = (0_f64, true);
            while more {
                longest = longest.max(cpu(|| more = driver.step()));
                std::thread::sleep(BUILD_REST);
            }
            let records = write();
            driver.open("elsewhere");
            write();
            let back = cpu(|| driver.open(chat));
            let records_back = write();
            let opened = (UNFOLDED.get() - opened) as f64;
            for (of, took) in runs.iter_mut().zip([tail, whole, longest, records, back, records_back, opened]) {
                of.push(took);
            }
        }
        let median = |of: &mut Vec<f64>| {
            of.sort_by(f64::total_cmp);
            of[of.len() / 2]
        };
        let steps: Vec<String> = STEPS.iter().zip(&mut runs).map(|(step, of)| format!("{step}={:.2}", median(of))).collect();
        println!("COST {chat} {}", steps.join(" "));
    }
}

/// On every real chat: the same words of the same rows as the records were
/// made of the whole transcript.
#[test]
fn what_messages_read_gives_of_real_chats_is_what_it_gave() {
    for chat in &chats() {
        let Some(full) = frame(chat, "full") else { continue };
        let app = bare();
        let driver = Driver::new(&app.host);
        driver.open(chat);
        let mut messages = Messages::default();
        let same = |messages: &Messages, at: &str| {
            let whole = Sources { messages: crate::plugins::value_json(&driver.rows()), ..Sources::default() };
            let before = records(&["messages.read".to_owned()], &whole)["messages"].clone();
            // (Not `assert_eq!`: it would print a chat's words.)
            assert!(crate::plugins::value_json(&messages.record()) == before, "{chat}: {at}");
        };
        driver.hear(full);
        driver.settle();
        messages.hear(&driver.rows());
        same(&messages, "whole");
        for (n, frame) in frame(chat, "live").iter().flat_map(|live| live.as_array().unwrap().clone()).enumerate() {
            driver.hear(frame);
            messages.hear(&driver.rows());
            if n % 40 == 0 {
                same(&messages, "live");
            }
        }
        same(&messages, "at the end");
    }
}

/// Every kind of row, folded and whole: what a plugin reads of it is the
/// words the row itself has.
#[test]
fn messages_read_gives_each_kind_of_row_its_own_words() {
    use zeron_proto::delegation::{WakeKind, WakeNotice, wake_message};
    let at = 1_794_000_000_000_i64;
    let text = |id: String, words: &str| json!({ "id": id, "kind": "text", "text": words });
    let call = |id: String| json!({ "id": id, "kind": "tool", "resolved": true, "call": { "kind": "exec", "command": "ls" }, "output": "a\nb" });
    let user = |id: String, words: &str| json!({ "id": id, "role": "user", "createdAt": at, "parts": [text(format!("{id}p"), words)] });
    let reply = |id: String, status: &str, parts: Vec<Json>| json!({ "id": id, "role": "assistant", "status": status, "createdAt": at, "durationMs": 9000, "parts": parts });
    let wake = wake_message(&WakeNotice { kind: WakeKind::Results, tasks: Vec::new(), open: 0 }, "It's done.");
    let kinds = |n: &str| {
        vec![
            user(format!("u{n}"), "Fix it, please.\n\nThen say what it was.  "),
            user(format!("w{n}"), &wake),
            json!({ "id": format!("s{n}"), "role": "system", "createdAt": at, "parts": [{ "id": "p", "kind": "switch", "from": "Codex", "to": "Claude Code", "toHarness": "claude-code" }] }),
            reply(format!("a{n}"), "complete", vec![
                json!({ "id": "r", "kind": "reasoning", "text": "Thinking it over." }),
                text("t0".into(), "  First.\n"),
                call(format!("c{n}")),
                text("blank".into(), " \n "),
                json!({ "id": "e", "kind": "error", "message": "It broke." }),
                text("t1".into(), "```rust\nfn main() {}\n```"),
            ]),
            reply(format!("o{n}"), "complete", vec![call(format!("only{n}"))]),
            reply(format!("none{n}"), "complete", vec![text("blank".into(), "  ")]),
            reply(format!("long{n}"), "complete", (0..80).flat_map(|i| [text(format!("l{i}"), &format!("Step {i}.")), call(format!("lc{n}{i}"))]).collect()),
        ]
    };
    let mut entries = kinds("old");
    entries.extend((0..WHOLE_TAIL).map(|i| user(format!("fill{i}"), "more")));
    entries.extend(kinds("new"));
    entries.push(reply("live".into(), "streaming", vec![text("t0".into(), "Working on it."), call("lc".into())]));
    let app = bare();
    let driver = Driver::new(&app.host);
    driver.open("kinds");
    driver.hear(json!({ "reset": entries }));
    driver.settle();
    let rows = driver.rows();
    assert!(rows.list().iter().any(|row| matches!(row, Value::Folded(_))) && rows.list().iter().any(|row| row.field("runs").is_some()));
    let mut messages = Messages::default();
    let opened = UNFOLDED.get();
    messages.hear(&rows);
    assert_eq!(UNFOLDED.get(), opened, "a folded row was opened for its words");
    let now = crate::plugins::value_json(&messages.record());
    let whole = Sources { messages: crate::plugins::value_json(&rows), ..Sources::default() };
    let before = records(&["messages.read".to_owned()], &whole)["messages"].clone();
    assert_eq!(now, before);
    for n in ["old", "new"] {
        assert_eq!(now[format!("a{n}")]["text"], "  First.\n\n\n> It broke.\n\n```rust\nfn main() {}\n```");
        assert_eq!((&now[format!("w{n}")]["role"], &now[format!("w{n}")]["text"]), (&json!("wake"), &json!("")));
        assert_eq!((&now[format!("s{n}")]["role"], &now[format!("s{n}")]["text"]), (&json!("switch"), &json!("")));
        assert_eq!(now[format!("o{n}")]["text"], "");
        assert!(now.get(format!("none{n}")).is_none());
    }
    assert_eq!(now["live"], json!({ "role": "assistant", "text": "Working on it." }));
}
