use zeron_proto::{TOOL_OUTPUT_CHUNK_BYTES, TOOL_OUTPUT_MAX_BYTES, ToolCall, ToolDiff, ToolOutputChunk};

use crate::run_journal::{JournalError, RunJournal, ToolOutputDecision};

#[derive(Debug, thiserror::Error)]
pub enum ToolOutputError {
    #[error("Only a command's output can be shown in full.")]
    NotACommand,
    #[error("This command has no output yet.")]
    NotFinished,
    #[error("This command's whole output isn't kept on the device that ran it.")]
    NotAvailable,
    #[error("That offset isn't inside the output.")]
    BadOffset,
    #[error(transparent)]
    Journal(#[from] JournalError),
}

pub fn journal_chat(doc_id: &str) -> &str {
    doc_id
        .split_once("--sub--")
        .map_or(doc_id, |(chat, _)| chat)
}

pub fn read(
    journal: &RunJournal,
    doc_id: &str,
    tool_id: &str,
    execution_key: &str,
    offset: u64,
) -> Result<ToolOutputChunk, ToolOutputError> {
    if execution_key.is_empty() {
        return Err(ToolOutputError::NotAvailable);
    }
    let chat = journal_chat(doc_id);
    let exchange = journal
        .tool_exchange_for_key(chat, tool_id, execution_key)?
        .ok_or(ToolOutputError::NotAvailable)?;
    let ToolCall::Exec { command } = &exchange.call else {
        return Err(ToolOutputError::NotACommand);
    };
    if zeron_proto::delegation::suppress_command_output(&exchange.call) {
        return Err(ToolOutputError::NotACommand);
    }
    let result = exchange.result.ok_or(ToolOutputError::NotFinished)?;
    if zeron_proto::delegation::cli_privacy_enabled() {
        match journal.tool_output_decision(chat, execution_key)? {
            Some(ToolOutputDecision::Allowed) => {}
            Some(ToolOutputDecision::Suppressed) => return Err(ToolOutputError::NotACommand),
            None => return Err(ToolOutputError::NotAvailable),
        }
    }
    let whole = result.output.as_deref().and_then(|output| {
        zeron_doc::command_output_end(command, output, usize::MAX, TOOL_OUTPUT_MAX_BYTES)
    });
    let (text, lines, trimmed) = match whole {
        Some(end) => (end.text, end.lines, end.truncated),
        None => (String::new(), 0, false),
    };
    let start = usize::try_from(offset).map_err(|_| ToolOutputError::BadOffset)?;
    if start > text.len() || !text.is_char_boundary(start) {
        return Err(ToolOutputError::BadOffset);
    }
    let mut end = (start + TOOL_OUTPUT_CHUNK_BYTES).min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    Ok(ToolOutputChunk {
        text: text[start..end].to_owned(),
        next_offset: end as u64,
        done: end == text.len(),
        bytes: text.len() as u64,
        lines,
        trimmed,
        exit_code: result.exit_code,
    })
}

/// What an edit changed, or would change while it waits for a yes. Only this device's journal has
/// it: the chat document, which every device gets, holds no file contents. At most
/// `zeron_harness::DIFF_TEXT_CAP` bytes of each side, which it then says. A `start_line` of 0 is a
/// place in the file nobody knows.
pub fn read_diff(
    journal: &RunJournal,
    doc_id: &str,
    tool_id: &str,
    execution_key: Option<&str>,
) -> Result<ToolDiff, ToolOutputError> {
    let chat = journal_chat(doc_id);
    let exchange = match execution_key.filter(|key| !key.is_empty()) {
        Some(key) => journal.tool_exchange_for_key(chat, tool_id, key)?,
        None => journal.tool_exchange(chat, tool_id)?,
    }
    .ok_or(ToolOutputError::NotAvailable)?;
    let pending = exchange.result.is_none();
    if let Some(diff) = exchange.result.and_then(|result| result.diff) {
        return bounded(diff);
    }
    let diff = |path: String, old: Option<&str>, new: &str| {
        zeron_harness::file_diff(path, old, new).ok_or(ToolOutputError::NotAvailable)
    };
    match exchange.call {
        ToolCall::EditFile { path, old_string, new_string: Some(new) } => {
            let old = old_string.unwrap_or_default();
            if pending
                && !old.is_empty()
                && let Some(whole) = current_text(&path)
                && whole.contains(&old)
            {
                // In more than one place, it is made in all of them: an edit of one has to say which.
                let changed = whole.replace(&old, &new);
                return diff(path, Some(&whole), &changed);
            }
            let mut change = diff(path, Some(&old), &new)?;
            change.start_line = Some(0);
            Ok(change)
        }
        ToolCall::WriteFile { path, content: Some(content) } => {
            let was = pending.then(|| current_text(&path)).flatten();
            diff(path, was.as_deref(), &content)
        }
        _ => Err(ToolOutputError::NotAvailable),
    }
}

fn bounded(diff: ToolDiff) -> Result<ToolDiff, ToolOutputError> {
    let most = zeron_harness::DIFF_TEXT_CAP;
    if diff.new_text.len() <= most && diff.old_text.as_ref().is_none_or(|old| old.len() <= most) {
        return Ok(diff);
    }
    let mut cut = zeron_harness::file_diff(diff.path, diff.old_text.as_deref(), &diff.new_text)
        .ok_or(ToolOutputError::NotAvailable)?;
    if let Some(start) = diff.start_line {
        cut.start_line = Some(start + cut.start_line.map_or(0, |line| line - 1));
    }
    cut.total_additions = diff.total_additions.or(cut.total_additions);
    cut.total_deletions = diff.total_deletions.or(cut.total_deletions);
    Ok(cut)
}

const CURRENT_TEXT_MOST: u64 = 1024 * 1024;

/// The file a waiting edit is about, as it is now.
fn current_text(path: &str) -> Option<String> {
    let path = std::path::Path::new(path);
    let meta = std::fs::metadata(path).ok()?;
    (path.is_absolute() && meta.is_file() && meta.len() <= CURRENT_TEXT_MOST)
        .then(|| std::fs::read_to_string(path).ok())
        .flatten()
}

#[cfg(test)]
mod tests {
    use super::*;
    use zeron_proto::{AgentEvent, DoneStatus};

