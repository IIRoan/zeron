use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::sync::mpsc;

use crate::tools::Tools;

const PROTOCOL_VERSIONS: [&str; 3] = ["2025-06-18", "2025-03-26", "2024-11-05"];
const LATEST_PROTOCOL: &str = "2025-06-18";

const INSTRUCTIONS: &str = "\
When a task needs a web page, open a browser tab of your own with browser_new_tab: it has \
none of the person's logins. To use a tab of theirs (browser_list_tabs), they must first turn \
on its bot button. Use \
browser_snapshot for current element refs, browser_wait after navigation, and \
browser_screenshot to inspect the rendered page. Refresh a snapshot after a stale \
ref error. A timeout can occur after an action took effect; inspect before retrying.\n\
\n\
For a new project worktree call `worktree_create` with a base ref (`HEAD` is your own checkout). Use the returned \
`projectId` as `project`, `path` as `cwd` and `branch` as `branch` for `create_chat`. For a quick checkout to build, \
compare or review pass `temporary: true`; for another project pass `project`. Don't run `git worktree add` or clone \
a project into another folder unless the user explicitly asks.\n\n\
When service tools are available, call service_list to find configured services \
and databases in your chat's project and checkout. Use their ids with service_status, \
service_start, service_restart and service_stop. You can control these directly. \
Use service_add to add a service or database, or service_update with a listed id \
and only the fields to change. service_list with includeConfig:true shows editable \
configuration. Saving does not start or restart anything; service_restart applies \
new settings to a running process. \
Databases are shared across project checkouts; app services respect the project's \
checkout mode. Check status and database readiness after an action; after a timeout \
or lost connection inspect status before retrying.\n\
\n\
When the chat's project is connected to a Windows VM (vm_status says so), call vm_start \
before the other vm tools. vm_exec runs PowerShell there and returns its output; a program \
with a window needs vm_launch. vm_diagnostics reads the VM's health (processes, ports, recent errors) \
in one call. vm_screenshot shows the screen and vm_input clicks and types \
on it, in screenshot pixels. The VM has its own disk, and its localhost reaches only the \
ports vm_status lists.\n\
\n\
Zeron runs coding agents in chats, each on a device and optionally in a project there. \
These tools find devices, projects, harnesses, models and chats; create chats to delegate \
work to, on any connected provider (not only your own); and message, wait on, read and \
answer them, on any of the person's devices. `run_command` runs shell commands on any online \
device as your own shell tool does here. Chats are named by id, unique id prefix, or exact \
title; `whoami` gives yours. \
For parallel work, start every chat before waiting on any: `create_chats` or `send_messages` \
(or `wait: false`, then `wait_for_turn`).\n\
\n\
Where `show_visual` is offered and a chart, table, diagram, dashboard, or 3D view would say \
more than prose, show one with it before your final reply, and don't restate it there. Show \
an image file with `show_image`.";

const WAITS_ON_BACKGROUND: &str = "\n\n\
Before ending a turn while background work you'll come back to is still running (tests, a \
build), call `wait_on_background` with its task id; never for a dev server or a watcher.";

const PARALLEL: &str = "For parallel work, start every chat before waiting on any: `create_chats` or `send_messages` \
(or `wait: false`, then `wait_for_turn`).";
const DELEGATES: &str = "Work you delegate runs in the background: put a whole task in `create_chat`'s (or, for several \
at once, `create_chats`') `prompt`, carry on, and when there is nothing else to do, end your turn. Your chat reads as \
waiting and Zeron wakes you with the results in one message; don't wait for them or poll. Work with your own child \
chats. Start a standalone chat, or act on a chat that isn't your child (`peer: true`), only when the person asks or \
there is no other way.";
const LEAD: &str = "Another chat delegated this work to you as a team lead. Your final reply goes back to it automatically. You may create subagents with a prompt in this folder, sharing the team's agent and time limits. They cannot delegate further. End your turn to be woken with their results.";
const DELEGATE: &str = "Another chat delegated this work to you: your final reply goes back to it as your result, by \
itself, so make that reply complete, and don't message the other chat to report. Ask a question only if you can't go on.";

const SIDE_CHATS_ONLY: &str = "\n\n\
Your own subagent tools are turned off in Zeron's settings: where you would start a \
subagent, delegate through Zeron chats instead, with `create_chats` (or `create_chat`).";

