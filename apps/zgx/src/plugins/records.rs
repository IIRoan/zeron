use std::collections::HashMap;

use serde_json::{Map, Value as Json, json};
use zgx_script::Value;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Sources {
    pub sessions: Json,
    pub messages: Json,
    pub profile: Json,
    pub hide_emails: bool,
}

/// What `messages.read` gives of the open chat's rows, `{ role, text }` by id,
/// each kept with the row it was made from: a write of the list costs the rows
/// it changed, and the others are the very values they were, so a script that
/// reads the records again converts none of them.
#[derive(Default)]
pub struct Messages {
    rows: HashMap<zgx_script::Str, (Value, Value)>,
    record: Option<Value>,
}

impl Messages {
    pub fn hear(&mut self, list: &Value) {
        let mut rows = HashMap::with_capacity(list.list().len());
        let mut fields = Vec::with_capacity(list.list().len());
        for row in list.list() {
            let Some(Value::Str(id)) = row.field("id") else { continue };
            let given = match self.rows.remove(id) {
                Some((was, given)) if was == *row => given,
                Some((_, given)) => given_of(row).reconcile(&given),
                None => given_of(row),
            };
            fields.push((id.clone(), given.clone()));
            rows.insert(id.clone(), (row.clone(), given));
        }
        self.rows = rows;
        self.record = Some(Value::record(fields));
    }

    pub fn record(&self) -> Value {
        self.record.clone().unwrap_or_else(|| Value::record(Vec::<(&str, Value)>::new()))
    }

    /// Written into a plugin's records, the rest of them as they are.
    pub fn give(&self, records: &zgx_script::Shared) {
        let at = [zgx_script::PathKey::Key("messages".into())];
        let now = records.signal().with_untracked(|now| now.set_path(&at, self.record()));
        if let Ok(now) = now {
            records.set(now);
        }
    }
}

fn given_of(row: &Value) -> Value {
    // (`field` would keep a folded one open for good.)
    let sketch = row.sketched();
    if sketch.is_none() && matches!(row, Value::Folded(_)) {
        return super::json_value(&pick(&super::value_json(row), &["role", "text"]));
    }
    let row = sketch.as_ref().unwrap_or(row);
    let field = |key: &'static str| Some((key, row.field(key).filter(|v| !matches!(v, Value::Nil))?.clone()));
    Value::record(["role", "text"].into_iter().filter_map(field))
}

fn pick(from: &Json, keys: &[&str]) -> Json {
    let mut out = Map::new();
    for k in keys {
        if let Some(v) = from.get(*k).filter(|v| !v.is_null()) {
            out.insert((*k).to_string(), v.clone());
        }
    }
    Json::Object(out)
}

pub fn session_records(permissions: &[String], list: &Value) -> (Value, Value) {
    let files = permissions.iter().any(|x| x == "files.read");
    let items = |key: &str| -> Vec<Value> {
        match list.field(key) {
            Some(Value::List(items)) => items.to_vec(),
            _ => Vec::new(),
        }
    };
    let text = |v: Option<&Value>| -> Option<zgx_script::Str> {
        match v {
            Some(Value::Str(s)) => Some(s.clone()),
            _ => None,
        }
    };
    let pick = |from: &Value, keys: &[&str]| -> Vec<(zgx_script::Str, Value)> {
        keys.iter()
            .filter_map(|k| from.field(k).filter(|v| !matches!(v, Value::Nil)).map(|v| (zgx_script::Str::from(*k), v.clone())))
            .collect()
    };
    let projects_in = items("projects");
    let folders: HashMap<zgx_script::Str, zgx_script::Str> = projects_in
        .iter()
        .filter_map(|p| Some((text(p.field("id"))?, text(p.field("path"))?)))
        .collect();
    let mut sessions: Vec<(zgx_script::Str, Value)> = Vec::new();
    for chat in items("chats") {
        let Some(id) = text(chat.field("id")) else { continue };
        let mut fields = pick(&chat, &["title", "status", "project", "device", "updated", "created", "branch", "source_branch"]);
        let cwd = text(chat.field("cwd"));
        if let (Some(cwd), Some(path)) = (&cwd, text(chat.field("project")).and_then(|p| folders.get(&p).cloned())) {
            fields.push((zgx_script::Str::from("worktree"), Value::Bool(cwd.trim_end_matches('/') != path.trim_end_matches('/'))));
        }
        if files && let Some(cwd) = cwd {
            fields.push((zgx_script::Str::from("cwd"), Value::Str(cwd)));
        }
        sessions.push((id, Value::record(fields)));
    }
    let here = text(list.field("here"));
    let mut projects: Vec<(zgx_script::Str, Value)> = Vec::new();
    for project in &projects_in {
        let Some(id) = text(project.field("id")) else { continue };
        let mut fields = pick(project, &["name", "device", "icon"]);
        if files {
            if let Some(path) = text(project.field("path")) {
                fields.push((zgx_script::Str::from("path"), Value::Str(path)));
            }
            fields.extend(pick(project, &["repository", "created"]));
            let device = text(project.field("device"));
            fields.push((zgx_script::Str::from("here"), Value::Bool(device.is_some() && device == here)));
        }
        projects.push((id, Value::record(fields)));
    }
    (Value::record(sessions), Value::record(projects))
}

