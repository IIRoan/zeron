//! Chat-scoped browser tools. Mutations are never replayed on reconnect.
use crate::{ToolDef, Zeron};
use anyhow::{Context, bail};
use serde_json::{Value, json};
use zeron_proto::browser::{BrowserAction, BrowserRequest};
use zeron_rpc::methods;

pub fn catalog() -> Vec<ToolDef> {
    let specs = [
        (
            "browser_list_tabs",
            "List this chat's browser tabs. You control those with enabled: true: the ones you opened (browser_new_tab), and one of the person's once they turn on its bot button. Tabs in other chats are unavailable.",
            "",
            json!({}),
        ),
        (
            "browser_new_tab",
            "Open a browser tab of your own in this chat, in the background, whenever a task needs a page (a dev server's, documentation): no need to ask first. Returns its browserId for the other browser tools. Your tabs share a session apart from the person's: none of their logins, and what you sign in to is forgotten when Zeron closes. browserId (optional) names a tab the person let you control, to open the new one in its session instead. Close tabs you are done with.",
            "new_tab",
            json!({"url":{"type":"string"}}),
        ),
        (
            "browser_close_tab",
            "Close a tab in this chat.",
            "close",
            json!({}),
        ),
        (
            "browser_navigate",
            "Navigate a tab to an explicit http or https URL. Then use browser_wait before interacting.",
            "navigate",
            json!({"url":{"type":"string"}}),
        ),
        (
            "browser_back",
            "Navigate back in a tab's history.",
            "back",
            json!({}),
        ),
        (
            "browser_forward",
            "Navigate forward in a tab's history.",
            "forward",
            json!({}),
        ),
        ("browser_reload", "Reload a tab.", "reload", json!({})),
        (
            "browser_snapshot",
            "Inspect a page's visible DOM roles, names, field values and element refs. Password values are omitted. Refs expire on the next snapshot, navigation, replacement or target changes. Cross-origin frames must be opened separately.",
            "snapshot",
            json!({}),
        ),
        (
            "browser_screenshot",
            "Capture the tab's current viewport as a PNG image, returned as MCP image content.",
            "screenshot",
            json!({}),
        ),
        (
            "browser_click",
            "Click a visible, enabled, unobscured element using native pointer input. ref must come from this tab's latest snapshot.",
            "click",
            json!({"ref":{"type":"string"}}),
        ),
        (
            "browser_fill",
            "Replace a text field's value and emit input/change events. Use a current snapshot ref.",
            "fill",
            json!({"ref":{"type":"string"},"value":{"type":"string"}}),
        ),
        (
            "browser_type",
            "Insert text into the focused editable element using the browser's editing command.",
            "type",
            json!({"text":{"type":"string"}}),
        ),
        (
            "browser_keypress",
            "Send a native key press: Enter, Tab, Escape, Backspace, Delete, arrow keys, Home, End, PageUp, PageDown, Space, or one character.",
            "keypress",
            json!({"key":{"type":"string"}}),
        ),
        (
            "browser_scroll",
            "Scroll the page by x/y CSS pixels.",
            "scroll",
            json!({"x":{"type":"number"},"y":{"type":"number"}}),
        ),
        (
            "browser_select",
            "Select an enabled option by its value in a select element. Use a current snapshot ref.",
            "select",
            json!({"ref":{"type":"string"},"value":{"type":"string"}}),
        ),
        (
            "browser_evaluate",
            "Evaluate synchronous JavaScript in the page and return bounded JSON. Use this for assertions. Return JSON values, not promises or DOM objects.",
            "evaluate",
            json!({"script":{"type":"string"}}),
        ),
        (
            "browser_wait",
            "Wait up to 30 seconds for page text (including field values), or for one visible element matching an exact role and/or accessible name. For example, role link, name Amsterdam, enabled true. Returns a fresh snapshot. Previous refs expire.",
            "wait",
            json!({
                "text":{"type":"string","minLength":1,"description":"Page substring. Use alone without element criteria."},
                "role":{"type":"string","minLength":1,"description":"Exact snapshot role."},
                "name":{"type":"string","minLength":1,"description":"Exact accessible name, excluding field values."},
                "enabled":{"type":"boolean","description":"With role or name, require an interactive ref in this enabled state."}
            }),
        ),
    ];
    specs.into_iter().map(|(name, description, action, extra)| {
        let mut properties = extra.as_object().unwrap().clone();
        if !action.is_empty() { properties.insert("browserId".into(), json!({"type":"string"})); }
        let required: Vec<_> = properties.keys().filter(|key| match name {
            "browser_new_tab" => *key != "browserId",
            "browser_wait" => *key == "browserId",
            _ => true,
        }).collect();
        let mut input_schema = json!({"type":"object","properties":properties,"required":required,"additionalProperties":false});
        if name == "browser_wait" {
            input_schema["minProperties"] = json!(2);
        }
        ToolDef { name, description, input_schema }
    }).collect()
}