    fn call(id: &str, call: ToolCall) -> AgentEvent {
        AgentEvent::ToolCall {
            id: id.into(),
            call,
        }
    }

    fn exec(id: &str, command: &str) -> AgentEvent {
        call(
            id,
            ToolCall::Exec {
                command: command.into(),
            },
        )
    }

    fn result(id: &str, output: &str, exit_code: Option<i32>) -> AgentEvent {
        AgentEvent::ToolResult {
            id: id.into(),
            is_error: exit_code.is_some_and(|c| c != 0),
            output: Some(output.into()),
            diff: None,
            preview_paths: Vec::new(),
            image_payloads: Vec::new(),
            exit_code,
        }
    }

    fn key_for(tool_id: &str) -> String {
        format!("exec-key-{tool_id}")
    }

    fn journal_raw(events: &[AgentEvent]) -> (tempfile::TempDir, RunJournal) {
        let dir = tempfile::tempdir().unwrap();
        let journal = RunJournal::open(dir.path()).unwrap();
        for event in events {
            let mut inner = event;
            while let AgentEvent::Subagent { event, .. } = inner {
                inner = event;
            }
            let key = match inner {
                AgentEvent::ToolCall { id, .. } | AgentEvent::ToolResult { id, .. } => {
                    Some(key_for(id))
                }
                _ => None,
            };
            journal
                .append_with_execution_key("chat-1", event, key.as_deref())
                .unwrap();
        }
        (dir, journal)
    }

