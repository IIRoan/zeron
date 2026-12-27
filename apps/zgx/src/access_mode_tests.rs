use zgx_script::{ScriptHost, Value, testing::TestApp};

#[test]
fn unsupported_auto_is_labelled_unavailable_and_sends_nothing_until_changed() {
    let path =
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ui/auto_access_fixture.luau");
    let mut app = TestApp::new(|runtime| ScriptHost::new(runtime, path));
    app.ui.scene.borrow_mut().resize(900., 600.);
    app.frames(30);
    assert!(app.texts().iter().any(|text| text == "Auto"));
    let offered = app.host.shared("test_composer_auto", Value::Bool(true));
    let access = app.host.shared("test_composer_access", Value::from("auto"));
    offered.set(Value::Bool(false));
    app.frames(30);
    assert!(app.texts().concat().contains("Auto unavailable"));
    assert_eq!(
        access.get(),
        Value::from("auto"),
        "never silently grant full access"
    );
    let draft = app.host.shared("test_composer_draft", Value::from(""));
    let sent = app.host.shared("test_composer_sent", Value::from(""));
    draft.set(Value::from("hello"));
    app.frames(10);
    app.click("role:button \"Send message\"");
    app.frames(10);
    assert_eq!(sent.get(), Value::from(""), "sent in an unavailable Auto");
    assert_eq!(draft.get(), Value::from("hello"), "the draft stays");
    app.hover("role:button \"Access\"");
    app.frames(10);
    app.hover("role:button \"Send message\"");
    assert!(app.wait_until(|app| app.texts().concat().contains("Choose another access mode to send.")));
    app.click("role:button \"Access\"");
    app.frames(30);
    assert!(
        app.texts()
            .iter()
            .any(|text| text.contains("Choose another access mode or agent."))
    );
    app.click("role:option \"Full access\"");
    app.frames(30);
    assert_eq!(access.get(), Value::from("full"));
    assert!(app.wait_until(|app| !app.texts().concat().contains("Auto unavailable")));
    app.click("role:button \"Send message\"");
    app.frames(10);
    assert_eq!(sent.get(), Value::from("hello"));
    assert_eq!(app.error(), None);
}

/// A key held down is one press: it can't answer an ask, nor the next one, nor end the run after.
#[test]
fn a_held_key_answers_nothing() {
    use zgx::input::{InputEvent, Key, Modifiers};
    let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ui/chat_fixture.luau");
    let mut app = TestApp::new(|runtime| ScriptHost::new(runtime, path));
    app.ui.scene.borrow_mut().resize(900., 700.);
    app.frames(10);
    let press = |app: &mut TestApp, key: Key, repeat: bool| {
        app.ui.dispatch(InputEvent::KeyDown { key, modifiers: Modifiers::default(), repeat });
        app.settle();
        app.frames(4);
    };
    let calls = |app: &TestApp| match app.host.states().into_iter().find(|(name, _)| name.ends_with("::calls") || name == "calls") {
        Some((_, Value::Str(calls))) => calls.to_string(),
        other => panic!("calls: {other:?}"),
    };
    let ask = |app: &mut TestApp| {
        for command in ["go_s1", "start_reply", "ask_approval"] {
            assert!(app.host.run_command(command));
            app.frames(20);
        }
        std::thread::sleep(std::time::Duration::from_millis(800));
        app.frames(10);
        app.click("role:textbox \"Message\"");
    };
    ask(&mut app);
    for _ in 0..5 {
        press(&mut app, Key::Enter, true);
        press(&mut app, Key::Escape, true);
    }
    let said = calls(&app);
    assert!(!said.contains("approve:") && !said.contains("deny:") && !said.contains("interrupt:"), "{said}");
    press(&mut app, Key::Enter, false);
    assert!(calls(&app).contains("approve:s1:r1:once"), "a press of its own answers: {}", calls(&app));
    assert_eq!(app.error(), None);
}