pub fn published(permissions: &[String], change: &[String], sources: &Sources, list: &Value, messages: &Messages) -> Value {
    let rest = super::json_value(&records_with(permissions, change, sources));
    let Value::Map(fields) = &rest else { return rest };
    let mut fields: Vec<zgx_script::Field> = fields.to_vec();
    if permissions.iter().any(|x| x == "sessions.read") {
        let (sessions, projects) = session_records(permissions, list);
        fields.push(("sessions", sessions).into());
        fields.push(("projects", projects).into());
    }
    if reads_messages(permissions) {
        fields.push(("messages", messages.record()).into());
    }
    Value::record(fields)
}

pub fn records(permissions: &[String], sources: &Sources) -> Json {
    let may = |p: &str| permissions.iter().any(|x| x == p);
    let mut out = Map::new();
    if may("sessions.read") {
        let (sessions, projects) = session_records(permissions, &super::json_value(&sources.sessions));
        out.insert("sessions".into(), super::value_json(&sessions));
        out.insert("projects".into(), super::value_json(&projects));
    }
    if may("messages.read") {
        let mut messages = Map::new();
        for message in sources.messages.as_array().into_iter().flatten() {
            if let Some(id) = message["id"].as_str() {
                messages.insert(id.to_string(), pick(message, &["role", "text"]));
            }
        }
        out.insert("messages".into(), Json::Object(messages));
    }
    let mut profile = Map::new();
    if may("profile.read")
        && let Json::Object(fields) = pick(&sources.profile, &["id", "name", "username", "avatar"])
    {
        profile.extend(fields);
    }
    if may("account.email")
        && !sources.hide_emails
        && let Some(email) = sources.profile["email"].as_str()
    {
        profile.insert("email".into(), json!(email));
    }
    out.insert("profile".into(), Json::Object(profile));
    if may("files.read") {
        out.insert("files_read".into(), json!(true));
    }
    if may("messages.read") {
        out.insert("blocks_read".into(), json!(true));
    }
    Json::Object(out)
}

pub fn records_with(permissions: &[String], change: &[String], sources: &Sources) -> Json {
    let mut out = records(permissions, sources);
    let changes_blocks = permissions.iter().any(|p| p == "ui.change")
        && change.iter().any(|t| {
            let last = t.rsplit(">>").next().unwrap_or(t).trim();
            last.starts_with(".md-code") || last.starts_with(".md-math")
        });
    if changes_blocks {
        out["blocks_read"] = json!(true);
    }
    out
}

