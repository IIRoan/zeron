//! A project's checkouts as one list, and what finishes a worktree: bring it
//! up to date, merge it into the base branch, open a pull request, or check a
//! missing one out again.
//!
//! Nothing here loses work: a dirty worktree isn't merged, conflicts stop in
//! the worktree, and the base branch only ever moves forward to commits it is
//! an ancestor of, never under a checkout with changes.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

use zeron_proto::{
    WorktreeEnvironmentEntry, WorktreeFinish, WorktreeOverview, WorktreeProposal,
    WorktreePullRequestTarget,
};

use crate::checkout_git::{run, state, text};
use crate::repos::checked_out_at;
use crate::{EngineError, Repos};

const FILES_SHOWN: usize = 50;
const SIZE_KEPT: Duration = Duration::from_secs(60);

fn fail(message: impl Into<String>) -> EngineError {
    EngineError::Other(message.into())
}

fn folder_name(path: &Path) -> String {
    path.file_name().unwrap_or(path.as_os_str()).to_string_lossy().into_owned()
}

/// The checkout at `path` before git is asked about it.
fn unread(row: WorktreeEnvironmentEntry, path: &Path, main: bool, base: String) -> WorktreeOverview {
    WorktreeOverview {
        name: folder_name(path),
        main,
        path: row.path,
        branch: row.branch,
        managed: row.managed,
        missing: row.missing,
        state: row.state,
        base,
        ..Default::default()
    }
}

/// `git status --porcelain=v1 -z`: the changed files and how many conflict.
fn changes(status: &str) -> (Vec<String>, u32) {
    let (mut files, mut conflicts) = (Vec::new(), 0);
    let mut records = status.split('\0').filter(|r| !r.is_empty());
    while let Some(record) = records.next() {
        let Some((code, path)) = record.split_at_checked(3) else { continue };
        let code = code.trim_end();
        if code.contains(['R', 'C']) {
            records.next(); // where it was
        }
        if code.contains('U') || matches!(code, "AA" | "DD") {
            conflicts += 1;
        }
        files.push(path.to_owned());
    }
    (files, conflicts)
}

async fn status(checkout: &Path) -> Result<(Vec<String>, u32), EngineError> {
    text(
        checkout,
        // (Reading never takes the index's lock from an agent's own git.)
        &["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=none"],
    )
    .await
    .map(|status| changes(&status))
}

/// How many commits `left` and `right` each have that the other doesn't.
async fn apart(checkout: &Path, left: &str, right: &str) -> Result<(u32, u32), EngineError> {
    let counts = text(
        checkout,
        &["rev-list", "--left-right", "--count", &format!("{left}...{right}"), "--"],
    )
    .await?;
    let mut counts = counts.split_whitespace().map(|n| n.parse().unwrap_or(0));
    Ok((counts.next().unwrap_or(0), counts.next().unwrap_or(0)))
}

