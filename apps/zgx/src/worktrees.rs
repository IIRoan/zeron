//! `worktrees.call`: the engine methods the worktree screens use
//! (ui/screens/worktrees/data.luau). Its errors are the engine's own words:
//! they say what to do about it, which `settings.engine`'s outcomes can't.

use serde_json::json;
use zgx_script::{ScriptHost, Value};

use crate::auth::text;
use crate::engine;
use crate::plugins::{json_value, value_json};

const METHODS: &[&str] = &[
    "ProjectWorktrees",
    "GetWorktreeSettings",
    "SaveWorktreeSettings",
    "PrepareWorktree",
    "CancelWorktreeSetup",
    "GetWorktreeSetupLog",
    "CreateWorktree",
    "DeleteWorktree",
    "GetWorktreeLocationSettings",
    "SetWorktreeLocationSettings",
    "GetProjectTerminals",
];

pub fn install(host: &ScriptHost) {
    host.async_action("worktrees.call", |args| {
        let method = args.field("method").map(text).unwrap_or_default();
        let params = args.field("params").map(value_json).unwrap_or(json!({}));
        let allowed = crate::plugins::preview::refuse("worktrees.call");
        async move {
            allowed?;
            if !METHODS.contains(&method.as_str()) {
                return Err("refused".to_string());
            }
            let params = if params.is_object() { params } else { json!({}) };
            match engine::get().call(&method, params).await {
                Ok(answer) => Ok(json_value(&answer)),
                Err(error) if error.to_ascii_lowercase().contains("unknown method") => Err("outdated".into()),
                Err(error) => Err(error),
            }
        }
    });
    // Where the chat's next turn runs. Its files stay where they are.
    host.async_action("sessions.move", |args| {
        let field = |key: &str| args.field(key).map(text).filter(|v| !v.is_empty());
        let (id, cwd, branch) = (field("id"), field("cwd"), field("branch"));
        let allowed = crate::plugins::preview::refuse("sessions.move");
        async move {
            allowed?;
            let (Some(id), Some(cwd)) = (id, cwd) else { return Err("invalid".to_string()) };
            let engine = engine::get();
            engine.call("Mutate", json!({ "op": "setChatCwd", "chatId": id, "cwd": cwd })).await?;
            if let Some(branch) = branch {
                engine.call("Mutate", json!({ "op": "setChatBranch", "chatId": id, "branch": branch })).await?;
            }
            Ok(Value::Nil)
        }
    });
}