pub fn cli_instructions(
    waits: bool,
    side_chats_only: bool,
    delegation: crate::Delegation,
    external_servers: &[String],
    sandboxed_bridge: bool,
    allow_external_pool_calls: bool,
) -> String {
    let mut out = if sandboxed_bridge {
        if allow_external_pool_calls {
            String::from(
                "You are running in a Zeron chat (your sandboxed shell cannot reach Zeron's loopback endpoint directly). \
                 Use the two Zeron MCP tools `zeron_discover` and `zeron_call` for Zeron tools (chats, devices, projects, remote commands, visuals, images, themes, plugins) and connected external MCP servers:\n\
                 - `zeron_discover` with `{ \"kind\": \"zeron\", \"search\"?, \"tool\"? }` — list Zeron tools or fetch one tool's full schema (fetch `show_visual` before using it)\n\
                 - `zeron_call` with `{ \"kind\": \"zeron\", \"tool\": \"<name>\", \"arguments\": {...} }` — run a Zeron tool as this chat (e.g. `{\"tool\":\"whoami\"}`)\n\
                 - `zeron_discover` / `zeron_call` with `{ \"kind\": \"mcp\", \"server\"?, \"tool\"?, \"arguments\"? }` — discover and call external MCP server tools\n\
                 Chats are named by id, unique id prefix, or exact title; `whoami` gives yours. \
                 Show charts, tables, diagrams, dashboards, or 3D views with `show_visual` (inspect its schema first) and image files with `show_image`, before your final reply. \
                 The legacy `zeron` MCP tools (`mcp__zeron__*`) have been replaced by `zeron_discover` and `zeron_call` above — the server has not disconnected.",
            )
        } else {
            String::from(
                "You are running in a Zeron chat (your sandboxed shell cannot reach Zeron's loopback endpoint directly). \
                 Use the two Zeron MCP tools `zeron_discover` and `zeron_call` for Zeron's own tools (chats, devices, projects, remote commands, visuals, images, themes, plugins):\n\
                 - `zeron_discover` with `{ \"kind\": \"zeron\", \"search\"?, \"tool\"? }` — list Zeron tools or fetch one tool's full schema (fetch `show_visual` before using it)\n\
                 - `zeron_call` with `{ \"kind\": \"zeron\", \"tool\": \"<name>\", \"arguments\": {...} }` — run a Zeron tool as this chat (e.g. `{\"tool\":\"whoami\"}`)\n\
                 Connected external MCP servers are attached directly as approval-gated MCP tools — call those tools directly rather than through `zeron_call`.\n\
                 Chats are named by id, unique id prefix, or exact title; `whoami` gives yours. \
                 Show charts, tables, diagrams, dashboards, or 3D views with `show_visual` (inspect its schema first) and image files with `show_image`, before your final reply. \
                 The legacy `zeron` MCP tools (`mcp__zeron__*`) have been replaced by `zeron_discover` and `zeron_call` above — the server has not disconnected.",
            )
        }
    } else {
        String::from(
            "You are running in a Zeron chat. Use the `zeron` CLI in your shell for Zeron tools (chats, devices, projects, remote commands, visuals, images, themes, plugins) and connected external MCP servers — fast and stateless, automatically authenticated as this chat:\n\
             - `zeron tool list [--search <q>]` — list available Zeron tools\n\
             - `zeron tool schema <name>` — inspect a tool's full schema and guide (run before `show_visual`)\n\
             - `zeron tool call <name> --stdin` (preferred for prompts, messages, scripts, or sensitive payloads via heredoc/pipe) or `zeron tool call <name> '<json>'` for tiny calls (e.g. `zeron tool call whoami`)\n\
             - `zeron mcp servers` / `zeron mcp tools [server] [--search <q>]` / `zeron mcp schema <server> <tool>` / `zeron mcp call <server> <tool> --stdin` — discover and call external MCP server tools\n\
             Chats are named by id, unique id prefix, or exact title; `whoami` gives yours. \
             Show charts, tables, diagrams, dashboards, or 3D views with `show_visual` (inspect its schema first) and image files with `show_image`, before your final reply. \
             To see or use a web page (a dev server's too), open a browser tab of your own with `browser_new_tab`, then `browser_wait`, `browser_snapshot`, `browser_click` or `browser_screenshot`; it has none of the person's logins. \
             The legacy `zeron` MCP server (`mcp__zeron__*` tools) has been replaced by the `zeron` CLI above — it has not disconnected. If earlier turns in this chat called `zeron` MCP tools, run `zeron tool ...` or `zeron mcp ...` in your shell instead.",
        )
    };
    out.push_str("\n\nFor new project worktrees use `worktree_create` with a base ref (`HEAD` is your own checkout). Zeron manages the folder, branch and setup. For a quick checkout to build, compare or review pass `temporary: true`; for another project pass `project`. Never run `git worktree add` or clone a project into another folder unless the user explicitly requests it. For a new chat pass the returned `projectId` as `project`, `path` as `cwd` and `branch` as `branch` to `create_chat`.");
    if !external_servers.is_empty() {
        out.push_str("\n\nConnected external MCP servers: ");
        out.push_str(&external_servers.join(", "));
        out.push('.');
    }
    match delegation {
        crate::Delegation::Off => {}
        crate::Delegation::Parent => {
            out.push_str("\n\n");
            out.push_str(DELEGATES);
        }
        crate::Delegation::Lead => {
            out.push_str("\n\n");
            out.push_str(LEAD);
        }
        crate::Delegation::Child => {
            out.push_str("\n\n");
            out.push_str(DELEGATE);
        }
    }
    if waits {
        out.push_str("\n\nBefore ending a turn while background work you'll come back to is still running (tests, a build, a long check), call `wait_on_background` with its task id");
        if sandboxed_bridge {
            out.push_str(" (`zeron_call { tool: \"wait_on_background\", arguments: { task_ids: [...] } }`)");
        } else {
            out.push_str(" (`zeron tool call wait_on_background '{\"task_ids\":[...]}'`)");
        }
        out.push_str(" so this chat reads as waiting rather than finished; never for a dev server or a watcher.");
    }
    if side_chats_only {
        out.push_str(SIDE_CHATS_ONLY);
    }
    out
}

