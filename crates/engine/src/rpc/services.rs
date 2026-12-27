//! A narrow service and worktree-settings surface: the chat selects its
//! project and checkout, never caller-supplied project or checkout paths.
//! Service edits merge one entry at a time; worktree edits only named fields.
use serde::Deserialize;
use serde_json::{Value, json};
use zeron_proto::{
    AccessMode, ProjectServiceEdit, ProjectTerminalStatus, ProjectTerminalsSnapshot, SandboxLevel,
};
use zeron_rpc::{Caller, RpcError, RpcReply, methods, parse_params};

use super::{CreateWorktreeParams, EngineRpc, ProjectTerminalsParams};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ReadParams {
    chat_id: String,
    #[serde(default)]
    include_config: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct EditParams {
    chat_id: String,
    edit: ProjectServiceEdit,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SandboxReadParams {
    chat_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SandboxEditParams {
    chat_id: String,
    /// Defaults to the calling chat's project.
    #[serde(default)]
    space_id: Option<String>,
    enabled: bool,
    #[serde(default)]
    config: Option<std::path::PathBuf>,
    #[serde(default)]
    host_ports: Vec<u16>,
    #[serde(default)]
    publish_ports: Vec<u16>,
    #[serde(default)]
    read_only: Vec<std::path::PathBuf>,
    #[serde(default)]
    share_github: bool,
    #[serde(default)]
    sign_commits: bool,
}

/// What a sandbox is set up with (`Sandbox` without its derived folders).
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct SandboxSettings {
    #[serde(default)]
    config: Option<std::path::PathBuf>,
    #[serde(default)]
    host_ports: Vec<u16>,
    #[serde(default)]
    publish_ports: Vec<u16>,
    #[serde(default)]
    read_only: Vec<std::path::PathBuf>,
    #[serde(default)]
    share_github: bool,
    #[serde(default)]
    sign_commits: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProjectSandboxParams {
    space_id: String,
    /// `SetProjectSandbox`: build and start it, or remove it.
    #[serde(default)]
    enabled: bool,
    #[serde(flatten)]
    settings: SandboxSettings,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ControlParams {
    chat_id: String,
    service_id: String,
    action: Action,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Action {
    Start,
    Restart,
    Stop,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct WorktreeReadParams {
    chat_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct WorktreeEditParams {
    chat_id: String,
    scope: WorktreeScope,
    #[serde(default)]
    changes: serde_json::Map<String, Value>,
    #[serde(default)]
    reset: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum WorktreeScope {
    Project,
    Checkout,
}

/// The worktree settings page's fields an agent may change. Services and
/// databases are the service tools' (`EditChatService`).
const EDITABLE_WORKTREE_FIELDS: &[&str] = &[
    "branchPrefix",
    "envFiles",
    "envProfile",
    "dependencies",
    "dependencyPaths",
    "installCommand",
    "variables",
    "createCommand",
    "setupCommand",
    "activateCommand",
    "cleanupCommand",
    "removeCommand",
    "commandsInProject",
    "commandTimeoutSeconds",
    "serviceMode",
];

/// What the app's settings page may change: an agent's fields, and the ones
/// about the person's own chats.
pub(super) fn app_editable(key: &str) -> bool {
    EDITABLE_WORKTREE_FIELDS.contains(&key)
        || matches!(key, "renameFromTitle" | "onLastArchive" | "newChatsIn")
}

/// `current` with only the named fields changed.
pub(super) fn with_changes(
    current: zeron_proto::WorktreeSettings,
    changes: serde_json::Map<String, Value>,
) -> Result<zeron_proto::WorktreeSettings, crate::EngineError> {
    let mut value =
        serde_json::to_value(current).map_err(|e| crate::EngineError::Other(e.to_string()))?;
    for (key, change) in changes {
        value[key.as_str()] = change;
    }
    serde_json::from_value(value)
        .map_err(|e| crate::EngineError::Other(format!("Invalid worktree settings: {e}")))
}

impl EngineRpc {
    /// Each run's web servers, by the terminal their process belongs to.
    pub(super) fn fill_ports<'a>(
        &self,
        runs: impl Iterator<Item = &'a mut zeron_proto::ProjectTerminalRun>,
    ) {
        let Some(previews) = &self.previews else { return };
        let found = previews.catalog().snapshot().services;
        for run in runs {
            let Some(terminal) = &run.terminal else { continue };
            run.ports = found
                .iter()
                .filter(|service| service.terminal_id.as_ref() == Some(&terminal.id))
                .map(|service| service.port)
                .collect();
            run.ports.sort_unstable();
        }
    }

    pub(super) fn chat_services_params(
        &self,
        method: &str,
        params: Value,
    ) -> Result<ProjectTerminalsParams, RpcError> {
        let (chat_id, service_id, action, include_config) =
            if method == methods::CONTROL_CHAT_SERVICE {
                let p: ControlParams = parse_params(params)?;
                if p.service_id.trim().is_empty() {
                    return Err(RpcError::BadParams("nonempty serviceId required".into()));
                }
                let action = match p.action {
                    Action::Start => "start",
                    Action::Restart => "restart",
                    Action::Stop => "stop",
                };
                (
                    p.chat_id,
                    Some(p.service_id),
                    Some(action.to_owned()),
                    false,
                )
            } else {
                let p: ReadParams = parse_params(params)?;
                (p.chat_id, None, None, p.include_config)
            };
        let mut target = self.chat_service_target(chat_id)?;
        target.service_id = service_id;
        target.action = action;
        target.include_service_config = include_config;
        Ok(target)
    }

    /// The calling agent's own chat, on this device.
    fn calling_chat(&self, chat_id: &str) -> Result<zeron_proto::Chat, RpcError> {
        if let Caller::Agent { chat } = zeron_rpc::caller()
            && chat.as_deref() != Some(chat_id)
        {
            return Err(RpcError::Failed(
                "Project tools can only act on the calling chat's project".into(),
            ));
        }
        let chat = self
            .workspace
            .chat(chat_id)
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .ok_or_else(|| RpcError::Failed("Project chat not found".into()))?;
        if chat.device_id != self.doc_host.device_id() {
            return Err(RpcError::Failed(
                "Project tools require a chat on this device".into(),
            ));
        }
        Ok(chat)
    }

    fn chat_service_target(&self, chat_id: String) -> Result<ProjectTerminalsParams, RpcError> {
        let space_id = self.calling_chat(&chat_id)?.space_id.ok_or_else(|| {
            RpcError::Failed(
                "This chat has no project; choose a project to use project tools".into(),
            )
        })?;
        Ok(ProjectTerminalsParams {
            space_id,
            chat_id: Some(chat_id),
            include_service_config: false,
            service_id: None,
            action: None,
            config: None,
            checkout_path: None,
            use_project_services: false,
        })
    }

    pub(super) async fn edit_chat_service(&self, params: Value) -> Result<RpcReply, RpcError> {
        let p: EditParams = parse_params(params)?;
        let target = self.chat_service_target(p.chat_id.clone())?;
        self.require_full_access(&p.chat_id, "Editing service commands")?;
        let space = self.local_project_action_space(&target.space_id)?;
        let root = std::path::PathBuf::from(&space.path);
        let checkout = self
            .workspace_files
            .resolve_target(&zeron_proto::WorkspaceTarget {
                space_id: None,
                chat_id: Some(p.chat_id),
                checkout_path: None,
            })
            .await
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .root;
        let profiles = self.project_actions.project_terminals.clone();
        let environments = self.repos.worktree_settings().clone();
        super::adopt_legacy_services(&profiles, &environments, &space.id, &root).await?;
        // A sandboxed project's databases run on the host (`crate::sandbox`):
        // only the person changes them.
        if matches!(zeron_rpc::caller(), Caller::Agent { .. })
            && crate::sandbox::for_path(&root)
                .map_err(|e| RpcError::Failed(e.to_string()))?
                .is_some()
        {
            let database = match &p.edit {
                ProjectServiceEdit::Add {
                    kind,
                    readiness_command,
                    ..
                } => {
                    matches!(kind, zeron_proto::ProjectServiceKind::Database)
                        || readiness_command.is_some()
                }
                ProjectServiceEdit::Update { service_id, .. } => profiles
                    .snapshot(&space.id, &root)
                    .map_err(|e| RpcError::Failed(e.to_string()))?
                    .config
                    .services
                    .iter()
                    .any(|s| &s.id == service_id && s.is_database()),
            };
            if database {
                return Err(RpcError::Failed(
                    "This project is sandboxed and its databases run on this machine, so only you can change them, in Zeron.".into(),
                ));
            }
        }
        let (saved, id) = profiles
            .edit_checkout_service(&environments, &space.id, &root, &checkout, p.edit)
            .await
            .map_err(|e| RpcError::Failed(e.to_string()))?;
        let mut result = snapshot(&space.id, saved, true);
        let service = result["services"]
            .as_array()
            .unwrap()
            .iter()
            .find(|s| s["id"].as_str() == Some(&id))
            .unwrap()
            .clone();
        result.as_object_mut().unwrap().remove("services");
        result["service"] = service;
        result["saved"] = json!(true);
        result["note"] = json!(
            "Configuration saved. Running processes keep their current configuration; use service_restart to apply changes to them."
        );
        Ok(RpcReply::Value(result))
    }

    /// Project sandboxes (`crate::sandbox`) for the calling chat. Any agent
    /// reads them. Setting one up or removing it is for a full-access chat
    /// outside every sandbox (which could run `zeron sandbox` itself), never
    /// one inside: that would let it loosen or drop its own.
    pub(super) async fn chat_sandboxes(
        &self,
        method: &str,
        params: Value,
    ) -> Result<RpcReply, RpcError> {
        let (chat_id, edit) = if method == methods::SET_SANDBOX {
            let p: SandboxEditParams = parse_params(params)?;
            (p.chat_id.clone(), Some(p))
        } else {
            let p: SandboxReadParams = parse_params(params)?;
            (p.chat_id, None)
        };
        if let Caller::Agent { chat } = zeron_rpc::caller()
            && chat.as_deref() != Some(&chat_id)
        {
            return Err(RpcError::Failed(
                "Sandbox tools act for the calling chat only".into(),
            ));
        }
        let chat = self
            .workspace
            .chat(&chat_id)
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .ok_or_else(|| RpcError::Failed("Chat not found".into()))?;
        if chat.device_id != self.doc_host.device_id() {
            return Err(RpcError::Failed(
                "Sandbox tools require a chat on this device".into(),
            ));
        }
        let failed = |e: crate::EngineError| RpcError::Failed(e.to_string());
        let inside = |rpc: &Self| -> Result<bool, RpcError> {
            match rpc.chat_folder(&chat) {
                Some(folder) => Ok(crate::sandbox::for_path(std::path::Path::new(&folder))
                    .map_err(failed)?
                    .is_some()),
                None => Ok(false),
            }
        };
        let space_id = edit
            .as_ref()
            .and_then(|e| e.space_id.clone())
            .or_else(|| chat.space_id.clone());
        let space = space_id
            .map(|id| self.local_project_action_space(&id))
            .transpose()?;
        let mut note = None;
        if let Some(edit) = edit {
            if matches!(zeron_rpc::caller(), Caller::Agent { .. }) && inside(self)? {
                return Err(RpcError::Failed(
                    "This chat runs in a project sandbox, so it can't set up or change sandboxes: the person does, with zeron sandbox".into(),
                ));
            }
            // `enable` runs the devcontainer CLI and podman on this machine.
            self.require_full_access(&chat_id, "Setting up a project sandbox")?;
            let space = space
                .as_ref()
                .ok_or_else(|| RpcError::Failed("Choose a project: this chat has none".into()))?;
            let root = std::path::PathBuf::from(&space.path);
            if edit.enabled {
                note = Some(crate::sandbox::LOGIN_NOTE);
            }
            self.apply_sandbox(
                root,
                edit.enabled.then_some(SandboxSettings {
                    config: edit.config,
                    host_ports: edit.host_ports,
                    publish_ports: edit.publish_ports,
                    read_only: edit.read_only,
                    share_github: edit.share_github,
                    sign_commits: edit.sign_commits,
                }),
            )
            .await?;
        }
        let projects = tokio::task::spawn_blocking(crate::sandbox::statuses)
            .await
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .map_err(failed)?;
        let mut result = json!({
            "projects": projects,
            "chat": {
                "projectId": space.as_ref().map(|s| &s.id),
                "projectPath": space.as_ref().map(|s| &s.path),
                "inSandbox": inside(self)?,
            },
        });
        if let Some(note) = note {
            result["note"] = json!(note);
        }
        Ok(RpcReply::Value(result))
    }

    /// Builds and starts `root`'s sandbox with `settings`, or removes it
    /// (`None`). Blocking and possibly minutes long (an image build); it
    /// finishes even if the caller stops waiting.
    async fn apply_sandbox(
        &self,
        root: std::path::PathBuf,
        settings: Option<SandboxSettings>,
    ) -> Result<(), RpcError> {
        let done = match settings {
            Some(settings) => {
                let config = settings.config.filter(|c| c.is_absolute()).ok_or_else(|| {
                    RpcError::BadParams("config: the absolute path of a devcontainer.json".into())
                })?;
                let worktrees = std::path::PathBuf::from(
                    self.repos.worktree_location_settings().effective_directory,
                )
                .join(root.file_name().unwrap_or_default());
                let sandbox = crate::sandbox::Sandbox {
                    root,
                    worktrees,
                    config,
                    host_ports: settings.host_ports,
                    publish_ports: settings.publish_ports,
                    read_only: settings.read_only,
                    share_github: settings.share_github,
                    sign_commits: settings.sign_commits,
                };
                tokio::task::spawn_blocking(move || {
                    crate::sandbox::enable(sandbox, true).map(|_| ())
                })
                .await
            }
            None => tokio::task::spawn_blocking(move || crate::sandbox::disable(&root)).await,
        };
        done.map_err(|e| RpcError::Failed(e.to_string()))?
            .map_err(|e| RpcError::Failed(e.to_string()))
    }

    /// The app's view of one project's sandbox: its settings and container,
    /// whether sandboxes work on this device, and the project's own
    /// devcontainer config to suggest. Setting one up is the person's: agents
    /// are refused here (they have `SetSandbox`, with its own checks).
    pub(super) async fn project_sandbox(
        &self,
        method: &str,
        params: Value,
    ) -> Result<RpcReply, RpcError> {
        if matches!(zeron_rpc::caller(), Caller::Agent { .. }) {
            return Err(RpcError::Failed(
                "Project sandbox settings are changed in Zeron's project settings".into(),
            ));
        }
        let p: ProjectSandboxParams = parse_params(params)?;
        let space = self.local_project_action_space(&p.space_id)?;
        let root = std::path::PathBuf::from(&space.path);
        if method == methods::SET_PROJECT_SANDBOX {
            if !cfg!(target_os = "linux") {
                return Err(RpcError::Failed(
                    "Project sandboxes need Linux (rootless podman)".into(),
                ));
            }
            self.apply_sandbox(root.clone(), p.enabled.then_some(p.settings))
                .await?;
        }
        let suggested = root.join(".devcontainer/devcontainer.json");
        let (status, build) = tokio::task::spawn_blocking(move || {
            (
                crate::sandbox::status_of(&root),
                crate::sandbox::build_of(&root),
            )
        })
        .await
        .map_err(|e| RpcError::Failed(e.to_string()))?;
        let status = status.map_err(|e| RpcError::Failed(e.to_string()))?;
        Ok(RpcReply::Value(json!({
            "available": cfg!(target_os = "linux"),
            "sandbox": status,
            "build": build,
            "suggestedConfig": suggested.is_file().then_some(suggested),
        })))
    }

    /// Authoring a shell command must not bypass a chat's approval or
    /// read-only/plan settings through Zeron's unsandboxed runners.
    pub(super) fn require_full_access(&self, chat_id: &str, what: &str) -> Result<(), RpcError> {
        if !matches!(zeron_rpc::caller(), Caller::Agent { .. }) {
            return Ok(());
        }
        let chat = self
            .workspace
            .chat(chat_id)
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .ok_or_else(|| RpcError::Failed("Project chat not found".into()))?;
        if chat.config.as_ref().is_some_and(|c| {
            c.access != AccessMode::FullAccess || c.sandbox == SandboxLevel::ReadOnly || c.plan
        }) {
            return Err(RpcError::Failed(format!(
                "{what} requires a chat with full access outside read-only or plan mode."
            )));
        }
        Ok(())
    }

    pub(super) async fn chat_worktree_create_params(
        &self,
        params: Value,
    ) -> Result<CreateWorktreeParams, RpcError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase", deny_unknown_fields)]
        struct Request {
            chat_id: String,
            base: String,
            /// Another project on this device; the chat's own when omitted.
            #[serde(default)]
            space_id: Option<String>,
            #[serde(default)]
            temporary: bool,
        }
        let Request {
            chat_id,
            base,
            space_id,
            temporary,
        } = parse_params(params)?;
        let chat = self.calling_chat(&chat_id)?;
        self.require_full_access(&chat_id, "Creating a worktree")?;
        if base.trim().is_empty() || base.starts_with('-') || base.chars().any(char::is_control) {
            return Err(RpcError::BadParams("Expected a Git base ref".into()));
        }
        let space_id = match space_id {
            Some(id) => id,
            None => self.chat_service_target(chat_id.clone())?.space_id,
        };
        let space = self.local_project_action_space(&space_id)?;
        let mut branch = base;
        if chat.space_id.as_deref() != Some(&space_id) {
            // A sandboxed agent's work stays in its sandbox: another project's
            // worktree, and the setup it runs, would be outside it.
            let folder = self.chat_folder(&chat).unwrap_or_default();
            if crate::sandbox::for_path(std::path::Path::new(&folder))
                .map_err(|e| RpcError::Failed(e.to_string()))?
                .is_some()
            {
                return Err(RpcError::Failed(
                    "This chat runs in its project's sandbox, so it can only create worktrees of that project".into(),
                ));
            }
        } else if branch.starts_with("HEAD") {
            // Git would read HEAD in the project's main folder; the agent
            // means its own checkout. A repository without commits has none.
            let checkout = self
                .workspace_files
                .resolve_target(&zeron_proto::WorkspaceTarget {
                    space_id: None,
                    chat_id: Some(chat_id),
                    checkout_path: None,
                })
                .await?
                .root;
            if let Ok(commit) = self.repos.commit_in(&checkout, &branch).await {
                branch = commit;
            }
        }
        Ok(CreateWorktreeParams {
            repo_path: space.path,
            branch,
            space_id: Some(space_id),
            temporary,
            name: None,
            new_branch: None,
        })
    }

    /// The calling chat's worktree settings: the project defaults and, from
    /// a worktree, what that checkout uses. An edit merges only the fields
    /// it names into the latest saved settings of its scope.
    pub(super) async fn chat_worktree_settings(
        &self,
        method: &str,
        params: Value,
    ) -> Result<RpcReply, RpcError> {
        let (chat_id, edit) = if method == methods::EDIT_CHAT_WORKTREE_SETTINGS {
            let p: WorktreeEditParams = parse_params(params)?;
            (p.chat_id.clone(), Some(p))
        } else {
            let p: WorktreeReadParams = parse_params(params)?;
            (p.chat_id, None)
        };
        let target = self.chat_service_target(chat_id.clone())?;
        if let Some(edit) = &edit {
            // Exactly one of: changes, or reset.
            if edit.reset != edit.changes.is_empty() {
                return Err(RpcError::BadParams(
                    "Pass the changes to make, or reset alone".into(),
                ));
            }
            if let Some(key) = edit
                .changes
                .keys()
                .find(|key| !EDITABLE_WORKTREE_FIELDS.contains(&key.as_str()))
            {
                return Err(RpcError::BadParams(if key == "services" {
                    "Services and databases are edited with the service tools".into()
                } else {
                    format!("Unknown worktree setting: {key}")
                }));
            }
            // Workflow commands run unsandboxed when Zeron creates, prepares
            // or removes a worktree.
            self.require_full_access(&chat_id, "Editing worktree settings")?;
        }
        let space = self.local_project_action_space(&target.space_id)?;
        let root = std::path::PathBuf::from(&space.path);
        let resolved = self
            .workspace_files
            .resolve_target(&zeron_proto::WorkspaceTarget {
                space_id: None,
                chat_id: Some(chat_id),
                checkout_path: None,
            })
            .await
            .map_err(|e| RpcError::Failed(e.to_string()))?
            .root;
        let main = root.canonicalize().ok() == resolved.canonicalize().ok();
        let checkout = (!main).then_some(resolved);
        let profiles = self.project_actions.project_terminals.clone();
        let environments = self.repos.worktree_settings().clone();
        super::adopt_legacy_services(&profiles, &environments, &space.id, &root).await?;
        let saved = edit.is_some();
        if let Some(WorktreeEditParams {
            scope,
            changes,
            reset,
            ..
        }) = edit
        {
            let scoped = match scope {
                WorktreeScope::Project if reset => {
                    return Err(RpcError::Failed(
                        "Project defaults can't be reset; pass the changes to make".into(),
                    ));
                }
                WorktreeScope::Project => None,
                WorktreeScope::Checkout if changes.contains_key("serviceMode") => {
                    return Err(RpcError::Failed(
                        "serviceMode applies to the whole project: use scope project".into(),
                    ));
                }
                WorktreeScope::Checkout => Some(checkout.clone().ok_or_else(|| {
                    RpcError::Failed(
                        "This chat is in the project's main folder, which uses the project defaults: use scope project".into(),
                    )
                })?),
            };
            profiles
                .edit_environment(
                    &environments,
                    &space.id,
                    &root,
                    scoped.as_deref(),
                    move |current| {
                        if reset {
                            return Ok(None);
                        }
                        with_changes(current, changes).map(Some)
                    },
                )
                .await
                .map_err(|e| RpcError::Failed(e.to_string()))?;
        }
        let snapshot = self
            .repos
            .worktree_settings_snapshot(&root, checkout.as_deref())
            .await
            .map_err(|e| RpcError::Failed(e.to_string()))?;
        let mut result =
            serde_json::to_value(snapshot).map_err(|e| RpcError::Failed(e.to_string()))?;
        // Services and databases are the service tools' to show.
        if let Some(map) = result.as_object_mut() {
            map.remove("databases");
            map.remove("appServices");
            for page in ["defaults", "settings"] {
                if let Some(settings) = map.get_mut(page).and_then(Value::as_object_mut) {
                    settings.remove("services");
                }
            }
        }
        result["projectId"] = json!(space.id);
        result["mainFolder"] = json!(main);
        result["worktreeFolder"] =
            json!(self.repos.worktree_location_settings().effective_directory);
        if saved {
            result["saved"] = json!(true);
            result["note"] = json!(
                "Saved. Nothing ran; Zeron uses these settings the next time it creates, prepares, activates or removes a worktree."
            );
        }
        Ok(RpcReply::Value(result))
    }
}

pub(super) fn snapshot(
    space_id: &str,
    snapshot: ProjectTerminalsSnapshot,
    include_config: bool,
) -> Value {
    let services: Vec<_> = snapshot
        .config
        .services
        .iter()
        .map(|service| {
            let run = snapshot.runs.iter().find(|r| r.service_id == service.id);
            let mut value = json!({
                "id": service.id,
                "name": service.name,
                "kind": if service.is_database() { "database" } else { "service" },
                "scope": if service.is_database() { "project" } else { "checkout" },
                "status": run.map(|r| r.status).unwrap_or(ProjectTerminalStatus::Stopped),
                "readiness": run.and_then(|r| r.readiness),
                "progress": snapshot.startups.iter().find(|p| p.service_id == service.id).map(|p| p.message.as_str()),
                "exitCode": run.and_then(|r| r.exit_code),
                "restarts": run.map(|r| r.restarts).unwrap_or(0),
                "message": run.and_then(|r| r.message.as_deref()),
            });
            if include_config {
                let mut config = json!({"name":service.name,"command":service.command,"directory":service.directory,"restartOnFailure":service.restart_on_failure});
                config["dependsOn"] = json!(crate::project_terminals::dependencies(&snapshot.config, service));
                if let Some(readiness) = &service.setup_prerequisite {
                    config["readinessCommand"] = json!(readiness.command);
                    config["readinessTimeoutSeconds"] = json!(readiness.timeout_seconds);
                }
                value["configuration"] = config;
            }
            value
        })
        .collect();
    json!({"projectId":space_id,"checkout":snapshot.checkout,"services":services})
}