pub fn reads_messages(permissions: &[String]) -> bool {
    permissions.iter().any(|p| p == "messages.read")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sources(hide: bool) -> Sources {
        Sources {
            sessions: json!({
                "chats": [{ "id": "s1", "title": "Fix the build", "status": "working", "project": "p1", "device": "d1", "updated": 5, "cwd": "/secret/path/.worktrees/fix", "branch": "fix/build" }],
                "here": "d1",
                "projects": [{ "id": "p1", "path": "/secret/path", "name": "Atlas", "device": "d1", "repository": "commit:abc", "created": 7, "icon": { "emoji": "🚀", "hue": "teal" } }],
            }),
            messages: json!([{ "id": "m1", "role": "user", "text": "hello", "attachments": [] }]),
            profile: json!({ "id": "u1", "name": "Ada", "username": "ada", "email": "ada@example.com" }),
            hide_emails: hide,
        }
    }

    fn p(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn what_a_plugin_is_given_is_the_same_made_directly() {
        let s = sources(false);
        let list = crate::plugins::json_value(&s.sessions);
        let live = Sources { sessions: Json::Null, messages: Json::Null, ..s.clone() };
        let mut messages = Messages::default();
        messages.hear(&crate::plugins::json_value(&s.messages));
        for grants in [&["sessions.read"][..], &["sessions.read", "files.read"][..], &["profile.read"][..], &["messages.read"][..], &["messages.read", "sessions.read"][..], &[][..]] {
            let granted = p(grants);
            let direct = crate::plugins::value_json(&published(&granted, &[], &live, &list, &messages));
            assert_eq!(direct, records(&granted, &s), "{grants:?}");
        }
    }

    #[test]
    fn a_write_of_the_messages_reads_only_the_rows_it_changed() {
        use std::{cell::Cell, rc::Rc};
        struct Kept(Value, Rc<Cell<usize>>);
        impl zgx_script::Unfold for Kept {
            fn unfold(&self) -> Value {
                self.1.set(self.1.get() + 1);
                self.0.clone()
            }
        }
        let opened = Rc::new(Cell::new(0));
        let row = |i: usize, words: &str| {
            Value::record([
                ("id", Value::from(format!("m{i}").as_str())),
                ("role", Value::from(if i % 2 == 0 { "user" } else { "assistant" })),
                ("text", Value::from(words)),
                ("tools", Value::List(vec![Value::from("not given")].into())),
            ])
        };
        let folded = |i: usize| Value::folded(format!("m{i}").as_str(), Kept(row(i, "said"), opened.clone()));
        let mut rows: Vec<Value> = (0..300).map(folded).chain((300..332).map(|i| row(i, "said"))).collect();
        rows.push(Value::record([("id", Value::from("w")), ("role", Value::from("wake"))]));
        rows.push(Value::record([("role", Value::from("user")), ("text", Value::from("no id"))]));
        let as_before = |rows: &[Value]| {
            let whole = crate::plugins::value_json(&Value::List(rows.to_vec().into()));
            records(&p(&["messages.read"]), &Sources { messages: whole, ..Sources::default() })["messages"].clone()
        };
        let mut messages = Messages::default();
        messages.hear(&Value::List(rows.clone().into()));
        assert_eq!(opened.take(), 300, "each row once as it comes");
        assert_eq!(crate::plugins::value_json(&messages.record()), as_before(&rows));
        opened.set(0);
        messages.hear(&Value::List(rows.clone().into()));
        assert_eq!(opened.get(), 0, "the same rows again open none");
        rows[331] = row(331, "said more");
        rows.insert(300, folded(900));
        rows.remove(4);
        messages.hear(&Value::List(rows.clone().into()));
        assert_eq!(opened.take(), 1, "only the one that came");
        assert_eq!(crate::plugins::value_json(&messages.record()), as_before(&rows));
    }

    #[test]
    fn nothing_allowed_reads_nothing() {
        assert_eq!(records(&[], &sources(false)), json!({ "profile": {} }));
    }

    #[test]
    fn each_grant_adds_its_fields_and_only_those() {
        let r = records(&p(&["sessions.read"]), &sources(false));
        assert_eq!(
            r["sessions"]["s1"],
            json!({ "title": "Fix the build", "status": "working", "project": "p1", "device": "d1", "updated": 5, "branch": "fix/build", "worktree": true })
        );
        assert!(r["sessions"]["s1"].get("cwd").is_none(), "a path isn't a session's to give");
        assert_eq!(r["projects"]["p1"], json!({ "name": "Atlas", "device": "d1", "icon": { "emoji": "🚀", "hue": "teal" } }), "a project's name and icon, not its path");
        assert!(r.get("messages").is_none());
        let r = records(&p(&["sessions.read", "files.read"]), &sources(false));
        assert_eq!((r["sessions"]["s1"]["cwd"].as_str(), r["projects"]["p1"]["path"].as_str()), (Some("/secret/path/.worktrees/fix"), Some("/secret/path")));
        assert_eq!((&r["projects"]["p1"]["repository"], &r["projects"]["p1"]["created"], &r["projects"]["p1"]["here"]), (&json!("commit:abc"), &json!(7), &json!(true)));
        let r = records(&p(&["messages.read"]), &sources(false));
        assert_eq!(r["messages"]["m1"], json!({ "role": "user", "text": "hello" }));
        let r = records(&p(&["profile.read"]), &sources(false));
        assert_eq!(r["profile"], json!({ "id": "u1", "name": "Ada", "username": "ada" }));
        let r = records(&p(&["files.read"]), &sources(false));
        assert_eq!(r["files_read"], true);
    }

    #[test]
    fn email_is_its_own_grant_and_hiding_emails_keeps_it() {
        let r = records(&p(&["profile.read", "account.email"]), &sources(false));
        assert_eq!(r["profile"]["email"], "ada@example.com");
        let hidden = records(&p(&["profile.read", "account.email"]), &sources(true));
        assert!(hidden["profile"].get("email").is_none());
        let no_grant = records(&p(&["profile.read"]), &sources(false));
        assert!(no_grant["profile"].get("email").is_none());
    }
}