    fn journal(events: &[AgentEvent]) -> (tempfile::TempDir, RunJournal) {
        let (dir, journal) = journal_raw(events);
        for event in events {
            let mut inner = event;
            while let AgentEvent::Subagent { event, .. } = inner {
                inner = event;
            }
            if let AgentEvent::ToolResult { id, .. } = inner {
                journal
                    .record_tool_output_decision("chat-1", &key_for(id), ToolOutputDecision::Allowed)
                    .unwrap();
            }
        }
        (dir, journal)
    }

    fn read_all(journal: &RunJournal, doc: &str, tool: &str) -> (String, ToolOutputChunk, usize) {
        let mut text = String::new();
        let mut offset = 0;
        let mut chunks = 0;
        let key = key_for(tool);
        loop {
            let chunk = read(journal, doc, tool, &key, offset).unwrap();
            chunks += 1;
            text.push_str(&chunk.text);
            offset = chunk.next_offset;
            if chunk.done {
                return (text, chunk, chunks);
            }
            assert!(chunks < 1000, "no end");
        }
    }

    #[test]
    fn a_commands_whole_output_round_trips_from_the_journal() {
        let output: String = (1..=300)
            .map(|i| format!("test case_{i} ... ok\n"))
            .collect();
        let (_dir, journal) = journal(&[
            exec("t1", "cargo test"),
            AgentEvent::TextDelta {
                text: "t1 is mentioned here".into(),
            },
            result("t1", &output, Some(0)),
            AgentEvent::Done {
                status: DoneStatus::Completed,
                result: None,
                error: None,
                session_id: None,
            },
        ]);
        let (text, last, chunks) = read_all(&journal, "chat-1", "t1");
        assert_eq!(chunks, 1);
        assert_eq!(text, output.trim_end());
        assert_eq!(last.lines, 300);
        assert_eq!(last.bytes, text.len() as u64);
        assert_eq!(last.exit_code, Some(0));
        assert!(!last.trimmed);
        let tail = zeron_doc::command_output_tail("cargo test", &output).unwrap();
        assert_eq!(tail.text.lines().count(), zeron_doc::COMMAND_TAIL_MAX_LINES);
        assert_eq!(tail.lines, last.lines);
    }

    #[test]
    fn the_newest_call_and_result_win_and_subagent_tools_are_found() {
        let (_dir, journal) = journal(&[
            exec("t1", "make"),
            result("t1", "first", Some(2)),
            exec("t1", "make all"),
            result("t1", "second", Some(0)),
            AgentEvent::Subagent {
                parent_tool_use_id: "spawn".into(),
                event: Box::new(exec("s1", "ls")),
            },
            AgentEvent::Subagent {
                parent_tool_use_id: "spawn".into(),
                event: Box::new(result("s1", "a.rs\nb.rs\n", Some(0))),
            },
        ]);
        let chunk = read(&journal, "chat-1", "t1", &key_for("t1"), 0).unwrap();
        assert_eq!((chunk.text.as_str(), chunk.exit_code), ("second", Some(0)));
        let chunk = read(&journal, "chat-1--sub--spawn", "s1", &key_for("s1"), 0).unwrap();
        assert_eq!(chunk.text, "a.rs\nb.rs");
        assert_eq!(journal_chat("chat-1--sub--spawn--sub--x"), "chat-1");
    }

    #[test]
    fn the_output_is_redacted_before_it_leaves_the_host() {
        let output = "cloning https://bob:hunter2@example.com/repo.git\n\
                      GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789\n\
                      curl -H 'Authorization: Bearer sk-ant-api03-abcdefghijklmnop'\n\
                      -----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----\n\
                      done\n";
        let (_dir, journal) = journal(&[exec("t1", "./deploy.sh"), result("t1", output, Some(0))]);
        let (text, _, _) = read_all(&journal, "chat-1", "t1");
        for secret in ["hunter2", "ghp_abcdef", "sk-ant-api03", "b3BlbnNzaC1rZXkt"] {
            assert!(!text.contains(secret), "{secret} survived: {text}");
        }
        assert!(text.contains("[private key redacted]"), "{text}");
        assert!(text.ends_with("done"));
        assert_eq!(
            text,
            zeron_proto::redact::redact_command_output(output).trim_end()
        );
    }