pub(crate) fn instructions_for_mode(
    waits: bool,
    side_chats_only: bool,
    delegation: crate::Delegation,
    external_servers: &[String],
    compact_bridge: bool,
    allow_external_pool_calls: bool,
) -> std::borrow::Cow<'static, str> {
    if compact_bridge {
        cli_instructions(
            waits,
            side_chats_only,
            delegation,
            external_servers,
            true,
            allow_external_pool_calls,
        )
        .into()
    } else if allow_external_pool_calls {
        instructions(waits, side_chats_only, delegation, external_servers)
    } else {
        instructions(waits, side_chats_only, delegation, &[])
    }
}

pub(crate) fn instructions(
    waits: bool,
    side_chats_only: bool,
    delegation: crate::Delegation,
    external_servers: &[String],
) -> std::borrow::Cow<'static, str> {
    let parallel = match delegation {
        crate::Delegation::Off => PARALLEL,
        crate::Delegation::Parent => DELEGATES,
        crate::Delegation::Lead => LEAD,
        crate::Delegation::Child => DELEGATE,
    };
    if !waits
        && !side_chats_only
        && delegation == crate::Delegation::Off
        && external_servers.is_empty()
    {
        return INSTRUCTIONS.into();
    }
    let waits = if waits { WAITS_ON_BACKGROUND } else { "" };
    let side_chats = if side_chats_only { SIDE_CHATS_ONLY } else { "" };
    let external = if external_servers.is_empty() {
        String::new()
    } else {
        format!(
            "\n\nConnected external MCP servers: {}.\n\
             Use the `zeron` CLI in your shell for external MCP tools (fast, stateless): \
             `zeron mcp tools [server] [--search <q>]`, `zeron mcp schema <server> <tool>`, \
             `zeron mcp call <server> <tool> '<json>'`. \
             Without shell access, use `mcp_tools` and `mcp_call`.",
            external_servers.join(", ")
        )
    };
    let base = INSTRUCTIONS.replace(PARALLEL, parallel);
    format!("{base}{waits}{side_chats}{external}").into()
}

const PROGRESS_EVERY: Duration = Duration::from_secs(30);

const MAX_REPLY_BYTES: usize = 8 * 1024 * 1024;
pub(crate) const MAX_JSONRPC_ID_BYTES: usize = 1024;

pub(crate) fn validate_jsonrpc_id(id: &Value) -> bool {
    matches!(id, Value::Null | Value::Number(_) | Value::String(_))
        && serde_json::to_vec(id).is_ok_and(|bytes| bytes.len() <= MAX_JSONRPC_ID_BYTES)
}

type InFlight = Arc<Mutex<HashMap<String, tokio::task::AbortHandle>>>;

const PARSE_ERROR: i64 = -32700;
const INVALID_REQUEST: i64 = -32600;
const METHOD_NOT_FOUND: i64 = -32601;
const INVALID_PARAMS: i64 = -32602;