enum WaitFor {
    Text(String),
    Element {
        role: Option<String>,
        name: Option<String>,
        enabled: Option<bool>,
    },
}

impl WaitFor {
    fn parse(mut args: serde_json::Map<String, Value>) -> anyhow::Result<Self> {
        if let Some(text) = args.remove("text") {
            anyhow::ensure!(
                args.is_empty(),
                "use text alone or specify element criteria"
            );
            let text = text
                .as_str()
                .filter(|s| !s.is_empty())
                .context("nonempty text required")?;
            return Ok(Self::Text(text.to_owned()));
        }
        let mut string = |key: &str| {
            args.remove(key)
                .map(|value| match value {
                    Value::String(s) if !s.trim().is_empty() => Ok(s),
                    _ => bail!("nonempty {key} required"),
                })
                .transpose()
        };
        let role = string("role")?;
        let name = string("name")?;
        let enabled = args
            .remove("enabled")
            .map(|v| v.as_bool().context("enabled must be a boolean"))
            .transpose()?;
        anyhow::ensure!(args.is_empty(), "unexpected browser_wait argument");
        anyhow::ensure!(
            role.is_some() || name.is_some(),
            "text, role or name required"
        );
        Ok(Self::Element {
            role,
            name,
            enabled,
        })
    }

    fn matches(&self, snapshot: &Value) -> bool {
        match self {
            Self::Text(text) => snapshot_text(snapshot).contains(text),
            Self::Element {
                role,
                name,
                enabled,
            } => snapshot["elements"].as_array().is_some_and(|elements| {
                elements.iter().any(|el| {
                    role.as_ref().is_none_or(|r| el["role"] == *r)
                        && name.as_ref().is_none_or(|n| el["name"] == *n)
                        && enabled.is_none_or(|on| {
                            let is_enabled = el["disabled"] != true;
                            is_enabled == on && el["ref"].as_str().is_some_and(|r| !r.is_empty())
                        })
                })
            }),
        }
    }

    fn timeout(&self) -> &'static str {
        match self {
            Self::Text(_) => "browser_timeout: text did not appear",
            Self::Element { .. } => "browser_timeout: no matching element appeared",
        }
    }
}

pub async fn call(zeron: &Zeron, name: &str, args: Value) -> anyhow::Result<Value> {
    let chat_id = zeron
        .origin()
        .chat_id
        .as_ref()
        .context("browser tools require a Zeron chat")?;
    let info: zeron_proto::EngineInfo =
        serde_json::from_value(zeron.call(methods::ENGINE_INFO, json!({})).await?)?;
    if !info.supports(zeron_proto::capabilities::BROWSER_CONTROL_V1) {
        bail!("Update the Zeron daemon to enable browser tools");
    }
    if name == "browser_list_tabs" {
        anyhow::ensure!(
            args.as_object().is_some_and(|args| args.is_empty()),
            "browser_list_tabs takes no arguments"
        );
        return zeron
            .call(methods::LIST_BROWSER_TABS, json!({"chatId":chat_id}))
            .await;
    }
    let action = match name {
        "browser_new_tab" => "new_tab",
        "browser_close_tab" => "close",
        "browser_navigate" => "navigate",
        "browser_back" => "back",
        "browser_forward" => "forward",
        "browser_reload" => "reload",
        "browser_snapshot" | "browser_wait" => "snapshot",
        "browser_screenshot" => "screenshot",
        "browser_click" => "click",
        "browser_fill" => "fill",
        "browser_type" => "type",
        "browser_keypress" => "keypress",
        "browser_scroll" => "scroll",
        "browser_select" => "select",
        "browser_evaluate" => "evaluate",
        _ => bail!("unknown browser tool"),
    };
    let mut args = args
        .as_object()
        .context("browser arguments must be an object")?
        .clone();
    let browser_id = match args.remove("browserId") {
        None if name == "browser_new_tab" => None,
        id => Some(
            id.and_then(|id| id.as_str().map(str::to_owned))
                .context("browserId required")?,
        ),
    };
    let wait = if name == "browser_wait" {
        Some(WaitFor::parse(std::mem::take(&mut args))?)
    } else {
        None
    };
    anyhow::ensure!(
        !args.contains_key("action"),
        "action is selected by the tool name"
    );
    args.insert("action".into(), action.into());
    let command: BrowserAction = serde_json::from_value(Value::Object(args))?;
    let request = serde_json::to_value(BrowserRequest {
        chat_id: chat_id.clone(),
        browser_id,
        command,
    })?;
    let Some(wait) = wait else {
        return zeron.call_once(methods::CONTROL_BROWSER, request).await;
    };
    tokio::time::timeout(std::time::Duration::from_secs(30), async {
        loop {
            match zeron
                .call_once(methods::CONTROL_BROWSER, request.clone())
                .await
            {
                Ok(value) if wait.matches(&value) => return Ok(value),
                Ok(_) => {}
                Err(error) if error.to_string().contains("browser_loading") => {}
                Err(error) => return Err(error),
            }
            tokio::time::sleep(std::time::Duration::from_millis(250)).await;
        }
    })
    .await
    .context(wait.timeout())?
}