impl Repos {
    /// The branch finished work goes into: the remote's default when it is
    /// here too, else main or master, else what the project folder is on.
    pub(crate) async fn base_branch(&self, root: &Path) -> Result<String, EngineError> {
        if let Ok(head) =
            text(root, &["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]).await
            && let Some(name) = head.strip_prefix("origin/")
            && self.branch_exists(root, name).await
        {
            return Ok(name.to_owned());
        }
        for name in ["main", "master"] {
            if self.branch_exists(root, name).await {
                return Ok(name.to_owned());
            }
        }
        self.current_branch(root).await
    }

    /// Whether the base branch already has every commit of `branch`.
    pub(crate) async fn in_base(&self, root: &Path, branch: &str) -> bool {
        let Ok(base) = self.base_branch(root).await else {
            return false;
        };
        base != branch
            && text(
                root,
                &["merge-base", "--is-ancestor", &format!("refs/heads/{branch}"), &format!("refs/heads/{base}")],
            )
            .await
            .is_ok()
    }

    pub(crate) async fn propose_worktree(
        &self,
        root: &Path,
        name: Option<&str>,
        branch: Option<&str>,
    ) -> Result<WorktreeProposal, EngineError> {
        let prefix = self.worktree_settings().defaults(root)?.branch_prefix;
        let (folder, free) = self.allocate_worktree(root, &prefix, name).await?;
        Ok(WorktreeProposal {
            taken: name.is_some_and(|wanted| wanted != free),
            folder: folder.join(&free).to_string_lossy().into_owned(),
            name: free,
            prefix,
            base: self.base_branch(root).await?,
            branch_problem: match branch.map(str::trim).filter(|b| !b.is_empty()) {
                Some(branch) => self.branch_problem(root, branch).await,
                None => None,
            },
        })
    }

    pub(crate) async fn worktree_overviews(
        &self,
        root: &Path,
    ) -> Result<Vec<WorktreeOverview>, EngineError> {
        let base = self.base_branch(root).await?;
        let rows = self.worktree_settings_snapshot(root, None).await?.worktrees;
        let main = std::fs::canonicalize(root)?;
        Ok(futures::future::join_all(rows.into_iter().map(|row| {
            let (base, main) = (base.clone(), &main);
            async move {
                let path = PathBuf::from(&row.path);
                let mut entry = unread(row, &path, path.canonicalize().is_ok_and(|p| &p == main), base);
                if !entry.missing
                    && let Err(error) = self.read_overview(&path, &mut entry).await
                {
                    entry.error = Some(error.to_string());
                }
                entry
            }
        }))
        .await)
    }

    pub(crate) async fn worktree_overview(
        &self,
        root: &Path,
        path: &Path,
    ) -> Result<WorktreeOverview, EngineError> {
        let wanted = path.canonicalize().unwrap_or_else(|_| path.into());
        let row = self
            .worktree_settings_snapshot(root, None)
            .await?
            .worktrees
            .into_iter()
            .find(|row| {
                let path = Path::new(&row.path);
                path == wanted || path.canonicalize().is_ok_and(|p| p == wanted)
            })
            .ok_or_else(|| fail("That folder isn't a checkout of this project."))?;
        let main = std::fs::canonicalize(root)? == wanted;
        let mut entry = unread(row, &wanted, main, self.base_branch(root).await?);
        if !entry.missing {
            let files = self.read_overview(&wanted, &mut entry).await?;
            entry.files = files.into_iter().take(FILES_SHOWN).collect();
            if !entry.main {
                entry.repository = self.github_repo(&wanted).await;
                let refused = self.validate_worktree_removal(root, &wanted, true).await;
                entry.kept = refused.err().map(|error| error.to_string());
            }
        }
        Ok(entry)
    }

    async fn read_overview(
        &self,
        path: &Path,
        entry: &mut WorktreeOverview,
    ) -> Result<Vec<String>, EngineError> {
        let (files, conflicts) = status(path).await?;
        entry.changes = files.len() as u32;
        entry.conflicts = conflicts;
        let git = state(path).await?;
        entry.branch = git.branch.clone().unwrap_or_default();
        entry.head = git.head;
        let Some(head) = entry.head.as_deref() else { return Ok(files) }; // no commits yet
        entry.upstream = git.upstream;
        entry.upstream_ahead = git.ahead.unwrap_or(0) as u32;
        entry.upstream_behind = git.behind.unwrap_or(0) as u32;
        entry.committed_at = text(path, &["log", "-1", "--format=%ct"]).await?.parse().ok();
        let base = format!("refs/heads/{}", entry.base);
        // (The project folder can be detached with no base branch at all.)
        if self.branch_exists(path, &entry.base).await {
            (entry.behind, entry.ahead) = apart(path, &base, head).await?;
            entry.unpushed = text(path, &["rev-list", "--count", "HEAD", "--not", &base, "--remotes"])
                .await?
                .parse()
                .unwrap_or(0);
        }
        if !entry.main && entry.ahead == 0 && !entry.branch.is_empty() && entry.branch != entry.base {
            // Nothing the base lacks: merged, or never worked in. The
            // branch's own log tells them apart, by where it was made.
            // ponytail: a squash or rebase merge isn't recognised; its pull
            // request's state would say so.
            let log = text(path, &["log", "-g", "--format=%H", &format!("refs/heads/{}", entry.branch), "--"])
                .await
                .unwrap_or_default();
            entry.merged = log.lines().next() != log.lines().last();
        }
        Ok(files)
    }

    async fn own_checkout(&self, root: &Path, path: &Path) -> Result<PathBuf, EngineError> {
        let found = self.workspace_checkout(root, path).await;
        found.ok_or_else(|| fail("That folder isn't a checkout of this project."))
    }

    /// The folder's size on disk, counted at most once a minute.
    pub(crate) async fn worktree_size(&self, root: &Path, path: &Path) -> Result<u64, EngineError> {
        static SIZES: LazyLock<Mutex<HashMap<PathBuf, (Instant, u64)>>> = LazyLock::new(Default::default);
        let path = self.own_checkout(root, path).await?;
        tokio::task::spawn_blocking(move || {
            let sizes = || SIZES.lock().unwrap_or_else(|e| e.into_inner());
            let mut kept = sizes();
            kept.retain(|_, (at, _)| at.elapsed() < SIZE_KEPT);
            if let Some((_, size)) = kept.get(&path) {
                return *size;
            }
            drop(kept);
            let size = folder_size(&path);
            sizes().insert(path, (Instant::now(), size));
            size
        })
        .await
        .map_err(|e| fail(e.to_string()))
    }

    /// Check the same constraints when offering Undo and again when it runs.
    pub(crate) async fn check_worktree_restore(
        &self,
        root: &Path,
        path: &Path,
        branch: &str,
    ) -> Result<(), EngineError> {
        let folder = path.file_name().and_then(|n| n.to_str()).unwrap_or_default();
        let (managed, _) = self.allocate_worktree(root, "", None).await?;
        let known = self.worktree_settings().owned_branch(root, path)?.is_some();
        if !crate::repos::valid_worktree_name(folder) || !(known || path.parent() == Some(&*managed)) {
            return Err(fail("Zeron only recreates worktrees in its own worktrees folder."));
        }
        if path.exists() {
            return Err(fail("That folder exists already."));
        }
        if !self.branch_exists(root, branch).await {
            return Err(fail(format!("The branch {branch} is gone, so its worktree can't be recreated.")));
        }
        let list = text(root, &["worktree", "list", "--porcelain", "-z"]).await?;
        if let Some(other) = checked_out_at(&list, branch)
            && crate::sandbox::resolve(Path::new(&other)) != crate::sandbox::resolve(path)
        {
            return Err(fail(format!("The branch {branch} is already checked out in {other}.")));
        }
        Ok(())
    }

    /// Checks a worktree whose folder is gone out again, from its branch.
    pub(crate) async fn restore_worktree(
        &self,
        root: &Path,
        path: &Path,
        branch: &str,
    ) -> Result<(), EngineError> {
        self.check_worktree_restore(root, path, branch).await?;
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        // Git only makes it again once the old entry is gone, and with that go
        // its submodules' commits.
        self.check_submodules(root, path, true).await?;
        self.unregister_worktree(root, path).await?;
        run(root, &["worktree", "add", "--", &path.to_string_lossy(), branch], None).await?;
        let settings = self.worktree_settings();
        let prefix = settings.defaults(root)?.branch_prefix;
        settings.remember(root, path, branch, &prefix)?;
        // Its environment went with the folder. A failure stays on its state.
        if let Err(error) = settings.prepare(root, path, true).await {
            tracing::warn!(%error, worktree = %path.display(), "recreated worktree's environment needs attention");
        }
        Ok(())
    }

    /// The branch and base of a worktree that is ready to be finished.
    async fn finishing(&self, root: &Path, path: &Path) -> Result<(PathBuf, String, String), EngineError> {
        let path = self.own_checkout(root, path).await?;
        if path == std::fs::canonicalize(root)? {
            return Err(fail("This is the project's main checkout, not a worktree."));
        }
        let git = state(&path).await?;
        let base = self.base_branch(root).await?;
        let branch = git.branch.ok_or_else(|| fail("This worktree isn't on a branch."))?;
        if branch == base {
            return Err(fail(format!("This worktree is on {base} itself.")));
        }
        if let Some(operation) = git.operation {
            return Err(fail(format!("Finish or abort the {operation} in this worktree first.")));
        }
        let (files, _) = status(&path).await?;
        if !files.is_empty() {
            return Err(fail(format!(
                "{} has {} uncommitted {}. Commit or stash them first.",
                folder_name(&path),
                files.len(),
                if files.len() == 1 { "change" } else { "changes" }
            )));
        }
        Ok((path, branch, base))
    }

    pub(crate) async fn update_worktree(
        &self,
        root: &Path,
        path: &Path,
    ) -> Result<WorktreeFinish, EngineError> {
        let (path, _, base) = self.finishing(root, path).await?;
        if let Some(stopped) = merge_in(&path, &format!("refs/heads/{base}"), &base).await? {
            return Ok(stopped);
        }
        Ok(WorktreeFinish::Updated { base })
    }

    /// Back to before a merge that stopped on conflicts.
    pub(crate) async fn abort_merge(&self, root: &Path, path: &Path) -> Result<(), EngineError> {
        let path = self.own_checkout(root, path).await?;
        run(&path, &["merge", "--abort"], None).await.map(drop)
    }

    pub(crate) async fn merge_worktree(
        &self,
        root: &Path,
        path: &Path,
        push: bool,
    ) -> Result<WorktreeFinish, EngineError> {
        let (path, branch, base) = self.finishing(root, path).await?;
        let (base_ref, branch_ref) = (format!("refs/heads/{base}"), format!("refs/heads/{branch}"));
        if apart(&path, &base_ref, "HEAD").await?.1 == 0 {
            return Err(fail(format!("{base} already has every commit of {branch}.")));
        }
        // Checked before anything moves, and again right before the base does.
        self.base_checkout(root, &base).await?;
        let remote = if push {
            let remote = text(root, &["config", "--default", "origin", "--get", &format!("branch.{base}.remote")]).await?;
            run(root, &["fetch", "--", &remote, &base], None).await?;
            Some(remote)
        } else {
            None
        };
        if let Some(stopped) = merge_in(&path, &base_ref, &base).await? {
            return Ok(stopped);
        }
        // What the remote has beyond the local base, or its push is refused.
        if let Some(remote) = &remote {
            let theirs = format!("refs/remotes/{remote}/{base}");
            if text(root, &["rev-parse", "--verify", "--quiet", &theirs]).await.is_ok()
                && let Some(stopped) = merge_in(&path, &theirs, &base).await?
            {
                return Ok(stopped);
            }
        }
        let commits = apart(&path, &base_ref, "HEAD").await?.1;
        match self.base_checkout(root, &base).await? {
            // (An ignored file there, such as .env, isn't in its status.)
            Some(checkout) => {
                run(&checkout, &["merge", "--ff-only", "--no-overwrite-ignore", "--", &branch_ref], None).await?
            }
            // Not checked out anywhere. Refused by Git unless it moves forward.
            None => run(root, &["fetch", ".", &format!("{branch_ref}:{base_ref}")], None).await?,
        };
        let push_error = match &remote {
            Some(remote) => run(root, &["push", "--", remote, &format!("{base_ref}:{base_ref}")], None)
                .await
                .err()
                .map(|e| e.to_string()),
            None => None,
        };
        Ok(WorktreeFinish::Merged { base, pushed: push && push_error.is_none(), commits, push_error })
    }

    /// Where the base branch is checked out, if anywhere. An error if that
    /// folder has changes: moving the branch would move files under them.
    pub(crate) async fn base_checkout(&self, root: &Path, base: &str) -> Result<Option<PathBuf>, EngineError> {
        let list = text(root, &["worktree", "list", "--porcelain", "-z"]).await?;
        let Some(checkout) = checked_out_at(&list, base).map(PathBuf::from) else { return Ok(None) };
        let (files, _) = status(&checkout).await?;
        if !files.is_empty() || state(&checkout).await?.operation.is_some() {
            return Err(fail(format!(
                "{} is on {base} and has uncommitted changes. Commit or stash them there first.",
                if std::fs::canonicalize(&checkout)? == std::fs::canonicalize(root)? {
                    "The main checkout".into()
                } else {
                    folder_name(&checkout)
                }
            )));
        }
        Ok(Some(checkout))
    }

    async fn confirmed_push_url(
        &self,
        root: &Path,
        path: &Path,
        expected: &WorktreePullRequestTarget,
    ) -> Result<String, EngineError> {
        let changed = || fail("The pull request target changed. Close this dialog and review it again.");
        let git = state(path).await?;
        if git.branch.as_ref() != Some(&expected.branch)
            || git.head.as_ref() != Some(&expected.head)
            || self.base_branch(root).await? != expected.base
            || self.github_repo(path).await.as_ref() != Some(&expected.repository)
        {
            return Err(changed());
        }
        // A separate pushurl can redirect origin or fan out to several repositories.
        let url = text(path, &["remote", "get-url", "--push", "--all", "origin"]).await?;
        // Only pass credential-free GitHub URLs to the push process.
        let slug = ["https://github.com/", "http://github.com/", "ssh://git@github.com/", "git@github.com:"]
            .into_iter()
            .find_map(|prefix| url.strip_prefix(prefix))
            .ok_or_else(changed)?
            .trim_end_matches('/');
        if !slug.strip_suffix(".git").unwrap_or(slug).eq_ignore_ascii_case(&expected.repository) {
            return Err(changed());
        }
        Ok(url)
    }

    /// Pushes the branch to origin and opens the pull request there: never in
    /// a fork's parent, which `gh` would pick by itself.
    pub(crate) async fn open_pull_request(
        &self,
        root: &Path,
        path: &Path,
        expected: &WorktreePullRequestTarget,
        title: &str,
        body: &str,
        draft: bool,
    ) -> Result<WorktreeFinish, EngineError> {
        if title.trim().is_empty() {
            return Err(fail("Give the pull request a title."));
        }
        let (path, _, _) = self.finishing(root, path).await?;
        let url = self.confirmed_push_url(root, &path, expected).await?;
        let (branch, base) = (&expected.branch, &expected.base);
        if apart(&path, &format!("refs/heads/{base}"), &expected.head).await?.1 == 0 {
            return Err(fail(format!("{branch} has no commits that {base} doesn't.")));
        }
        // Neither HEAD nor origin should be resolved anew by the push.
        let remote_ref = format!("refs/heads/{branch}");
        let refspec = format!("{}:{remote_ref}", expected.head);
        run(&path, &["push", "--no-follow-tags", "--", &url, &refspec], None).await?;
        self.confirmed_push_url(root, &path, expected).await.map_err(|error| {
            fail(format!("The branch was pushed but no pull request was opened. {error}"))
        })?;
        crate::checkout_git::verify_publication(&path, &url, branch, &expected.head)
            .await
            .map_err(|error| fail(format!("The branch was pushed but no pull request was opened. {error}")))?;
        let url = crate::source_control::create_pull_request(&path, expected, title.trim(), body, draft).await?;
        Ok(WorktreeFinish::PullRequest { url })
    }
}

/// Merges `from` into the checkout's branch. `Some` when it stopped on
/// conflicts, which stay in this checkout to be resolved or aborted.
async fn merge_in(path: &Path, from: &str, base: &str) -> Result<Option<WorktreeFinish>, EngineError> {
    let Err(error) = run(path, &["merge", "--no-edit", "--no-overwrite-ignore", "--", from], None).await else {
        return Ok(None);
    };
    let files = text(path, &["diff", "--name-only", "--diff-filter=U", "-z"]).await?;
    let files: Vec<String> = files.split('\0').filter(|f| !f.is_empty()).map(str::to_owned).collect();
    if files.is_empty() {
        // Stopped by something else, such as a hook: back to where it was.
        if state(path).await?.operation.as_deref() == Some("merge") {
            let _ = run(path, &["merge", "--abort"], None).await;
        }
        return Err(error);
    }
    Ok(Some(WorktreeFinish::Conflicts { base: base.to_owned(), files }))
}

/// Blocks on disk, as `du` counts them; links aren't followed.
fn folder_size(path: &Path) -> u64 {
    let (mut size, mut folders) = (0, vec![path.to_owned()]);
    while let Some(folder) = folders.pop() {
        for entry in std::fs::read_dir(folder).into_iter().flatten().flatten() {
            let Ok(meta) = entry.metadata() else { continue };
            if meta.is_dir() {
                folders.push(entry.path());
            }
            #[cfg(unix)]
            {
                size += std::os::unix::fs::MetadataExt::blocks(&meta) * 512;
            }
            #[cfg(not(unix))]
            {
                size += meta.len();
            }
        }
    }
    size
}