pub async fn serve_stdio(tools: Arc<Tools>) -> anyhow::Result<()> {
    let (out_tx, mut out_rx) = mpsc::channel::<String>(64);
    let list_watch = spawn_tool_list_watch(tools.clone(), out_tx.clone());
    let writer = tokio::spawn(async move {
        let mut stdout = tokio::io::stdout();
        while let Some(line) = out_rx.recv().await {
            if stdout.write_all(line.as_bytes()).await.is_err()
                || stdout.write_all(b"\n").await.is_err()
                || stdout.flush().await.is_err()
            {
                break;
            }
        }
    });

    let in_flight = InFlight::default();
    let mut stdin = BufReader::new(tokio::io::stdin());
    let mut buf = Vec::new();
    loop {
        buf.clear();
        match stdin.read_until(b'\n', &mut buf).await {
            Ok(0) => break,
            Ok(_) => {}
            Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(err) => {
                tracing::warn!(error = %err, "mcp: stdin failed");
                break;
            }
        }
        let line = String::from_utf8_lossy(&buf);
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let message: Value = match serde_json::from_str(line) {
            Ok(value) => value,
            Err(err) => {
                let _ = out_tx
                    .send(
                        error_response(Value::Null, PARSE_ERROR, &format!("parse error: {err}"))
                            .to_string(),
                    )
                    .await;
                continue;
            }
        };
        let Some(response) = route(&tools, message, &out_tx, &in_flight) else {
            continue;
        };
        let _ = out_tx.send(response.to_string()).await;
    }
    list_watch.abort();
    let _ = list_watch.await;
    drop(out_tx);
    let _ = writer.await;
    Ok(())
}

fn list_changed_notification() -> Value {
    json!({ "jsonrpc": "2.0", "method": "notifications/tools/list_changed" })
}

fn spawn_tool_list_watch(
    tools: Arc<Tools>,
    out: mpsc::Sender<String>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let (changed_tx, mut changed) = mpsc::channel::<()>(1);
        let watch = tools.watch_plugin_tools(changed_tx);
        let forward = async {
            while changed.recv().await.is_some() {
                if out
                    .send(list_changed_notification().to_string())
                    .await
                    .is_err()
                {
                    break;
                }
            }
        };
        tokio::join!(watch, forward);
    })
}

fn route(
    tools: &Arc<Tools>,
    message: Value,
    out: &mpsc::Sender<String>,
    in_flight: &InFlight,
) -> Option<Value> {
    let Some(object) = message.as_object() else {
        return Some(error_response(
            Value::Null,
            INVALID_REQUEST,
            "expected a JSON-RPC object",
        ));
    };
    let id = object.get("id").cloned();
    let method = object
        .get("method")
        .and_then(Value::as_str)
        .map(str::to_owned);
    let params = object.get("params").cloned().unwrap_or(Value::Null);
    match (id, method) {
        (Some(id), Some(method)) => {
            if !validate_jsonrpc_id(&id) {
                return Some(error_response(
                    Value::Null,
                    INVALID_REQUEST,
                    "invalid or oversized JSON-RPC id",
                ));
            }
            let tools = tools.clone();
            let out = out.clone();
            let key = id.to_string();
            let token = params
                .get("_meta")
                .and_then(|meta| meta.get("progressToken"))
                .cloned();
            let registry = in_flight.clone();
            let done_key = key.clone();
            let mut requests = lock(in_flight);
            let task = tokio::spawn(async move {
                let progress = token.map(|token| spawn_progress(token, out.clone()));
                let response = handle_request(&tools, id, &method, params).await;
                if let Some(progress) = progress {
                    progress.abort();
                }
                let _ = out.send(cap_reply(response).to_string()).await;
                lock(&registry).remove(&done_key);
            });
            requests.insert(key, task.abort_handle());
            None
        }
        (None, Some(method)) if method == "notifications/cancelled" => {
            let key = params.get("requestId").map(Value::to_string);
            if let Some(task) = key.and_then(|key| lock(in_flight).remove(&key)) {
                task.abort();
            }
            None
        }
        (None, Some(method)) => {
            tracing::debug!(method, "mcp: notification");
            None
        }
        (Some(_), None) => None,
        (None, None) => Some(error_response(
            Value::Null,
            INVALID_REQUEST,
            "missing method",
        )),
    }
}

pub async fn handle_request(tools: &Tools, id: Value, method: &str, params: Value) -> Value {
    handle_request_with_options(tools, id, method, params, false).await
}

pub async fn handle_request_with_options(
    tools: &Tools,
    id: Value,
    method: &str,
    params: Value,
    full_tool_list: bool,
) -> Value {
    handle_request_with_context(tools, id, method, params, full_tool_list, None).await
}

