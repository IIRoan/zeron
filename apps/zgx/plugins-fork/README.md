# Linux fork plugins

These independent zgx plugins carry the fork's customizations. Upstream's
own files stay as upstream ships them: `ui/`, `plugins-sdk/`,
`plugins-builtin/`, `plugins-dev/` and `docs/`.

| Plugin | Changes |
| --- | --- |
| `zeron-git` — Zeron Git (Fork) | The original fork's Git controls, grouped staging, branch/stash operations, discard recovery, and syntax/character highlighting. Includes its own diff components. |
| `project-services` — Project Services | The existing engine's service manager, output, service settings and shared databases (its own draft-safe sheet), and the project's worktree settings (project defaults and each worktree's: branch names, env files, dependencies, setup workflow, app services, advanced) as a section of the project's settings page. |
| `project-services` additions (1.2) | Each app service's **Start after** (`dependsOn`: databases and other app services), and startup progress from the engine's `startups` ("Waiting for …"); Stop also ends a start. |
| `project-sandbox` — Project Sandbox | The project's devcontainer sandbox: its section of the project's settings page (config, host and published ports, read-only files, GitHub login, commit signing; Turn on, Apply and rebuild, Turn off), and a tab with its container, what it reaches and publishes, build progress, the build log and a Rebuild that asks first. |
| `windows-vm` — Windows VM | The project's Windows VM: its section of the project's settings page (the services that start with it, automatic ports, ports either way, the viewer; Connect, Start, Stop, Reconnect services, Disconnect), and a panel tab with the state, the live screen (**Open desktop**), what is open, which services it reaches, which chat uses it, what is wrong, a timeline and a command to run in PowerShell. |
| `pr-review` — PR Review | A pull request, draft or not, reviewed full screen (its page) or beside a chat (the chat's panel home has its branch's pull request), as GitHub's review reads: Viewed boxes and a count, every file's diff in one scroll beside the file list, comments on a range of lines. Questions written under lines (or on highlighted code) go together to a matching chat or start one in the PR checkout; a review thread's Fix with agent asks that chat to make the change, or just answer it there, never on GitHub; answers show beside the review. Its home lists your chats with their pull requests, a chat's submodule ones beside its own (closed and merged chats folded away), then your other open ones in your projects' repositories and their submodules' (SSH host aliases such as `github-work` read as GitHub); it opens with its lists as last seen (kept in the plugin's store) and freshens them behind, searches anyone's as you type, and has a switch per repository. Signs in with a GitHub token (kept in the plugin's store until Sign out), so private repositories work without gh. Its Summary opens with what to do next (checks failing, threads open, a draft, changes asked for, checks running), the failed checks (each with GitHub's failure line, its job log from the failure on, Re-run, Fix with agent), a short overview written by the chat, an AI review (a model you choose with the composer's model picker reviews the change in a chat of its own, in the checkout of the chat on its branch; its findings are posted on GitHub from your account as one review, each on its line, the ones off the diff in the review's summary), and stacked pull requests. Code has a since-your-last-look filter (accent dots on files changed since), open-thread stepping, Fix all with agent, Review with agent (the chat's findings, asked for as JSON, shown on their lines with Fix, Ask, Add to my review, Dismiss), a pending review (comments kept, then sent at once as comment, request changes or approve), suggested changes and Apply with agent, the whole file around a diff, generated files (lockfiles, snapshots, dist, vendor) folded, resolved threads folded to a line, long threads shortened, reactions, and keys (`j`/`k` files, `n`/`p` threads, `v` viewed, `1`–`3` tabs, `?`). Merge has Merge when ready (GitHub's auto-merge, where the repository allows it) and, once merged, Revert. Home sorts your pull requests into drafts, failing, changes asked, ready and waiting, lists the ones that ask for your review, and notifies (every two minutes while Zeron runs; a switch in its settings) when yours are approved, get changes asked, fail or merge, and when your review is asked for. Job logs come through `curl` (`zeron.run`), the token on its stdin, because the plugin network refuses GitHub's redirect to its log storage. Copies the GitHub plugin's viewer (`upstream-copies.txt`); the window's highlighted text comes from the fork's `plugin.<id>.selection` host action (with `clipboard`). |
| `linux-workbench` — Linux Workbench | Screen overrides for the original fork layout and look: activity rail and full-height tools left, chats/projects right, flush columns in the theme's own colours, the title bar's controls over the chat list, and Services in the left tools panel. The rail opens Sandbox and Windows VM when they're on; each chat keeps its own files panel width and shell dock height. Settings → Projects: a project's row (or its gear and menu in the chat list) opens its settings page, where the plugins put their sections (`slot:linux-workbench.project-environment`, `slot:linux-workbench.project-settings`, the project as `zeron.context("project")`); a plugin opens it with `zeron.open { settings = "project:<id>" }`. |

The engine does the work for every one of them (the services manager,
`crates/engine/src/sandbox.rs`, `crates/engine/src/windows_vm.rs`, the Git
implementation); agents use the same through MCP (`service_*`, `sandbox_*`,
`vm_*`). These plugins are the person's side of it.

## The SDK and the fork's addition

Each shared module has one source file. Each row of `shared-files.txt`
names that file relative to `apps/zgx`, then the plugin directories where
it ships. The release bundler copies the files into independent snapshots.
The engine hashes the same files at their destination paths. The shell
tests use those snapshots too.

For local plugin development, run the bundler below with a fresh resources
directory and load the plugin from its `plugins-builtin/` directory.
Plugins that use the fork API load both SDK modules together.

```lua
local zeron = require("./fork_sdk")(require("./zeron")("my-plugin"), "my-plugin")
```

`fork_sdk.luau` adds `zeron.workbench(method, context, params)`, the
project tools gateway below, and `zeron.ports.parse`/`format` and
`zeron.words` for port and name lists written as the engine reads them.

## Shared project code

Edit `plugins-fork/fork_project.luau` for project context and errors. Sandbox
and Windows VM also use its reader to share polling between settings and
the panel. Services keeps its own polling because pending operations and
snapshots belong to a checkout, while editor state belongs to a session.

The same file holds what those three plugins' views share, so they look and
behave alike: `Project.showing(zeron, box)` (every view's timers ask it: a
closed panel keeps its tab built, and a hidden one must not start `winvm` or
`podman`), `Project.problem(m, title, unread)` and `Project.unread(m, icon, title)`
(an error for the status control below, or in an empty view's place),
`Project.loading(text)` and `Project.choice(on, props)` (a picked row in the
settings nav's look). Empty states use `@ds/empty_state`.

Edit `zeron-git/ui/context_menu.luau` for the Wayland menu used by Git and
Services. Only Git's copy participates in the upstream three-way merge.
Run `python3 scripts/tests/test_fork_package.py` from the repository root
to check the staged files against the engine inventory.

## Problems

Nothing that goes wrong takes room from the content. Each surface has one
small control in its toolbar, head or footer (`fork_notice.luau`: a
triangle in the problem's tone, beside the bar's empty space so its
neighbours stay put), there only while there's something to say. Pressing it opens
the words, what to do about it (Try again, Reconnect services) and Dismiss.

- What the person just pressed, a retry included, opens it by itself
  (`eager`), up to ten seconds after (`since`); a read in the background never does, since
  opening takes the focus. Screen readers hear every one as it comes.
- A failed read that leaves nothing to show is said where the content
  would be (`@ds/empty_state`, with Try again), and only there.
- A problem that a read finds goes when a read succeeds; one from an action
  stays until dismissed or the next action.
- Stopping or losing something asks in a dialog, never in the page.
- What belongs to one row stays in it (a file's diff, a check's log), and
  so do the editor's strips for a file changed or deleted on disk: they
  hold the choice that keeps unsaved edits.

## Motion

Each plugin except PR Review carries `fork_motion.luau`. Whatever moves content uses it, so it moves as Zeron's
own lists and panels do (`@ds/motion`'s pace and ease, and Reduce motion):

- `fm.each(list, key, build, opts)`: a keyed list whose rows slide to new
  places, fade in and fade out (a staged file sliding to Staged). A row is
  built again as its item changes (a moving `ui.each` builds a row once).
  `fm.rows(opts)` gives `ui.each` the same motion when its rows read their
  items live.
- `fm.show(on, node, box?)`: `ui.show` whose room opens and closes as it
  fades. `fm.fade(on, node)`: a control that fades where it stands.
- `fm.swap(opts)`: `ui.presence` options for content replacing other
  content (the old fades, then the new).

## The project tools gateway

`zeron.workbench` calls one of a bounded list of engine methods through the
host (`src/plugins/workbench.rs`): no IPC token or general engine RPC is
lent. `context` names a known `session` or `project`; the host resolves the
device, folder and project from its own records, overwriting whatever the
plugin sent, and an optional captured `scope = { device, project, cwd }`
refuses a checkout switch while a form or menu from before is open. The
plugin's grants and content hash are checked on every call.

| Group | Methods | Needs |
| --- | --- | --- |
| Git | `GetCheckout*`, `SetCheckoutStaged`, `CommitCheckoutStaged`, `RunCheckoutGitAction`, discard and restore, `ListGitHistory`, `SearchGitHistory`, `ListRefs`, `HighlightGitDiff` (answered by the host) | `sessions.read`, `files.read`, `commands: ["git"]` |
| Services | `GetProjectTerminals`, `SaveProjectTerminals`, `ControlProjectTerminals`, worktree settings and setup, `DeleteWorktree` (branch kept), `ProjectServiceTerminal` (a configured service's own PTY only) | `sessions.read`, `files.read`, `commands: ["sh"]` |
| Project sandbox | `GetProjectSandbox`, `SetProjectSandbox` | the same as Services |
| Windows VM | `GetProjectWindowsVm`, `SetProjectWindowsVm`, `ControlProjectWindowsVm` (start, stop, restart, force stop, view, exec, launch, files, ISO, snapshots, clipboard, picture, screenshot, history step, diagnostics; no raw input) | the same as Services |

The sandbox and the VM are project-wide: they're addressed by the project
alone. A VM screenshot comes back as a `host:` image the host decoded
(`plugin/<id>/windows-vm/<device>/<project>`), replaced in place by the
next one, since a plugin reads no file outside its folder.

## Bundling and installing

The demo and Linux beta bundle these folders as separate plugins. Settings -> Customize
-> Plugins enables or disables each one. Disabling Linux Workbench restores
the stock layout; Git and Services can also run in the stock interface.
The stock Git and GitHub plugins are disabled to avoid duplicate controls.

For a new release, `scripts/bundle-fork-plugins.py --resources <release>`
checks its bundle (the folder holding `ui/`, beside the app); add `--apply` to copy these separate plugin folders.
The bundler also includes the shared file-icon SVGs and their licence in
Zeron Git's folder, so its file icons can load inside the plugin's snapshot.
Keep the stock Git/GitHub plugin switches off. Their implementations remain
available for switching back.

The native host supplies a bounded project-tools SDK and shared syntax
parser. All custom presentation and controls live in these plugin folders.
No regular Zeron profile, project configuration, or provider login is copied
into the demo.

Git selection follows the original GPUI panel: Ctrl/Command toggles entries,
Shift extends a range, and row actions apply to the selected entries on the
same index/worktree side. Queued writes move ordinary files immediately,
keep their selection, and reconcile against Git before enabling other writes
after a failure. Conflicts require confirmation if markers remain.

Services opens from the left activity rail, alongside Explorer and Source
Control. Its filterable vertical list uses the app's normal selection,
status, buttons and context menus. Output is beside the list in wide panels
and below it in narrow panels. The chat has no Services dock. Ordinary shell
terminals have a separate optional bottom dock, toggled with Ctrl+J.
Project settings use section navigation beside the form; app-service settings
remain independent from environment and database settings.
Both tool plugins carry a private copy of the design-system context menu
with a larger invisible anchor, avoiding a degenerate Wayland positioner
when a popup opens near the bottom of the window.

Linux Workbench makes dropdown and menu surfaces opaque using the current
theme's solid menu colour, while retaining the window's glass setting. Git
and Services apply the same popup tokens in their own views so their menus
also remain opaque when Linux Workbench is disabled.

The Files pane is the tree and the editor side by side under one band: the
tree's filter and tools at the left, the file's name and actions at the right.
A file chosen in the tree opens in that tab, or in one of its own while the
tab has unsaved edits. Narrow panes show one or the other. Find in Files takes
the tree's place, with a replace across files that has one undo and never
writes a file with unsaved edits (`screens/files_replace.luau`). File
operations and editor state still use Zeron's existing workspace.

## A tab's frame

Every pane has one frame, `require("@ds/pane")`: a 36 toolbar, an optional
strip, then 28 rows, or one state in their place (empty, loading, failed,
waiting). A plugin gives the contents:

```lua
local Pane = require("@ds/pane")
zeron.tab("services", Pane.tab {
	toolbar = function(tab) return { Pane.Meta { "3 services" }, Pane.Space(), Button { "Start all", size = "sm" } } end,
	state = function(tab) return if failed() then { kind = "error", title = "…", detail = "…", actions = { … } } else nil end,
	body = function(tab) return Pane.List { … } end,
})
```

`state` is asked again as what it reads changes. A function given to
`zeron.tab` still draws its whole tab, as before.

The [complete porting map](PORTING.md) accounts for all 34 fork-only commits,
with individual feature destinations, validation boundaries and native
framework differences. Workspace search, recent/fuzzy branch checkout,
confirmed missing-branch creation, persistent per-repository commit drafts,
local project icons and offline release notes are included.

On Linux this app is **Zeron** itself (`zeron`, application id
`sh.zeron.app`): a window on the engine `zeron-host.service` runs on the
regular profile (`~/.zeron`, port 27654), which it never starts or manages.
It was installed separately as Zeron Beta, with a profile of its own, until
upstream retired the GPUI app in v0.3.20.

Build `apps/zgx` with `--features beta` (upstream's name for the Zeron app's
build: production's edge and sign-in), and from the same commit the engine
(`cargo build --release -p zeron --bin zeron-engine`), the phone gateway
(`-p zeron-rpc --bin zeron-remote`) and the sandbox helper.
`scripts/install-linux-fork.py --app <binary> --native-source <manifest>
--engine <zeron-engine> --remote <zeron-remote> --sandbox-helper <helper>`
checks the package; `--apply` installs it into
`~/.local/share/zeron-linux-fork/releases/`, switches `current`, and makes
`~/.local/bin/zeron` the fork's launcher (`scripts/launch-zeron.py`). The
native-source manifest maps every `apps/zgx/src/*.rs` path (recursively,
relative to the repository root) to its SHA-256 at build time. The engine's
`--build-id` must name this checkout's commit. A release is flat, as the
Linux tarball is: the app as `zeron`, with `ui/`, `plugins-builtin/` and
`zeron-engine` beside it; the app runs its engine commands (`zeron headless`,
`zeron mcp`) in `zeron-engine`. The installer seeds stock Git/GitHub switches
off only for a profile without decisions. About & updates says updates come
from the fork's installer. `zeron --status` lists this install's windows;
`zeron --stop` stops them.

After updating `docs/releases/changelog.json`, refresh the offline plugin
snapshot with `python3 apps/zgx/scripts/snapshot-fork-release-notes.py --apply`.
Without `--apply`, the command only checks that they match.