    #[test]
    fn a_command_that_prints_secrets_answers_only_the_withheld_note() {
        let (_dir, journal) = journal(&[
            exec("t1", "/usr/bin/zsh -lc 'cat .env.local'"),
            result(
                "t1",
                "STRIPE_KEY=sk_live_abc\nDB=postgres://u:p@h/db\n",
                Some(0),
            ),
        ]);
        let chunk = read(&journal, "chat-1", "t1", &key_for("t1"), 0).unwrap();
        assert_eq!(chunk.text, zeron_proto::redact::SECRET_OUTPUT_WITHHELD);
        assert!(chunk.done && !chunk.trimmed);
        assert_eq!(chunk.exit_code, Some(0));
    }

    #[test]
    fn another_tools_output_is_refused() {
        let (_dir, journal) = journal(&[
            call(
                "r1",
                ToolCall::ReadFile {
                    path: "/w/.env".into(),
                },
            ),
            result("r1", "SECRET=1", None),
        ]);
        assert!(matches!(
            read(&journal, "chat-1", "r1", &key_for("r1"), 0),
            Err(ToolOutputError::NotACommand)
        ));
    }

    #[test]
    fn a_big_output_comes_in_chunks_ending_on_characters_and_keeps_its_last_megabyte() {
        let line = format!("{}\n", "é ".repeat(60));
        let output = line.repeat(TOOL_OUTPUT_MAX_BYTES / line.len() + 500);
        let (_dir, journal) = journal(&[exec("t1", "yes é"), result("t1", &output, Some(0))]);
        let first = read(&journal, "chat-1", "t1", &key_for("t1"), 0).unwrap();
        assert!(!first.done && first.text.len() <= TOOL_OUTPUT_CHUNK_BYTES);
        let (text, last, chunks) = read_all(&journal, "chat-1", "t1");
        assert!(last.trimmed);
        assert!(text.len() <= TOOL_OUTPUT_MAX_BYTES);
        assert_eq!(last.bytes, text.len() as u64);
        assert!(text.starts_with("é "), "starts on a whole line");
        assert!(output.trim_end().ends_with(&text));
        assert!(chunks >= text.len().div_ceil(TOOL_OUTPUT_CHUNK_BYTES));
        assert!(matches!(
            read(&journal, "chat-1", "t1", &key_for("t1"), 1),
            Err(ToolOutputError::BadOffset)
        ));
        assert!(matches!(
            read(&journal, "chat-1", "t1", &key_for("t1"), last.bytes + 1),
            Err(ToolOutputError::BadOffset)
        ));
    }

    #[test]
    fn a_missing_journal_or_call_or_result_says_so() {
        let (_dir, journal) = journal(&[exec("t1", "sleep 100")]);
        assert!(matches!(
            read(&journal, "old-chat", "t1", &key_for("t1"), 0),
            Err(ToolOutputError::NotAvailable)
        ));
        assert!(matches!(
            read(&journal, "chat-1", "t9", &key_for("t9"), 0),
            Err(ToolOutputError::NotAvailable)
        ));
        assert!(matches!(
            read(&journal, "chat-1", "t1", &key_for("t1"), 0),
            Err(ToolOutputError::NotFinished)
        ));
        assert_eq!(
            ToolOutputError::NotAvailable.to_string(),
            "This command's whole output isn't kept on the device that ran it."
        );
    }