pub(crate) async fn handle_request_with_context(
    tools: &Tools,
    id: Value,
    method: &str,
    params: Value,
    full_tool_list: bool,
    peer_pid: Option<u32>,
) -> Value {
    match method {
        "initialize" => {
            let requested = params
                .get("protocolVersion")
                .and_then(Value::as_str)
                .unwrap_or(LATEST_PROTOCOL);
            let version = if PROTOCOL_VERSIONS.contains(&requested) {
                requested
            } else {
                LATEST_PROTOCOL
            };
            ok_response(
                id,
                json!({
                    "protocolVersion": version,
                    "capabilities": { "tools": { "listChanged": true } },
                    "serverInfo": {
                        "name": "zeron",
                        "version": env!("CARGO_PKG_VERSION"),
                    },
                    "instructions": instructions_for_mode(
                        tools.waits_on_background(),
                        tools.side_chats_only(),
                        tools.delegation(),
                        &tools.external_server_names(),
                        tools.is_compact_bridge(),
                        tools.allows_external_pool_calls(),
                    ),
                }),
            )
        }
        "ping" => ok_response(id, json!({})),
        "tools/list" => match tools.list_for_mcp_with_source(full_tool_list, peer_pid).await {
            Ok(listed) => ok_response(id, json!({ "tools": listed })),
            Err(message) => error_response(id, INVALID_REQUEST, &message),
        },
        "tools/call" => {
            let Some(name) = params.get("name").and_then(Value::as_str) else {
                return error_response(id, INVALID_PARAMS, "tools/call needs a tool name");
            };
            if !tools.has(name) && !crate::tools::is_plugin_tool_name(name) {
                return error_response(id, INVALID_PARAMS, &format!("unknown tool: {name}"));
            }
            let arguments = params
                .get("arguments")
                .cloned()
                .unwrap_or_else(|| json!({}));
            match tools
                .call_mcp_with_source(name, arguments, full_tool_list, peer_pid)
                .await
            {
                Ok(crate::tools::ToolOutcome::Value(value)) => ok_response(
                    id,
                    json!({
                        "content": [{ "type": "text", "text": pretty(&value) }],
                        "structuredContent": wrap_structured(value),
                        "isError": false,
                    }),
                ),
                Ok(crate::tools::ToolOutcome::Raw(raw)) => {
                    let mut result = serde_json::Map::new();
                    result.insert("content".into(), Value::Array(raw.content));
                    if let Some(structured) = raw.structured_content {
                        result.insert("structuredContent".into(), wrap_structured(structured));
                    }
                    result.insert("isError".into(), Value::Bool(raw.is_error));
                    ok_response(id, Value::Object(result))
                }
                Err(message) => ok_response(
                    id,
                    json!({
                        "content": [{ "type": "text", "text": message }],
                        "isError": true,
                    }),
                ),
            }
        }
        "resources/list" => ok_response(id, json!({ "resources": [] })),
        "prompts/list" => ok_response(id, json!({ "prompts": [] })),
        other => error_response(id, METHOD_NOT_FOUND, &format!("unknown method: {other}")),
    }
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn spawn_progress(token: Value, out: mpsc::Sender<String>) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let mut beat = 0u64;
        loop {
            tokio::time::sleep(PROGRESS_EVERY).await;
            beat += 1;
            let note = json!({
                "jsonrpc": "2.0",
                "method": "notifications/progress",
                "params": { "progressToken": token, "progress": beat, "message": "still working" },
            });
            if out.send(note.to_string()).await.is_err() {
                return;
            }
        }
    })
}

