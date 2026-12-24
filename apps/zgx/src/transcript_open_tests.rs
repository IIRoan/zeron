//! What a long chat's rows cost the transcript before any is shown.
use std::path::PathBuf;

use serde_json::{Value as Json, json};
use zgx_script::{ScriptHost, Value, testing::TestApp};

/// A reply with each kind of part a row tells apart, and the odd rows.
fn every_kind() -> Vec<Json> {
    let tool = |id: &str, call: Json, failed: bool| json!({ "id": id, "kind": "tool", "call": call, "output": "why it was\nso", "isError": failed, "resolved": true });
    let mcp = |tool: &str, input: Json| json!({ "kind": "mcp", "server": "zeron", "tool": tool, "input": input });
    let text = |id: &str, words: &str| json!({ "id": id, "kind": "text", "text": words });
    let parts = vec![
        text("k1", "First, a word.\n\n- one\n- two"),
        text("k2", "  \n"),
        json!({ "id": "k3", "kind": "reasoning", "text": " " }),
        tool("k4", json!({ "kind": "exec", "command": "ls -la" }), false),
        json!({ "id": "k5", "kind": "reasoning", "text": "Whether it lists them all" }),
        tool("k6", json!({ "kind": "unknown", "name": "Agent: looks" }), false),
        tool("k7", mcp("create_chat", json!({ "title": "Part one", "prompt": "Do it" })), false),
        tool("k8", mcp("send_message", json!({ "chat": "c1", "text": "And then" })), false),
        // Handed on wrong: no `chat`, a plain tool to the row.
        tool("k9", mcp("send_message", json!({ "text": "To nobody" })), true),
        tool("k10", mcp("mcp__zeron__show_image", json!({})), true),
        json!({ "id": "k11", "kind": "image", "path": "/nowhere/a.png", "name": "a.png" }),
        json!({ "id": "k12", "kind": "visual", "path": "/nowhere/v.luau", "title": "Cost" }),
        json!({ "id": "k13", "kind": "error", "message": "It stopped halfway" }),
        text("k14", "Last, the answer: `yes`."),
    ];
    vec![
        json!({ "id": "ku", "role": "user", "createdAt": 1_794_000_000_000_i64, "parts": [text("kup", "What about\n\nall of these?")] }),
        json!({ "id": "ka", "role": "assistant", "status": "complete", "createdAt": 1_794_000_001_000_i64, "parts": parts }),
        json!({ "id": "kw", "role": "user", "createdAt": 1_794_000_001_500_i64, "parts": [text("kwp", "[Zeron delegated results {\"kind\":\"results\",\"tasks\":[]}]\n\nIt is done.")] }),
        json!({ "id": "ks", "role": "system", "createdAt": 1_794_000_002_000_i64, "parts": [{ "id": "ksp", "kind": "switch", "from": "A", "to": "B", "fromHarness": "codex", "toHarness": "claude-code" }] }),
    ]
}

/// `turns` more of a prompt and a reply, each of its own length.
fn turns(turns: usize) -> impl Iterator<Item = Json> {
    (0..turns).flat_map(|t| {
        let steps = (0..1 + t % 7).flat_map(move |k| {
            [
                json!({ "id": format!("w{t}.{k}"), "kind": "tool", "call": { "kind": "exec", "command": format!("cargo test part_{t}_{k}") }, "output": "ok\n".repeat(40), "isError": false, "resolved": true }),
                json!({ "id": format!("t{t}.{k}"), "kind": "text", "text": format!("## Part {t}.{k}\n\n{}\n\n- one\n- two\n", "The host applies the frame it reads. ".repeat(1 + (t + k) % 9)) }),
            ]
        });
        [
            json!({ "id": format!("u{t}"), "role": "user", "createdAt": 1_794_000_010_000_i64, "parts": [{ "id": format!("u{t}p"), "kind": "text", "text": "Why? ".repeat(1 + t % 50) }] }),
            json!({ "id": format!("a{t}"), "role": "assistant", "status": "complete", "createdAt": 1_794_000_011_000_i64, "parts": steps.collect::<Vec<_>>() }),
        ]
    })
}

/// A folded row is sized by its sketch, just as by the row it opens to: were
/// `ROW_ESTIMATE` to read more of a row, its sketch must hold that too. And
/// opening a long chat opens few of its rows (each parses a whole reply).
#[test]
fn folded_rows_are_sized_without_opening_them() {
    /// A row with no sketch: opened to be sized.
    struct Whole(Value);
    impl zgx_script::Unfold for Whole {
        fn unfold(&self) -> Value {
            Value::from_json(&self.0.to_json()).unwrap()
        }
    }
    let mut entries = every_kind();
    entries.extend(turns(60));
    // Field by field first, to say which. (Its own rows: reading one opens it.)
    let mut kinds: Vec<Value> = Vec::new();
    for row in crate::chat::rows_as_published(&entries).0 {
        let Some(sketch) = row.sketched() else { continue };
        let words = |of: &Value, key: &str| of.field(key).cloned().unwrap_or_default();
        let blocks = |of: &Value| {
            let list = words(of, "blocks");
            list.list().iter().map(|b| (words(b, "kind"), if words(b, "kind") == Value::from("text") { words(b, "text") } else { Value::Nil })).collect::<Vec<_>>()
        };
        for key in ["role", "text"] {
            assert_eq!(words(&sketch, key), words(&row, key), "{key} of {:?}", row.field("id"));
        }
        assert_eq!(blocks(&sketch), blocks(&row), "blocks of {:?}", row.field("id"));
        kinds.extend(blocks(&row).iter().map(|b| b.0.clone()));
        kinds.push(words(&row, "role"));
    }
    for kind in ["text", "tools", "delegated", "display_failed", "images", "visual", "user", "assistant", "wake", "switch"] {
        assert!(kinds.contains(&kind.into()), "a row with {kind}");
    }
    let long = |sketched: bool| {
        let mut app = TestApp::new(|runtime| {
            let ui = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ui");
            let host = ScriptHost::new(runtime, ui.join("chat_fixture.luau"));
            crate::chat::reply_functions(&host);
            host
        });
        app.ui.scene.borrow_mut().resize(1240., 820.);
        app.frames(20);
        let (rows, _held) = crate::chat::rows_as_published(&entries);
        let rows: Vec<Value> = rows
            .into_iter()
            .map(|row| match row.sketched() {
                Some(_) if !sketched => {
                    let Some(Value::Str(id)) = row.field("id").cloned() else { panic!("a row's id") };
                    Value::folded(id, Whole(row))
                }
                _ => row,
            })
            .collect();
        let before = crate::chat::UNFOLDED.get();
        assert!(app.host.run_command("go_s7"));
        app.host.shared("chat.messages", Value::Nil).set(Value::List(rows.into()));
        app.frame();
        let opened = crate::chat::UNFOLDED.get() - before;
        let list = app.find("transcript").expect("the transcript");
        let scene = app.ui.scene.borrow();
        // Its rows' whole length: the tallest thing in it.
        let (mut longest, mut stack) = (0_f32, vec![list]);
        while let Some(node) = stack.pop() {
            longest = longest.max(scene.bounds(node).height);
            stack.extend(scene.children(node));
        }
        (longest, opened)
    };
    let (whole, every) = long(false);
    let (sketched, opened) = long(true);
    assert!(whole > 20_000., "the whole chat is laid out: {whole}");
    assert_eq!(sketched, whole);
    assert!(every >= 90 && opened < 20, "{every} rows opened, then {opened}");
}