    #[test]
    fn a_command_that_printed_nothing_answers_empty_and_done() {
        let (_dir, journal) = journal(&[exec("t1", "true"), result("t1", "  \n", Some(0))]);
        let chunk = read(&journal, "chat-1", "t1", &key_for("t1"), 0).unwrap();
        assert!(chunk.text.is_empty() && chunk.done);
        assert_eq!((chunk.bytes, chunk.lines), (0, 0));
    }

    #[test]
    fn zeron_cli_commands_allow_redacted_full_output_reads() {
        let (_dir, journal) = journal(&[
            exec("t1", r#"zeron tool call list_devices"#),
            result(
                "t1",
                "ubuntu-xeon online\nAuthorization: Bearer sk-secret-123456\n",
                Some(0),
            ),
        ]);
        let chunk = read(&journal, "chat-1", "t1", &key_for("t1"), 0).unwrap();
        assert!(chunk.text.contains("ubuntu-xeon online"), "{}", chunk.text);
        assert!(!chunk.text.contains("sk-secret-123456"), "{}", chunk.text);
        assert_eq!(chunk.exit_code, Some(0));
    }

    #[test]
    fn zeron_delegation_exec_stays_suppressed_even_when_journal_allowed() {
        let (_dir, journal) = journal(&[
            exec(
                "t1",
                r#"zeron tool call send_message '{"chat":"c1","message":"private body"}'"#,
            ),
            result("t1", "PRIVATE_DELEGATION_RESULT", Some(0)),
            exec(
                "t2",
                r#"bash -c 'zeron tool call create_chat "{\"prompt\":\"secret task\"}"'"#,
            ),
            result("t2", "PRIVATE_WRAPPED_RESULT", Some(0)),
        ]);
        assert!(matches!(
            read(&journal, "chat-1", "t1", &key_for("t1"), 0),
            Err(ToolOutputError::NotACommand)
        ));
        assert!(matches!(
            read(&journal, "chat-1", "t2", &key_for("t2"), 0),
            Err(ToolOutputError::NotACommand)
        ));
    }

    #[test]
    fn pending_suppressed_and_corrupt_decisions_fail_closed() {
        let (dir, journal) = journal_raw(&[
            exec("t-pending", "./opaque-wrapper.sh"),
            result("t-pending", "PRIVATE_WRAPPER_OUTPUT", Some(0)),
        ]);
        let k_pending = key_for("t-pending");
        assert!(matches!(
            read(&journal, "chat-1", "t-pending", &k_pending, 0),
            Err(ToolOutputError::NotAvailable)
        ));

        journal
            .record_tool_output_decision("chat-1", &k_pending, ToolOutputDecision::Suppressed)
            .unwrap();
        assert!(matches!(
            read(&journal, "chat-1", "t-pending", &k_pending, 0),
            Err(ToolOutputError::NotACommand)
        ));

        let k_mono = key_for("t-mono");
        journal
            .append_with_execution_key("chat-1", &exec("t-mono", "./earlier.sh"), Some(&k_mono))
            .unwrap();
        journal
            .append_with_execution_key(
                "chat-1",
                &result("t-mono", "EARLIER_SECRET", Some(0)),
                Some(&k_mono),
            )
            .unwrap();
        journal
            .record_tool_output_decision("chat-1", &k_mono, ToolOutputDecision::Allowed)
            .unwrap();
        assert!(read(&journal, "chat-1", "t-mono", &k_mono, 0).is_ok());
        journal
            .record_tool_output_decision("chat-1", &k_mono, ToolOutputDecision::Suppressed)
            .unwrap();
        assert!(matches!(
            read(&journal, "chat-1", "t-mono", &k_mono, 0),
            Err(ToolOutputError::NotACommand)
        ));

        std::fs::write(dir.path().join("chat-1.tool-policy"), "{corrupt\n").unwrap();
        assert!(matches!(
            read(&journal, "chat-1", "t-mono", &k_mono, 0),
            Err(ToolOutputError::Journal(_))
        ));
    }

    fn edit(id: &str, path: &str, old: &str, new: &str) -> AgentEvent {
        call(id, ToolCall::EditFile { path: path.into(), old_string: Some(old.into()), new_string: Some(new.into()) })
    }

    fn edited(id: &str, diff: Option<ToolDiff>) -> AgentEvent {
        AgentEvent::ToolResult {
            id: id.into(),
            is_error: false,
            output: None,
            diff,
            preview_paths: Vec::new(),
            image_payloads: Vec::new(),
            exit_code: None,
        }
    }

    #[test]
    fn an_edit_s_change_comes_from_the_journal() {
        let made = zeron_harness::file_diff("/w/a.rs".into(), Some("1\n2\n3\n4\n5\nold\n"), "1\n2\n3\n4\n5\nnew\n");
        let (_dir, journal) = journal_raw(&[
            edit("e1", "/w/a.rs", "old", "new"),
            edited("e1", made.clone()),
            edit("e2", "/w/b.rs", "before", "after"),
            edited("e2", None),
            call("w1", ToolCall::WriteFile { path: "/w/c.rs".into(), content: Some("all new\n".into()) }),
            edited("w1", None),
            AgentEvent::Subagent { parent_tool_use_id: "spawn".into(), event: Box::new(edit("s1", "/w/d.rs", "x", "y")) },
            exec("t1", "make"),
            call("p1", ToolCall::ApplyPatch { path: Some("/w/e.rs".into()) }),
        ]);
        let diff = read_diff(&journal, "chat-1", "e1", Some(&key_for("e1"))).unwrap();
        assert_eq!((Some(&diff), diff.start_line), (made.as_ref(), None), "a small file, whole");
        let diff = read_diff(&journal, "chat-1", "e2", None).unwrap();
        assert_eq!((diff.old_text.as_deref(), diff.new_text.as_str(), diff.start_line), (Some("before"), "after", Some(0)));
        let diff = read_diff(&journal, "chat-1", "w1", None).unwrap();
        assert_eq!((diff.old_text, diff.new_text.as_str()), (None, "all new\n"));
        assert_eq!(read_diff(&journal, "chat-1--sub--spawn", "s1", Some("")).unwrap().new_text, "y");
        for (chat, tool, key) in [
            ("chat-1", "t1", None),
            ("chat-1", "p1", None),
            ("chat-1", "nope", None),
            ("chat-1", "e1", Some("another run's")),
            ("a-chat-of-another-device", "e1", None),
        ] {
            assert!(matches!(read_diff(&journal, chat, tool, key), Err(ToolOutputError::NotAvailable)), "{chat}/{tool}");
        }
    }

    #[test]
    fn an_edit_waiting_for_a_yes_is_shown_in_its_file() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("a.rs");
        let path = file.to_str().unwrap();
        std::fs::write(&file, "1\n2\n3\n4\n5\nlet a = 1;\n7\n").unwrap();
        let (_dir, journal) = journal_raw(&[
            edit("e1", path, "a = 1", "a = 2"),
            edit("gone", "/nowhere/a.rs", "a = 1", "a = 2"),
            edit("folder", dir.path().to_str().unwrap(), "a = 1", "a = 2"),
            edit("moved", path, "not in it", "a = 2"),
            call("w1", ToolCall::WriteFile { path: path.into(), content: Some("1\n2\n".into()) }),
        ]);
        let diff = read_diff(&journal, "chat-1", "e1", None).unwrap();
        assert_eq!(diff.old_text.as_deref(), Some("1\n2\n3\n4\n5\nlet a = 1;\n7\n"));
        assert_eq!((diff.new_text.as_str(), diff.start_line), ("1\n2\n3\n4\n5\nlet a = 2;\n7\n", None));
        std::fs::write(&file, "let a = 1;\nlet b = a = 1;\n").unwrap();
        let diff = read_diff(&journal, "chat-1", "e1", None).unwrap();
        assert_eq!(diff.new_text, "let a = 2;\nlet b = a = 2;\n", "everywhere it would be made");
        for id in ["gone", "folder", "moved"] {
            assert_eq!(read_diff(&journal, "chat-1", id, None).unwrap().start_line, Some(0), "{id}");
        }
        let over = read_diff(&journal, "chat-1", "w1", None).unwrap();
        assert!(over.old_text.is_some_and(|old| old.contains("let b = a")), "what it would write over");
    }