pub(crate) fn cap_reply(mut response: Value) -> Value {
    let encoded_len = |v: &Value| serde_json::to_vec(v).map(|b| b.len()).unwrap_or(usize::MAX);
    if encoded_len(&response) <= MAX_REPLY_BYTES {
        return response;
    }
    let is_error = response
        .get("result")
        .and_then(|r| r.get("isError"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    if let Some(result_obj) = response.get_mut("result").and_then(Value::as_object_mut) {
        result_obj.remove("structuredContent");
    }
    if encoded_len(&response) <= MAX_REPLY_BYTES {
        return response;
    }
    if let Some(result_obj) = response.get_mut("result").and_then(Value::as_object_mut) {
        if let Some(blocks) = result_obj.get_mut("content").and_then(Value::as_array_mut) {
            let mut kept = Vec::with_capacity(blocks.len());
            let mut budget = MAX_REPLY_BYTES.saturating_sub(2048);
            for block in std::mem::take(blocks) {
                let block_len = encoded_len(&block).saturating_add(1);
                if block_len <= budget {
                    budget = budget.saturating_sub(block_len);
                    kept.push(block);
                    continue;
                }
                if block.get("type").and_then(Value::as_str) == Some("text")
                    && let Some(text) = block.get("text").and_then(Value::as_str)
                {
                    let mut end = (budget / 2).min(text.len());
                    while !text.is_char_boundary(end) {
                        end -= 1;
                    }
                    let cut = format!(
                        "{}\n… (reply cut short: too large to send whole. Ask for less, e.g. a smaller `limit` with `offset`.)",
                        &text[..end]
                    );
                    kept.push(json!({
                        "type": "text",
                        "text": cut,
                    }));
                    break;
                }
                let kind = block
                    .get("type")
                    .and_then(Value::as_str)
                    .unwrap_or("content");
                kept.push(json!({
                    "type": "text",
                    "text": format!("… (omitted oversized {kind} block: {block_len} bytes exceeds reply limit)")
                }));
                break;
            }
            if kept.is_empty() {
                kept.push(json!({
                    "type": "text",
                    "text": "… (reply cut short: too large to send whole.)"
                }));
            }
            result_obj.insert("content".into(), Value::Array(kept));
            result_obj.insert("isError".into(), Value::Bool(is_error));
        }
    }
    if encoded_len(&response) > MAX_REPLY_BYTES {
        if let Some(obj) = response.as_object_mut() {
            if obj.contains_key("result") {
                obj.insert(
                    "result".into(),
                    json!({
                        "content": [{
                            "type": "text",
                            "text": "… (reply omitted: serialized payload exceeded 8 MiB limit. Ask for less, e.g. a smaller `limit` with `offset`.)"
                        }],
                        "isError": is_error,
                    }),
                );
            } else if let Some(err_obj) = obj.get("error").and_then(Value::as_object) {
                let code = err_obj.get("code").and_then(Value::as_i64).unwrap_or(-32603);
                obj.insert(
                    "error".into(),
                    json!({
                        "code": code,
                        "message": "error payload omitted: exceeded 8 MiB reply limit",
                    }),
                );
            }
        }
    }
    if encoded_len(&response) > MAX_REPLY_BYTES {
        return error_response(
            Value::Null,
            INVALID_REQUEST,
            "response omitted: request id or envelope exceeded 8 MiB reply limit",
        );
    }
    response
}

fn wrap_structured(value: Value) -> Value {
    if value.is_object() {
        value
    } else {
        json!({ "result": value })
    }
}

fn pretty(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        other => serde_json::to_string_pretty(other).unwrap_or_default(),
    }
}

fn ok_response(id: Value, result: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

pub(crate) fn error_response(id: Value, code: i64, message: &str) -> Value {
    json!({
        "jsonrpc": "2.0",
        "id": id,
        "error": { "code": code, "message": message },
    })
}

#[cfg(test)]
mod browser_tests {
    use super::*;
    use zeron_rpc::{RpcService, RpcReply, RpcError, methods};
    struct ScreenshotEngine;
    #[async_trait::async_trait]
    impl RpcService for ScreenshotEngine {
        async fn handle(&self, method: &str, _: Value) -> Result<RpcReply, RpcError> {
            match method {
                methods::ENGINE_INFO => RpcReply::value(&json!({"deviceId":"device","workspaceScope":"local","capabilities":[zeron_proto::capabilities::BROWSER_CONTROL_V1, zeron_proto::capabilities::WINDOWS_VM_V1]})),
                methods::CONTROL_BROWSER | methods::CHAT_WINDOWS_VM => RpcReply::value(&json!({"mimeType":"image/png","data":"iVBORw0KGgo="})),
                _ => Err(RpcError::UnknownMethod(method.into())),
            }
        }
    }
    #[tokio::test]
    async fn browser_screenshots_are_mcp_image_content() {
        let tools = Tools::new(Arc::new(crate::Zeron::with_client(zeron_rpc::memory_client(Arc::new(ScreenshotEngine)), crate::Origin {chat_id:Some("chat".into()),device_id:None,side_chats_only:false,waits_on_background:false,..Default::default()})));
        let response = handle_request(&tools, json!(1), "tools/call", json!({"name":"browser_screenshot","arguments":{"browserId":"host/1"}})).await;
        assert_eq!(response["result"]["content"][0]["type"], "image");
        assert_eq!(response["result"]["content"][0]["mimeType"], "image/png");
        assert_eq!(response["result"]["content"][0]["data"], "iVBORw0KGgo=");
        assert_eq!(response["result"]["isError"], false);
        assert!(response["result"].get("structuredContent").is_none());
    }

    #[tokio::test]
    async fn compact_bridge_preserves_browser_and_vm_screenshot_content() {
        let tools = Tools::new(Arc::new(crate::Zeron::with_client(
            zeron_rpc::memory_client(Arc::new(ScreenshotEngine)),
            crate::Origin {
                chat_id: Some("chat".into()),
                compact_bridge: true,
                ..Default::default()
            },
        )));
        for (tool, arguments) in [
            ("browser_screenshot", json!({"browserId": "host/1"})),
            ("vm_screenshot", json!({})),
        ] {
            let response = handle_request(
                &tools,
                json!(1),
                "tools/call",
                json!({"name": "zeron_call", "arguments": {"tool": tool, "arguments": arguments}}),
            ).await;
            assert_eq!(response["result"]["content"][0]["type"], "image");
            assert_eq!(response["result"]["content"][0]["mimeType"], "image/png");
            assert_eq!(response["result"]["content"][0]["data"], "iVBORw0KGgo=");
            assert_eq!(response["result"]["isError"], false);
            assert!(response["result"].get("structuredContent").is_none());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use crate::zeron::{Origin, Zeron};
    use async_trait::async_trait;
    use futures::StreamExt;
    use std::time::Duration;
    use zeron_rpc::{RpcError, RpcReply, RpcService, memory_client, methods};

    struct Watching;

    #[async_trait]
    impl RpcService for Watching {
        async fn handle(&self, method: &str, _params: Value) -> Result<RpcReply, RpcError> {
            let item = |names: &[&str]| {
                json!({
                    "device": { "id": "d", "name": "Studio" },
                    "tools": names.iter().map(|n| json!({
                        "plugin": "p", "plugin_name": "P", "tool": "t", "mcp_name": n,
                        "description": "", "input": {}, "open": true,
                    })).collect::<Vec<_>>(),
                })
            };
            match method {
                methods::WATCH_PLUGIN_TOOLS => Ok(RpcReply::Stream(
                    futures::stream::iter(vec![item(&["p__one"]), item(&["p__one", "p__two"])])
                        .chain(futures::stream::pending())
                        .boxed(),
                )),
                methods::LIST_PLUGIN_TOOLS => Ok(RpcReply::Value(item(&["p__one"]))),
                other => Err(RpcError::UnknownMethod(other.into())),
            }
        }
    }

    fn watching_tools() -> Arc<Tools> {
        Arc::new(Tools::new(Arc::new(Zeron::with_client(
            memory_client(Arc::new(Watching)),
            Origin::default(),
        ))))
    }

    #[tokio::test]
    async fn list_changed_goes_out_when_the_plugin_tool_names_change() {
        let (out_tx, mut out) = mpsc::channel(8);
        let watch = spawn_tool_list_watch(watching_tools(), out_tx);
        let frame = tokio::time::timeout(Duration::from_secs(5), out.recv())
            .await
            .expect("a notification in time")
            .expect("writer open");
        let frame: Value = serde_json::from_str(&frame).unwrap();
        assert_eq!(frame, list_changed_notification());
        assert!(frame.get("id").is_none(), "a notification has no id");
        assert!(
            tokio::time::timeout(Duration::from_millis(200), out.recv())
                .await
                .is_err(),
            "one change, one notification"
        );
        watch.abort();
    }

    #[tokio::test]
    async fn initialize_advertises_list_changed_and_the_listing_names_plugin_tools() {
        let tools = watching_tools();
        let init = handle_request(&tools, json!(1), "initialize", json!({})).await;
        assert_eq!(init["result"]["capabilities"]["tools"]["listChanged"], true);
        let listed = handle_request(&tools, json!(2), "tools/list", json!({})).await;
        let names: Vec<&str> = listed["result"]["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["name"].as_str().unwrap())
            .collect();
        assert!(names.contains(&"whoami"));
        assert!(names.contains(&"p__one"));
        for tool in listed["result"]["tools"].as_array().unwrap() {
            assert_eq!(tool["inputSchema"]["type"], "object", "{tool}");
        }
    }

    #[test]
    fn worktree_guidance_reaches_mcp_cli_and_sandboxed_agents() {
        assert!(INSTRUCTIONS.contains("worktree_create"));
        for bridge in [false, true] {
            let text = cli_instructions(false, false, crate::Delegation::Off, &[], bridge, false);
            for part in [
                "worktree_create",
                "cwd",
                "temporary: true",
                "or clone a project",
            ] {
                assert!(text.contains(part), "{part}");
            }
        }
    }

    #[test]
    fn side_chats_only_instructions_add_the_delegation_rule() {
        assert_eq!(instructions(false, false, crate::Delegation::Off, &[]), INSTRUCTIONS);
        let side_chats = instructions(false, true, crate::Delegation::Off, &[]);
        assert!(side_chats.starts_with(INSTRUCTIONS));
        assert!(side_chats.ends_with("with `create_chats` (or `create_chat`)."));
    }

    #[test]
    fn background_delegation_replaces_waiting_with_ending_the_turn() {
        let parent = instructions(false, false, crate::Delegation::Parent, &[]);
        assert!(!parent.contains(PARALLEL) && parent.contains(DELEGATES));
        assert!(parent.contains("show_image"), "the rest stands");
        let child = instructions(true, false, crate::Delegation::Child, &[]);
        assert!(child.contains(DELEGATE) && child.ends_with(WAITS_ON_BACKGROUND));
    }

    #[test]
    fn a_reply_too_big_to_send_is_cut_down_not_dropped() {
        let small = ok_response(json!(1), json!({ "content": [{ "type": "text", "text": "hi" }], "isError": false }));
        assert_eq!(cap_reply(small.clone()), small);
        let huge = "é".repeat(MAX_REPLY_BYTES);
        let big = ok_response(
            json!(2),
            json!({
                "content": [{ "type": "text", "text": huge }],
                "structuredContent": { "messages": huge },
                "isError": false,
            }),
        );
        let cut = cap_reply(big);
        assert!(serde_json::to_vec(&cut).unwrap().len() <= MAX_REPLY_BYTES);
        assert_eq!(cut["id"], 2);
        assert!(cut["result"].get("structuredContent").is_none());
        assert!(cut["result"]["content"][0]["text"].as_str().unwrap().ends_with("`offset`.)"));

        let giant_meta = "x".repeat(MAX_REPLY_BYTES + 4096);
        let with_meta = ok_response(
            json!(3),
            json!({
                "content": [{ "type": "text", "text": "short", "extraBlob": giant_meta }],
                "_meta": { "huge": giant_meta },
                "isError": true,
            }),
        );
        let cut_meta = cap_reply(with_meta);
        assert!(serde_json::to_vec(&cut_meta).unwrap().len() <= MAX_REPLY_BYTES);
        assert_eq!(cut_meta["id"], 3);
        assert_eq!(cut_meta["result"]["isError"], true);
        assert!(cut_meta["result"]["content"][0]["text"].as_str().is_some());

        let giant_id = Value::String("i".repeat(MAX_REPLY_BYTES + 1024));
        assert!(!validate_jsonrpc_id(&giant_id));
        assert!(!validate_jsonrpc_id(&json!({ "nested": "object" })));
        assert!(validate_jsonrpc_id(&json!("req-123")));
        assert!(validate_jsonrpc_id(&json!(42)));
        let oversized_id_reply = ok_response(giant_id, json!({ "ok": true }));
        let bounded = cap_reply(oversized_id_reply);
        assert!(serde_json::to_vec(&bounded).unwrap().len() <= MAX_REPLY_BYTES);
        assert_eq!(bounded["id"], Value::Null);
        assert_eq!(bounded["error"]["code"], INVALID_REQUEST);
    }

    #[tokio::test(start_paused = true)]
    async fn a_long_call_reports_progress_until_it_ends() {
        let (tx, mut rx) = mpsc::channel(8);
        let progress = spawn_progress(json!("tok-1"), tx);
        tokio::time::sleep(PROGRESS_EVERY * 2 + Duration::from_secs(1)).await;
        let first: Value = serde_json::from_str(&rx.recv().await.unwrap()).unwrap();
        assert_eq!(first["method"], "notifications/progress");
        assert_eq!(first["params"]["progressToken"], "tok-1");
        assert_eq!(first["params"]["progress"], 1);
        let second: Value = serde_json::from_str(&rx.recv().await.unwrap()).unwrap();
        assert_eq!(second["params"]["progress"], 2);
        progress.abort();
        tokio::time::sleep(PROGRESS_EVERY * 2).await;
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn only_an_agent_offered_wait_on_background_is_told_when_to_use_it() {
        assert!(!INSTRUCTIONS.contains("wait_on_background"));
        let waits = instructions(true, false, crate::Delegation::Off, &[]);
        assert!(waits.starts_with(INSTRUCTIONS));
        assert!(waits.contains("call `wait_on_background`"));
        let both = instructions(true, true, crate::Delegation::Off, &[]);
        assert!(both.contains("call `wait_on_background`"));
        assert!(both.ends_with("with `create_chats` (or `create_chat`)."));
        let with_ext = instructions(false, false, crate::Delegation::Off, &["linear".into(), "slack".into()]);
        assert!(with_ext.contains("Connected external MCP servers: linear, slack."));
        assert!(with_ext.contains("zeron mcp tools"));
        assert!(with_ext.contains("mcp_tools"));
    }
}
