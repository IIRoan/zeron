use zeron_doc::{MessagePart, SessionDoc, fold_event_into_parts, sanitize_tool_call};
use zeron_proto::{AgentEvent, ToolCall};

#[test]
fn cli_visibility_policy() {
    for value in ["0", "false", "off", "1"] {
        let status = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "cli_visibility_child", "--nocapture"])
            .env("ZERON_REDACT_CLI_TOOLS", value)
            .env("ZERON_VISIBILITY_TEST_CHILD", "1")
            .status()
            .unwrap();
        assert!(status.success(), "CLI privacy setting {value}");
    }
}

#[test]
fn cli_visibility_child() {
    if std::env::var_os("ZERON_VISIBILITY_TEST_CHILD").is_none() {
        return;
    }
    let enabled = std::env::var("ZERON_REDACT_CLI_TOOLS").unwrap() == "1";
    assert_eq!(zeron_proto::delegation::cli_privacy_enabled(), enabled);
    let command = "zeron tool call whoami; cargo test";
    assert!(zeron_proto::delegation::contains_zeron_cli_invocation(
        command
    ));
    let call = ToolCall::Exec {
        command: command.into(),
    };
    let mut parts = Vec::new();
    fold_event_into_parts(
        &mut parts,
        &AgentEvent::ToolCall {
            id: "exec".into(),
            call: call.clone(),
        },
    );
    if !enabled {
        let MessagePart::Tool {
            call: persisted_call,
            privacy_suppressed,
            ..
        } = &mut parts[0]
        else {
            panic!()
        };
        *persisted_call = ToolCall::Exec {
            command: "zeron [redacted]".into(),
        };
        *privacy_suppressed = true;
        fold_event_into_parts(
            &mut parts,
            &AgentEvent::ToolCall {
                id: "exec".into(),
                call: call.clone(),
            },
        );
        let MessagePart::Tool {
            call: refreshed,
            privacy_suppressed,
            ..
        } = &parts[0]
        else {
            panic!()
        };
        assert_eq!(refreshed, &call);
        assert!(!privacy_suppressed);
    }
    fold_event_into_parts(
        &mut parts,
        &AgentEvent::ToolResult {
            id: "exec".into(),
            is_error: false,
            output: Some("ordinary output\npassword: hunter2".into()),
            diff: None,
            preview_paths: vec![],
            image_payloads: vec![],
            exit_code: Some(0),
        },
    );
    let MessagePart::Tool {
        privacy_suppressed,
        output,
        exit_code,
        ..
    } = &parts[0]
    else {
        panic!()
    };
    assert_eq!(*privacy_suppressed, enabled);
    if enabled {
        assert_ne!(sanitize_tool_call(&call), call);
        assert!(output.is_none());
    } else {
        assert_eq!(sanitize_tool_call(&call), call);
        assert_eq!(*exit_code, Some(0));
        let output = output.as_deref().unwrap();
        assert!(output.contains("ordinary output"));
        assert!(!output.contains("hunter2"));
    }
}

#[test]
fn restore_only_the_exact_suppressed_execution_and_preserve_the_entry() {
    let doc = SessionDoc::init("chat").unwrap();
    let call = ToolCall::Exec {
        command: "cargo test".into(),
    };
    let mut parts = Vec::new();
    fold_event_into_parts(
        &mut parts,
        &AgentEvent::ToolCall {
            id: "reused-id".into(),
            call,
        },
    );
    let MessagePart::Tool { execution_key, .. } = &mut parts[0] else {
        panic!()
    };
    *execution_key = Some("execution-1".into());
    let entry = zeron_doc::SessionMessageEntry {
        id: "entry".into(),
        role: zeron_doc::MessageRole::Assistant,
        parts,
        created_at: 1,
        device_id: "host".into(),
        status: Some(zeron_doc::MessageStatus::Complete),
        duration_ms: Some(123),
        continuation_of: None,
    };
    doc.push_message(&entry).unwrap();
    doc.suppress_tool_parts_by_execution_keys(&["execution-1"])
        .unwrap();
    assert!(
        !doc.restore_suppressed_exec("reused-id", "execution-2", "wrong", None)
            .unwrap()
    );
    assert!(
        !doc.restore_suppressed_exec("wrong-id", "execution-1", "wrong", None)
            .unwrap()
    );
    assert!(
        doc.restore_suppressed_exec(
            "reused-id",
            "execution-1",
            "cargo test",
            Some(("all passed", Some(0), false))
        )
        .unwrap()
    );
    assert!(
        !doc.restore_suppressed_exec("reused-id", "execution-1", "cargo test", None)
            .unwrap()
    );
    let restored = doc.read_entries().unwrap().remove(0);
    assert_eq!(restored.id, entry.id);
    assert_eq!(restored.duration_ms, entry.duration_ms);
    assert!(matches!(&restored.parts[0], MessagePart::Tool {
        call: ToolCall::Exec { command }, privacy_suppressed: false, output: Some(output), exit_code: Some(0), resolved: true, ..
    } if command == "cargo test" && output == "all passed"));
}