    #[test]
    fn a_big_change_is_cut_and_says_so() {
        let most = zeron_harness::DIFF_TEXT_CAP;
        let old = "old line of the file\n".repeat(most / 10);
        let new = "new line of the file\n".repeat(most / 10);
        let raw = ToolDiff {
            path: "/w/a.rs".into(),
            old_text: Some(old.clone()),
            new_text: new.clone(),
            start_line: Some(5),
            truncated: false,
            total_additions: None,
            total_deletions: None,
        };
        let (_dir, journal) = journal_raw(&[
            edit("input", "/w/a.rs", &old, &new),
            edit("result", "/w/a.rs", "", ""),
            edited("result", Some(raw)),
        ]);
        for id in ["input", "result"] {
            let diff = read_diff(&journal, "chat-1", id, None).unwrap();
            assert!(diff.truncated, "{id}");
            assert!(diff.new_text.len() <= most && diff.old_text.as_ref().unwrap().len() <= most, "{id}");
            assert_eq!(diff.total_additions, Some((most / 10) as u64), "{id}");
        }
        assert_eq!(read_diff(&journal, "chat-1", "result", None).unwrap().start_line, Some(5));
    }

    #[test]
    fn reused_tool_id_across_subagents_and_runs_requires_matching_execution_key() {
        let dir = tempfile::tempdir().unwrap();
        let journal = RunJournal::open(dir.path()).unwrap();

        journal
            .append_with_execution_key(
                "chat-1",
                &AgentEvent::Subagent {
                    parent_tool_use_id: "sub-a".into(),
                    event: Box::new(exec("call_1", "echo from-sub-a")),
                },
                Some("key-sub-a"),
            )
            .unwrap();
        journal
            .append_with_execution_key(
                "chat-1",
                &AgentEvent::Subagent {
                    parent_tool_use_id: "sub-a".into(),
                    event: Box::new(result("call_1", "PUBLIC_SUB_A", Some(0))),
                },
                Some("key-sub-a"),
            )
            .unwrap();
        journal
            .record_tool_output_decision("chat-1", "key-sub-a", ToolOutputDecision::Allowed)
            .unwrap();

        journal
            .append_with_execution_key(
                "chat-1",
                &AgentEvent::Subagent {
                    parent_tool_use_id: "sub-b".into(),
                    event: Box::new(exec("call_1", "./opaque-sub-b.sh")),
                },
                Some("key-sub-b"),
            )
            .unwrap();
        journal
            .append_with_execution_key(
                "chat-1",
                &AgentEvent::Subagent {
                    parent_tool_use_id: "sub-b".into(),
                    event: Box::new(result("call_1", "PRIVATE_SUB_B_SECRET", Some(0))),
                },
                Some("key-sub-b"),
            )
            .unwrap();

        let chunk_a = read(&journal, "chat-1--sub--sub-a", "call_1", "key-sub-a", 0).unwrap();
        assert_eq!(chunk_a.text, "PUBLIC_SUB_A");

        assert!(matches!(
            read(&journal, "chat-1--sub--sub-b", "call_1", "key-sub-b", 0),
            Err(ToolOutputError::NotAvailable)
        ));

        assert!(matches!(
            read(&journal, "chat-1--sub--sub-b", "call_1", "", 0),
            Err(ToolOutputError::NotAvailable)
        ));
    }
}
