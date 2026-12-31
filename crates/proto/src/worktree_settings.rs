//! Device-private project defaults and checkout-specific environment settings.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const MAX_WORKTREE_COMMAND_TIMEOUT_SECONDS: u64 = 7200;
/// A worktree operation can execute several workflows in sequence. Keep the
/// host reply and UI progress budgets in sync with the per-command limit.
pub const WORKTREE_OPERATION_TIMEOUT_SECONDS: u64 =
    4 * MAX_WORKTREE_COMMAND_TIMEOUT_SECONDS + 120;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeEnvMode {
    #[default]
    Copy,
    Link,
    Follow,
    Skip,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeEnvFile {
    pub path: String,
    #[serde(default)]
    pub mode: WorktreeEnvMode,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeDependencyMode {
    #[default]
    Install,
    Link,
    Copy,
    Skip,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeServiceMode {
    #[default]
    FollowActive,
    Parallel,
}

/// What happens to a worktree when its last open chat is archived.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeArchiveChoice {
    #[default]
    Ask,
    Keep,
    Remove,
}

/// Where the project's new chats start unless told otherwise.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NewChatCheckout {
    #[default]
    Worktree,
    Main,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct WorktreeSettings {
    pub branch_prefix: String,
    pub env_files: Vec<WorktreeEnvFile>,
    /// Follow-mode files share a private profile with this name.
    pub env_profile: String,
    pub dependencies: WorktreeDependencyMode,
    pub dependency_paths: Vec<String>,
    /// Empty means detect Bun, pnpm, Yarn, or npm from the checkout's lockfile.
    pub install_command: String,
    pub variables: BTreeMap<String, String>,
    /// Optional replacement for Git worktree creation, run in the project root.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub create_command: String,
    pub setup_command: String,
    pub activate_command: String,
    pub cleanup_command: String,
    /// Optional replacement for Git worktree removal, after cleanup, in the project root.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub remove_command: String,
    pub commands_in_project: bool,
    pub command_timeout_seconds: u64,
    pub service_mode: WorktreeServiceMode,
    /// Project-wide choices, kept in the project defaults only. None is what
    /// an app that doesn't know them sends: the saved choice then stays.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rename_from_title: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub on_last_archive: Option<WorktreeArchiveChoice>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub new_chats_in: Option<NewChatCheckout>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub require_successful_setup: Option<bool>,
    /// A checkout's own app services: None inherits the project's, Some(empty)
    /// disables them. Project services and databases are stored only in the
    /// project service profile, so saving these settings never changes them.
    pub services: Option<crate::ProjectTerminalConfig>,
}

impl Default for WorktreeSettings {
    fn default() -> Self {
        Self {
            branch_prefix: "zeron/".into(),
            env_files: Vec::new(),
            env_profile: "shared".into(),
            dependencies: WorktreeDependencyMode::Install,
            dependency_paths: vec!["node_modules".into()],
            install_command: String::new(),
            variables: BTreeMap::new(),
            create_command: String::new(),
            setup_command: String::new(),
            activate_command: String::new(),
            cleanup_command: String::new(),
            remove_command: String::new(),
            commands_in_project: false,
            command_timeout_seconds: 900,
            service_mode: WorktreeServiceMode::FollowActive,
            rename_from_title: None,
            on_last_archive: None,
            new_chats_in: None,
            require_successful_setup: None,
            services: None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeSetupPhase {
    #[default]
    NotPrepared,
    Preparing,
    Ready,
    Failed,
    Interrupted,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeSetupState {
    pub phase: WorktreeSetupPhase,
    pub step: String,
    pub error: Option<String>,
    pub log_available: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeEnvironmentEntry {
    pub path: String,
    pub branch: String,
    pub has_overrides: bool,
    pub managed: bool,
    pub state: WorktreeSetupState,
    /// The folder was deleted outside Zeron; its branch may still be there.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub missing: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeSettingsSnapshot {
    /// Only returned for the chat waiting on this checkout.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_setup: Option<PendingWorktreeSetup>,
    pub defaults: WorktreeSettings,
    pub settings: WorktreeSettings,
    pub checkout: Option<String>,
    pub has_overrides: bool,
    pub detected_env_files: Vec<String>,
    pub detected_dependency_paths: Vec<String>,
    pub detected_install_command: String,
    pub detected_workflow: Option<String>,
    pub worktrees: Vec<WorktreeEnvironmentEntry>,
    /// The project's shared databases. Missing from engines without
    /// `project-databases-v1`.
    #[serde(default)]
    pub databases: Vec<crate::ProjectTerminalService>,
    /// App services that apply to the selected page: the checkout's own list,
    /// or the project's.
    #[serde(default)]
    pub app_services: Vec<crate::ProjectTerminalService>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingWorktreeSetup {
    pub message_id: String,
    pub attempt: String,
    pub error: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WorktreeSetupChoice {
    Retry,
    StartAnyway,
    Cancel,
}

/// One question or action about a project's checkouts (`ProjectWorktrees`).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum ProjectWorktreesOp {
    /// A free name for a new worktree, or whether `name` is free. Nothing is
    /// reserved: a name taken before the chat is sent falls back to another.
    Propose {
        #[serde(default)]
        name: Option<String>,
        /// A branch the person typed, to be told now if it can't be made.
        #[serde(default)]
        branch: Option<String>,
    },
    List,
    ResolveSetup {
        chat_id: String,
        attempt: String,
        choice: WorktreeSetupChoice,
    },
    /// One checkout, with its changed files.
    Status { path: String },
    /// The folder's size on disk. Read when asked, never by itself.
    Size { path: String },
    /// Checks a missing worktree out again from its branch.
    Restore { path: String, branch: String },
    /// Merges the base branch into the worktree's.
    Update { path: String },
    /// Gives up a merge that stopped on conflicts.
    Abort { path: String },
    /// Updates the worktree's branch, then moves the base branch forward to it.
    Merge {
        path: String,
        #[serde(default)]
        push: bool,
    },
    PullRequest {
        path: String,
        /// Required even from older clients. A path alone never authorizes a push.
        expected: WorktreePullRequestTarget,
        title: String,
        #[serde(default)]
        body: String,
        #[serde(default)]
        draft: bool,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorktreePullRequestTarget {
    pub branch: String,
    pub head: String,
    pub base: String,
    pub repository: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeProposal {
    pub name: String,
    pub prefix: String,
    pub folder: String,
    pub base: String,
    /// A folder or branch already uses the name that was asked about.
    pub taken: bool,
    /// What is wrong with the branch that was asked about.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch_problem: Option<WorktreeBranchProblem>,
}

/// Why a new worktree can't get the branch that was typed for it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum WorktreeBranchProblem {
    Invalid,
    /// It is there already; `checkout` is the folder it is checked out in.
    Exists { checkout: Option<String> },
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeOverview {
    pub path: String,
    pub name: String,
    pub branch: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<String>,
    /// Origin's GitHub owner/name. Only Status fills this.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repository: Option<String>,
    /// The project's own folder.
    pub main: bool,
    pub managed: bool,
    pub missing: bool,
    pub state: WorktreeSetupState,
    /// The branch finished work goes into; ahead and behind compare with it.
    pub base: String,
    pub ahead: u32,
    pub behind: u32,
    pub upstream: Option<String>,
    pub upstream_ahead: u32,
    pub upstream_behind: u32,
    /// Uncommitted files, untracked ones included.
    pub changes: u32,
    pub conflicts: u32,
    /// Commits on no remote and not in the base branch.
    pub unpushed: u32,
    /// It had commits of its own and the base branch has them all.
    pub merged: bool,
    /// The last commit, in Unix seconds.
    pub committed_at: Option<i64>,
    /// The first changed files; only `Status` fills these.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<String>,
    /// Why it can't be removed now, whatever is discarded, such as commits
    /// only its submodule has. Only `Status` fills this.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kept: Option<String>,
    /// Why Git couldn't read this checkout. Its counts are unknown, not zero.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum WorktreeFinish {
    Updated { base: String },
    Merged {
        base: String,
        pushed: bool,
        commits: u32,
        /// The merge is done; only the push that was asked for isn't.
        push_error: Option<String>,
    },
    /// Stopped in the worktree, mid-merge. The base branch is untouched.
    Conflicts { base: String, files: Vec<String> },
    PullRequest { url: String },
}