fn snapshot_text(value: &Value) -> String {
    let mut text = value["title"].as_str().unwrap_or_default().to_owned();
    if let Some(elements) = value["elements"].as_array() {
        for element in elements {
            for key in ["name", "value"] {
                text.push('\n');
                text.push_str(element[key].as_str().unwrap_or_default());
            }
        }
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Origin, Tools};
    use std::sync::{Arc, Mutex};
    use zeron_rpc::{RpcError, RpcReply, RpcService};

    #[derive(Default)]
    struct BrowserService {
        calls: Mutex<Vec<Value>>,
        snapshots: Mutex<std::collections::VecDeque<Value>>,
    }
    #[async_trait::async_trait]
    impl RpcService for BrowserService {
        async fn handle(&self, method: &str, params: Value) -> Result<RpcReply, RpcError> {
            match method {
                methods::ENGINE_INFO => RpcReply::value(
                    &json!({"deviceId":"device","workspaceScope":"local","capabilities":[zeron_proto::capabilities::BROWSER_CONTROL_V1]}),
                ),
                methods::LIST_BROWSER_TABS => {
                    assert_eq!(params["chatId"], "origin");
                    RpcReply::value(&json!([{ "id":"host/1", "chatId":"origin", "enabled":true }]))
                }
                methods::CONTROL_BROWSER => {
                    let request: BrowserRequest = serde_json::from_value(params.clone()).unwrap();
                    assert_eq!(request.chat_id, "origin");
                    self.calls.lock().unwrap().push(params);
                    if matches!(request.command, BrowserAction::Snapshot)
                        && let Some(snapshot) = self.snapshots.lock().unwrap().pop_front()
                    {
                        return RpcReply::value(&snapshot);
                    }
                    RpcReply::value(&json!({"title":"Page","elements":[{"name":"Done \"now\""}]}))
                }
                _ => Err(RpcError::UnknownMethod(method.into())),
            }
        }
    }

    #[tokio::test]
    async fn tools_bind_to_the_origin_chat_and_validate_arguments_before_dispatch() {
        let service = Arc::new(BrowserService::default());
        let zeron = Arc::new(Zeron::with_client(
            zeron_rpc::memory_client(service.clone()),
            Origin {
                chat_id: Some("origin".into()),
                device_id: None,
                side_chats_only: false,
                waits_on_background: false,
                ..Default::default()
            },
        ));
        let tools = Tools::new(zeron);
        assert!(tools.has("browser_snapshot"));
        assert_eq!(
            tools.call("browser_list_tabs", json!({})).await.unwrap()[0]["id"],
            "host/1"
        );
        tools
            .call("browser_click", json!({"browserId":"host/1","ref":"fresh"}))
            .await
            .unwrap();
        tools
            .call(
                "browser_wait",
                json!({"browserId":"host/1","text":"Done \"now\""}),
            )
            .await
            .unwrap();
        assert!(
            tools
                .call(
                    "browser_click",
                    json!({"browserId":"host/1","ref":"fresh","chatId":"other"})
                )
                .await
                .is_err()
        );
        assert!(
            tools
                .call("browser_click", json!({"browserId":"host/1"}))
                .await
                .is_err()
        );
        assert_eq!(service.calls.lock().unwrap().len(), 2);
        // A tab of its own names no other; with one, it's sent.
        let url = "https://example.test/";
        tools
            .call("browser_new_tab", json!({"url":url}))
            .await
            .unwrap();
        tools
            .call("browser_new_tab", json!({"url":url,"browserId":"host/1"}))
            .await
            .unwrap();
        assert!(
            tools
                .call("browser_new_tab", json!({"url":url,"browserId":7}))
                .await
                .is_err()
        );
        let calls = service.calls.lock().unwrap();
        assert_eq!(
            calls[2],
            json!({"chatId":"origin","action":"new_tab","url":url})
        );
        assert_eq!(calls[3]["browserId"], "host/1");
        let new_tab = catalog()
            .into_iter()
            .find(|tool| tool.name == "browser_new_tab")
            .unwrap();
        assert_eq!(new_tab.input_schema["required"], json!(["url"]));
    }

    #[tokio::test(start_paused = true)]
    async fn wait_polls_until_one_enabled_link_matches_and_returns_its_fresh_ref() {
        let service = Arc::new(BrowserService::default());
        let field = json!({"role":"searchbox","name":"Search","value":"Amsterdam","ref":"field"});
        let page = |link: Value| json!({"title":"Amsterdam","elements":[field,link]});
        service.snapshots.lock().unwrap().extend([
            json!({"elements":[field]}),
            page(json!({"role":"link","name":"Amsterdam hotels","ref":"wrong"})),
            page(json!({"role":"button","name":"Amsterdam","ref":"wrong"})),
            page(json!({"role":"link","name":"Amsterdam","disabled":true,"ref":"pending"})),
            page(json!({"role":"link","name":"Amsterdam","ref":"fresh"})),
        ]);
        let tools = Tools::new(Arc::new(Zeron::with_client(
            zeron_rpc::memory_client(service.clone()),
            Origin {
                chat_id: Some("origin".into()),
                ..Default::default()
            },
        )));
        let wait = catalog()
            .into_iter()
            .find(|t| t.name == "browser_wait")
            .unwrap();
        assert_eq!(wait.input_schema["required"], json!(["browserId"]));
        assert_eq!(
            wait.input_schema["properties"]["enabled"]["type"],
            "boolean"
        );
        let value = tools
            .call(
                "browser_wait",
                json!({
                    "browserId":"host/1", "role":"link", "name":"Amsterdam", "enabled":true
                }),
            )
            .await
            .unwrap();
        assert_eq!(value["elements"][1]["ref"], "fresh");
        let request = json!({"chatId":"origin","browserId":"host/1","action":"snapshot"});
        assert_eq!(*service.calls.lock().unwrap(), vec![request; 5]);
        for bad in [
            json!({}),
            json!({"enabled":true}),
            json!({"role":""}),
            json!({"role":"link","enabled":"true"}),
            json!({"name":null}),
            json!({"text":"Amsterdam","role":"link"}),
            json!({"name":"Amsterdam","chatId":"other"}),
        ] {
            let mut args = bad;
            args["browserId"] = "host/1".into();
            assert!(tools.call("browser_wait", args).await.is_err());
        }
        assert_eq!(service.calls.lock().unwrap().len(), 5);
        let timeout = tools
            .call("browser_wait", json!({"browserId":"host/1", "role":"link"}))
            .await
            .unwrap_err();
        assert!(timeout.contains("browser_timeout"), "{timeout}");
    }

    #[test]
    fn wait_keeps_page_text_separate_from_accessible_names_and_enabled_state() {
        let snapshot = json!({"elements":[
            {"role":"textbox","name":"Search","value":"Amsterdam","ref":"field"},
            {"role":"heading","name":"Results"},
            {"role":"button","name":"Results","ref":"button","disabled":true}
        ]});
        let matches = |args: Value| {
            WaitFor::parse(args.as_object().unwrap().clone())
                .unwrap()
                .matches(&snapshot)
        };
        assert!(matches(json!({"text":"Amster"})));
        assert!(!matches(json!({"name":"Amsterdam"})));
        assert!(matches(json!({"role":"heading"})));
        assert!(matches(json!({"name":"Results","enabled":false})));
        assert!(!matches(json!({"name":"Results","enabled":true})));
        assert!(!matches(json!({"role":"textbox","name":"Results"})));
    }

    #[tokio::test]
    async fn browser_tools_are_not_available_without_an_origin_chat() {
        let zeron = Arc::new(Zeron::with_client(
            zeron_rpc::memory_client(Arc::new(BrowserService::default())),
            Origin::default(),
        ));
        let tools = Tools::new(zeron);
        assert!(!tools.has("browser_snapshot"));
        assert!(
            tools
                .call("browser_list_tabs", json!({}))
                .await
                .unwrap_err()
                .contains("require a Zeron chat")
        );
    }
}
