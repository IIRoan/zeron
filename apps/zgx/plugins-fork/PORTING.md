# Fork history and zgx demo feature map

Audited against `b7218f40` and the merged upstream tag `v0.2.136`
(`35561ead`). `git log --no-merges HEAD --not v0.2.136` identifies all
34 fork-only commits reachable from this checkout. Upstream commits and
merge commits were checked through their resulting source, rather than
counted again as fork features. The current uncommitted plugin work is
included below as well.

The presentation is owned by three independently switchable plugins:
Linux Workbench, Project Services, and Zeron Git (Fork). The bundled stock
Git and GitHub plugins remain disabled. Stock zgx UI and built-in plugin
source directories are unchanged.

The latest layout choice supersedes the original bottom Services bar:
the tools' rail is at the left with their panel beside it, **Services** among
its tabs, then the chat. Projects/chats stay on the right. Services has a vertical filterable list
and adjacent output, stacking vertically in narrow panels. Ordinary shell
terminals have their own optional dock; Services never occupies that dock.

## Feature inventory

| Fork behaviour | Demo implementation | Evidence and limits |
| --- | --- | --- |
| Tools left; project chats right; remembered widths | `linux-workbench/screens/{shell,page,sidebar,fork_layout,prefs}.luau` | Geometry and restart checks. Preferences use engine-owned plugin storage so new signed plugin paths retain them. |
| File hierarchy, full checkout path and breadcrumbs | `linux-workbench/screens/files.luau`, `files_pane.luau` | Nested files opened in the real UI; directory and clickable breadcrumbs retained. A file picked in the tree opens in its own tab, or goes to the tab that has it; the Files tab keeps the tree (`a_file_picked_in_the_explorer_opens_in_its_own_tab`). Tree and editor share one band. |
| Files added show at once in a big checkout; a Refresh button | Engine `crates/engine/src/workspace_files.rs` (`WatchPlan::Folders`, Linux); Refresh files in the root row's menu, `linux-workbench/screens/files.luau` | Upstream stops watching a checkout over `MAX_WATCH_DIRS` folders and re-reads it every two minutes, and counts what git ignores (`node_modules`, `target`) towards that limit, so most monorepos qualified. The fork watches only the folders git doesn't ignore, one watch per folder, plus folders made later, as the search index does. It falls back to upstream's re-read only if those alone are over the limit. Refresh lists the folder again and repeats the tree's filter search, which also repeats as the folder changes. |
| File operations, editor tabs, save/conflict handling and unsaved close guard | Existing zgx workspace/editor, reached through the layout plugin | Reuses the engine workspace protocol; no second file store or editor. |
| Editor find; content search with case, word, regex, globs, folder and ignored-file controls | Existing zgx editor, a scoped file-viewer adapter, and `linux-workbench/screens/files_search.luau`; bounded `files.search_content` native bridge | Real files, invalid regex, ignored files, include/exclude/folder, and UTF-8 match navigation and focused-editor Ctrl+F checked. |
| Staged/unstaged/conflict groups, Ctrl/Shift selection, queued staging, partial files, submodules | `zeron-git/{selection,staging,workbench,fork_changes}.luau` | Real index and UI checks; failed queue and conflict-marker regressions. Repository/index sides stay separate. |
| Syntax and changed-character highlights, split/unified diffs, wrapping | `zeron-git/ui/*`, `src/plugins/highlight.rs` | Shared fork syntax parser, full-document context, UTF-8 regression checks. |
| No Git History tab or commit graph | `zeron-git/commit.luau`, the commit page of upstream's `history.luau` | A sync that conflicts in upstream's History view or graph keeps them out. Individual commits still open from the History menu, including incoming and outgoing commits. |
| All Git commands, history, stashes, remotes, recoverable discard and conflict actions | `zeron-git/{commands,command_items,grouped_menu,view}.luau`; existing checkout engine | 45 commands in grouped menus and searchable commands. Existing engine integration covered discard/undo, stashes and local bare remotes; no external GitHub mutation. |
| Recent/fuzzy/full-ref branch picker; create a missing branch | `zeron-git/{branch_choices,branches}.luau` | Real recent/all/fuzzy search and confirmed branch creation. Destructive actions retain captured HEAD, branch, repository and checkout. |
| Commit drafts per repository; confirmation before staging an empty index; commit/push sequencing | `zeron-git/workbench.luau` | Stable storage survives tool changes; index-only commit and empty-index cancellation checked. Regression checks that push receives the new commit's HEAD and later typing survives completion. |
| Services, independent Start/Stop/Restart, live PTYs, readiness and shared databases | `project-services/{init,model,view,editor}.luau`; existing service manager | Sidebar controls, clicked-service targeting, retained output, separate pending states. Stop app services keeps databases; explicit Stop all includes them. |
| Foreground checkout handoff; hidden panel keeps services running | `project-services/init.luau` | Selection/focus owns activation, independently of whether Services or shell output is visible. Polls and settings reads do not activate checkouts. Engine retains process-group, port handoff and crash retry rules. |
| Project defaults and checkout overrides, env handling, dependency policies, variables and lifecycle commands | `project-services/worktrees.luau` and existing worktree engine | Section navigation, drafts across pages, selected-page saves, setup/logs, service overrides/inheritance checked. App services save independently from environment settings. |
| Worktree removal preserves branch/history; rejects dirty checkout unless confirmed | `project-services/worktrees.luau`, native `plugins/workbench.rs` and existing engine | Dirty removal refused; clean removal kept branch. Host fixes project routing, never deletes the main checkout, and forces branch preservation/history archival. Unsaved editors guard removal. |
| New chat in the same checkout | Sidebar context menu and `fork.chat.same_checkout` command | Uses exact device/folder/branch, without parent history or a provider session. Agent/model selection stays the standard composer. |
| Persistent local project icons and reset | `linux-workbench/screens/{project_icons,project_look}.luau`; host project identity | Local managed images, no account/upload required. Picker cancellation/stale results do not retarget another project. Native file chooser and managed-copy persistence were checked in the isolated profile. |
| Bundled fork-aware What's new, previous release and opt-out | `linux-workbench/screens/{release_notes,release_data}.luau` | Offline catalog, separate fork/upstream sections, Local menu and command palette. Preferences and acknowledgement stay in plugin storage. |
| Background commands and quiet children show running in chat rows | `src/sessions.rs` plus shared engine/harness | Live task counts/lists and child activity use the normal working indicator, with heartbeat expiry. Focused native regressions passed. |
| Linked Claude skills, resume identity, quiet subagent lifecycle and completion | Shared `crates/harness` and `crates/engine` from the fork | Same engine binary/source; no duplicate provider implementation. Paid/provider conversations were not started for this UI validation. |
| Interactive login-shell PATH, checkout env and process lifetime | Shared engine terminals/services/worktree implementation | Inherited by both ordinary terminals and services. The frontend does not construct a second command runner. |
| Direct mobile pairing, source preservation and iOS build tooling | Shared engine and existing `apps/ios`, `crates/mobile`, scripts/workflows | Source inherited. No claim of a new iOS device build, pairing session or deployment from this Linux UI task. |
| Manual checked upstream updates, release catalog and CI guards | Existing fork scripts and workflows | Remain repository maintenance tools. Installing this demo does not run the GPUI updater or replace regular Zeron. |

## Every fork-only commit

| Commit | Added behaviour | Destination |
| --- | --- | --- |
| `e2d0a6fc` | Workbench and source control | Linux Workbench + Zeron Git; shared checkout/syntax engine |
| `69c31d6d` | Checked upstream updater | Existing repository maintenance scripts |
| `98bc5e88` | Manual update documentation | Existing maintenance workflow |
| `cd0f5f7d` | Manual fork automation boundaries | Existing workflow guards |
| `877c7c09` | Linux fork validation | Existing checks; demo additionally has focused native and UI checks |
| `f6be1bb4` | Remove automatic fork CI triggers | Existing workflow policy |
| `5550c2f4` | Services/worktrees/Git and history | Project Services + Zeron Git; shared engine |
| `85016cff` | Interactive login-shell PATH | Shared engine terminals/services |
| `0daead89` | Fork update summary and offline release notes | Linux Workbench release notes + existing snapshot/updater scripts |
| `a96fd94b` | Services/worktrees/Git/update-summary refinements | All three plugins and shared engine |
| `c9243a48` | One saved list for databases/app services | Shared service profile manager; independent plugin editors |
| `24bd98bc` | Consistent motion and hover | Native zgx design-system components and reduced-motion support |
| `26c855a5` | GPUI Linux drag-out/test fixes | Platform-specific; see differences below |
| `1f0fbbec` | Search, branch picker, icons, widths, sidebar/status polish | Linux Workbench + Zeron Git + sessions bridge/shared engine |
| `87edaebf` | Project settings redesign and draft/focus safety | Project Services settings navigation, native fields/sheets |
| `2ebfdb53` | Clicked-service context controls | Project Services per-row context menu |
| `2a06e8ea` | Claude forked skills as linked subagents | Shared harness/engine |
| `f95b36f7` | Avoid fresh-child history scans | Shared harness |
| `18591172` | Keep resumed skill on its original card | Shared harness/engine |
| `702195c9` | Completed agent vs background server lifecycle | Shared engine; zgx running sidebar bridge |
| `cf066992` | Preserve desktop source for direct mobile | Existing packaging/source retention and shared mobile support |
| `a5e49d76` | Direct mobile control | Shared engine/mobile source |
| `6ec151ff` | Offer missing-branch creation | Zeron Git branch picker confirmation |
| `6096e4ec` | Terminal OSC 52 clipboard copy | Native zgx supports writes; see policy difference below |
| `d46b76c9` | Cold-cache direct iOS tests | Existing iOS workflow |
| `3659c54a` | One-command iOS preview | Existing iOS script/workflow |
| `d05c6c9e` | Cold Rust cache build allowance | Existing iOS workflow |
| `d7b52431` | Alternate macOS runner pool | Existing iOS workflow |
| `4f1001ee` | Retry both macOS runner pools | Existing iOS script/workflow |
| `316d9a44` | Generated Swift bindings restored | Existing generated mobile bindings |
| `d6124181` | Directly paired phone skips Cloud onboarding | Existing iOS source |
| `faa9a4eb` | WPE helper packaging guard | GPUI Linux package workflow; zgx uses its own WebKitGTK view |
| `d673397e` | Background commands in sidebar running status | Native sessions bridge with focused regression |
| `b7218f40` | Browser MCP/CI compatibility | Shared engine/browser protocol and existing CI changes |
| `cf066992` (its `crates/ui` part) | Agents driving the in-app browser (`browser_*` tools; each tab's bot toggle) | `src/browser_agents.rs` (the engine's browser host, as `shell/browser_control.rs`), `ui/screens/panel/browser_agents.luau` (the pages' side and an out-of-sight stage for tabs no view shows), hooks and the toggle in `ui/screens/panel/browser.luau`, the stage mounted from `linux-workbench/screens/shell.luau`; the desktop app's page script as `src/browser_automation.js`. A person's click, typing and keys need zgx's fork (`~/Documents/zgx`, branch `zeron-fork`: `WebView::click/insert_text/press_key`, Luau `web:click/type/key`; the screenshot is upstream's `web:snapshot`, made a PNG in `src/browser_agents.rs`), which `apps/zgx/Cargo.toml` takes. Checked end to end against WebKitGTK (37 checks, the engine's MCP). |

## Native framework differences and validation boundaries

This is a source/feature audit, not a claim that GPUI and zgx have identical
platform behaviour. The old GPUI drag-out-to-a-new-native-window patch does
not transplant into zgx's different window/split-chat implementation. Native
zgx provides OSC 52 clipboard writes and denies clipboard reads by default;
the GPUI-specific five-second input gate is not implemented by that pinned
zgx terminal backend. These are explicit remaining platform differences.

The focused native tests cover permission/routing boundaries, selected
checkout binding, branch-preserving removal, staging failure reconciliation,
syntax/UTF-8 and live background/child status. UI validation uses the native
inspect API against an isolated demo engine, with real files, Git indexes,
linked worktrees, commands and PTYs. Linux inspect does not provide pixel
snapshots, so layout/style verification uses geometry, native design-system
components, theme tokens and actual interactions. It does not establish
pixel-perfect rendering or exercise real provider accounts, a phone, or CI.

Verification receipts and the complete commit/path inventory are retained
under `target/zgx-history-audit/`. The installed release bundles the receipts,
source hashes, source patch and rollback metadata. No changes are committed
or pushed by this porting task.

## Since the port began (`b7218f40..bc24a14a`, upstream v0.3.7)

The fork's 26 commits after the first port, each with where it lives in
zgx. Engine-side work needs no port: zgx runs the same engine.

| Commit(s) | Added behaviour | Destination |
| --- | --- | --- |
| `c8cdb7c9`, `771c2207`, `325ca85e`, `2e3bd6cd`, `e5c58ac6`, `0312d143`, `66d1ed78`, `05181c07` | Sandbox runtime: devcontainer build, logins handed in, jailed host git, ports published as servers open them, protected git folders, MCP relay, stop ordering | Shared engine, harness and `crates/sandbox` |
| `055ef365` | Sandbox setup from Zeron MCP | Shared engine and MCP (`sandbox_*`) |
| `4742d22f`, `36c40f74` | Sandbox settings in Project settings | `project-sandbox` settings sheet |
| `e1a3838a`, `04f7db30` | Sandbox build progress and log; the Environment panel's sandbox card, its Open terminal and Rebuild (two presses there, a dialog here) | `project-sandbox` tab; Open terminal asks the panel for a `shell-terminal` tab, which `linux-workbench/screens/panel.luau` turns into the chat's terminal dock (⌘J's) |
| `e1a3838a`, `04f7db30` | Windows VM for projects: settings, ports, start with services, viewer | `windows-vm` settings sheet; shared engine (`windows_vm.rs`, port keeping) |
| `e1a3838a`, `04f7db30` | The Environment panel's VM card: screen, state, health, ports, Run in Windows | `windows-vm` tab: one page with problems and a timeline (pictures as `host:` images) |
| `e1a3838a`, `04f7db30` | Services' Start after and startup progress | `project-services` 1.2 |
| `e1a3838a`, `04f7db30` | Sandboxed terminal reopens after a container restart (and Enter reopens an ended shell) | The terminal bridge (`src/terminal.rs`, Linux fork): a shell it opened is opened again in place, by itself after a container stop, Rebuild or engine restart (`TerminalSession::reconnects`), else on Enter; the app's calls about the tab's id reach the new shell (`moved-<id>` beside the claims) |
| `953a39ab` | `winvm view` borrows the desktop session's display | `scripts/winvm` (shared) |
| `9451bc3e`, `718ca29b`, `6058d115` | Agents control and edit services, databases and worktree settings | Shared engine and MCP (`service_*`, `worktree_settings_*`) |
| `12cf01b7` | Archiving a chat soft-closes its worktree; deleting it removes it | Shared engine |
| `04094428` | Never switch to a Claude login Claude Code ended | Shared engine (zgx's Providers page reads it) |
| `c1f42839` | Claude models and capabilities discovered | Shared harness |
| `70f05f9b` | Codex workspace identity checks | Shared engine |
| `4f86b092` | Each chat's panel sizes | `linux-workbench` (`screens/chat_sizes.luau`) |
| `d9157744`, `8038cf90`, `4684f1d8` | Native Git and Services plugins, PR integration removed, checkout UI fixes (desktop app) | Already ported: `zeron-git`, `project-services`; stock GitHub plugin off |
| `d63ff21a` | Compiler warnings | Shared source |

### Clean-plugin changes made with it

- Upstream's own files are unchanged: the SDK (`plugins-sdk/zeron.luau`),
  the stock and example plugins, `docs/plugins.md` and upstream's tests.
  The fork's SDK addition is `plugins-fork/fork_sdk.luau`, carried beside
  each plugin's SDK copy; the fork plugins' copies had fallen 250 lines
  behind upstream's SDK and are current again.
- Colours use the theme's tokens (`$danger`, `$warning`, `$success`):
  `$status.*` isn't one in zgx 0.3.
- The host's only additions for the new plugins are two gateway groups
  (`src/plugins/workbench.rs`) and decoding a VM screenshot into a `host:`
  image (`src/plugins/mod.rs`).
- PR Review adds two more, each a few lines in an upstream file to keep
  through merges: the `plugin.<id>.selection` action (the window's
  highlighted text for a plugin allowed `clipboard`; `src/plugins/mod.rs`,
  named in `OWN_ACTIONS` in `src/plugins/mod.rs`, with `selected` in
  `src/main.rs` made `pub(crate)`), and
  `zeron.open { page = "<plugin>/<page>" }` opening a plugin's page
  (`ui/screens/plugins/init.luau`). Its AI review reads the composer's
  model list: `chat.catalog`, which any plugin reads since v0.3.39,
  shown with `@ds/model_picker`.
- PR Review's `viewer.luau` keeps these over upstream's through merges: the
  diff is asked for again when the pull request's commits change (`asked_diff`
  is the pair of commits, not a latch), line comments name the commit whose
  lines are shown (`shown_head`), and a refresh GitHub didn't answer says so
  over what's shown. `pulls.luau` reads every page of a pull request's files.
- PR Review's Home asks GitHub two searches for all its repositories, and
  the two-minute watch updates the same lists (`review.luau`). Its diffs are
  kept to the latest 40 in the plugin's database (`github.luau`).
- `src/plugins/fork_tests.rs`: every fork plugin loads into the shell (and a
  broken one is caught), the ports and models read
  the engine's replies, and the Sandbox and Windows VM tabs are driven
  against the engine's reply shapes. PR Review and Git's working tree run
  as they ship over `tests/pr-review` and `tests/zeron-git/working.luau`,
  which answer for GitHub and the engine: nothing is sent.
- Linux Workbench's seven screen overrides and its copies of `ds/sidebar`,
  `ds/files_pane` and `ds/file_viewer` were taken from upstream at
  `b7218f40` and had gone stale (with a chat open, its panel failed and
  zgx withdrew the plugin). Each was three-way merged (base `b7218f40`,
  the fork's copy, upstream v0.3.7): the fork's changes kept (tools and
  panel at the left, chats at the right with their edge and drag
  mirrored, the shell dock under the conversation, plugin-owned
  preferences, local project icons), upstream's since taken (settings in
  the page, the session tab strip, seams, card styling). Where upstream
  had answered the fork's change itself (the panel's "+" placement, the
  narrow files pane without a floating card) upstream's stands. Every
  upstream merge now repeats this per file (see Updating from upstream).
- Tabs (2.0). One strip for the chats in the title bar, a chat's panel and
  the dock: `ui/ds/tab_strip.luau` over the plain rules in
  `ui/ds/tab_model.luau` and `ui/screens/shell/tab_list.luau`. The
  Workbench's `screens/panel.luau` no longer copies upstream's panel, it
  wraps ours (`@app-original/screens/panel`): the panel is changed in
  `ui/screens/panel`. Its tabs are kept in `panel_tabs`; the dock's are the
  checkout's (`dock:<device>:<folder>`) and which chats show it is
  `fork.terminal_docks`. `ui/screens/shell/levels.luau` says which level the
  tab keys act on. A plugin's tab wears a count or a dot with
  `panel.open_tab { …, badge = … }` or `zeron.badge(session, kind, badge)`
  (`fork_sdk.luau`), and a launcher row's letter works by being a
  `PanelHome.Choice`.
  A plugin's page opened is a tab after the chats (`session_tabs.luau`'s
  own list; `split.luau` still keeps only chats), and says what is open in
  it with `ui.shared("plugins.page_titles")`, by `plugin/page`. PR Review
  does, and its page draws its own header, so the Workbench's `page.luau`
  leaves the page's out there.
- Project settings moved out of sheets onto a page, as the desktop app had
  them: Linux Workbench overrides `@app/screens/settings/projects` (copied
  from upstream v0.3.7, `ui/screens/settings/projects.luau` at
  `2957ccbd`; its list view byte-identical, renamed `list_view`), whose
  rows open a project's page with two slots. Sandbox and Windows VM put
  their settings in `linux-workbench.project-environment`, Project
  Services its worktree settings in `linux-workbench.project-settings`;
  their tabs' Settings/Set up/Connect and the Services menu's Project
  settings open it (`zeron.open { settings = "project:<id>" }`, the
  `navigate` permission). The chat list's project gear (and its right-click
  Project settings…) replaces the three per-plugin buttons there. Re-merge
  this copy with the others.
- **Since 2.0 (Graphite)** the window is laid out as: the 44px rail, the page
  (the terminal dock under it), the panel, the chat list, under one title bar.
  Sizes and roles are in `ui/ds/tokens.luau` (`zeron.size`, `zeron.sheet`,
  `zeron.ask`); every pane, a plugin's too, is drawn in `ui/ds/pane.luau`.
  Nothing is see-through (`material.see_through()` is false): while any blur
  shows, zgx redraws the whole window each frame. The point below describes
  the look before 2.0.
- The original Linux fork's look, theme-driven: the window and the chat in
  the theme's chrome (`shell`, read as the menus' tint made opaque), the
  tools rail and tools panel in its background, the chat list in Zeron's
  sidebar wash with a hairline, all flush and full height (no cards, gaps
  or rounded corners), the title bar's box over the chat list so toggle,
  Back and Forward stand at its top left. The title bar isn't copied:
  `screens/title_bar.luau` wraps `@app-original/screens/shell/title_bar`.
  Under Dark+ this gives the desktop app's `#181818` / `#1e1e1e` / sidebar
  wash exactly.
- A prompt waiting on its project's local setup says what it waits for
  ("Preparing worktree quiet-falcon: waiting for Databases to be ready…",
  "…: installing dependencies (npm ci)…") instead of "Sending…": Linux
  Workbench wraps `@app-original/screens/chat/turn_glue`, reading the
  project's worktree setup step through Settings' `GetWorktreeSettings`.
- One upstream fix outside the plugins: `ui/ds/transcript.luau` declares
  `turn_line` ahead of the waiting line that calls it (it was nil there,
  so any turn state said in words failed the transcript). Drop it when
  upstream fixes the same; `fork_tests` covers it.

- Linux Workbench's files pane shows a file in Zeron's own
  `ui/ds/file_viewer.luau`, with three props only it gives: `notice`,
  `find_open` and `reveal_for`. Its copy is gone: the fork's own change to
  the stock one (files outside the checkout, absolute links in a chat, are
  read-only) had never reached it, as `sync-zgx-fork.py` carries
  only upstream's changes, and `--check` compares recorded commits. **A fork
  change to a stock file that `upstream-copies.txt` lists goes into its copy
  by hand, in the same commit.**
- The tools rail lights the tool in front (`lit`, read from the panel's
  active tab), the shell dock its terminal. The flush layout has no gap
  between cards for upstream's resize light, so the panel's edge and the
  dock's light the hairline itself (`@ds/seam`).

## Updating from upstream

This branch carries both apps, and one command takes a stable upstream
release into both:

```sh
scripts/update-upstream.sh            # the latest stable release
scripts/update-upstream.sh v0.3.8     # or a given one
```

It needs a clean tree. It makes a rollback branch
(`backup/pre-upstream-<release>-<time>`), merges the release without
committing, snapshots the release notes, and then brings the fork's app along
with `scripts/sync-zgx-fork.py --to <release>`, because a git merge leaves
the beta's copies alone:

- Every fork plugin file that copies an upstream file is three-way merged
  with `git merge-file`: base = the upstream file at the commit it was last
  merged from, theirs = the file in the release, ours = the copy. The
  copies and their commits are listed in `upstream-copies.txt`: Linux
  Workbench's screen overrides and its `ds/files_pane`, Zeron Git's copy of
  the stock Git plugin and of `ds/git` and `ds/git_changes`, and Project
  Services' `ds/dialog`. Each line's commit
  moves to the release.
- Shared modules such as the SDK are distributed at packaging time
  according to `shared-files.txt`.
- If upstream moved its zgx pin, the zgx fork (branch `zeron-fork` of
  `~/Documents/zgx`) is rebased onto the new pin. The old commit stays as
  `backup/zeron-fork-<commit>`, and `Cargo.toml`'s
  `[patch."https://github.com/zeronsh/zgx"]` and `Cargo.lock` take the new
  commit. Upstream's own zgx lines in `Cargo.toml` are never edited, so
  they merge cleanly, except `zgx-mlua` and `zgx-mlua-sys` in
  `[patch.crates-io]`: a binary links one Lua, so both name the fork's
  commit. A merge that moves the pin conflicts there: keep the fork's two
  lines and run the sync again. `build.rs` refuses to build a fork commit that
  doesn't contain upstream's pin, so a stale fork can't build quietly.
- The Workbench's offline What's new is refreshed from the new release
  notes.

Then `scripts/check-linux-fork.sh` runs the old app's checks and the
beta's: `sync-zgx-fork.py --check` (every copy has a recorded base and is
resolved, and the zgx fork contains upstream's pin), the notes snapshot,
and `cargo test --locked --release --features beta --bin zeron-zgx --
plugins::fork_tests plugins::workbench agents::` in `apps/zgx`
(one test at a time: the Luau scripts' time budget is wall-clock time, so
a machine busy with other builds can fail a big fixture). If they
pass, the merge is committed. Publish with `git push origin HEAD`.

To try an untagged upstream on a throwaway branch, run
`git fetch upstream && scripts/update-upstream.sh --ref upstream/main`. It
does the same steps without release notes.

### When it stops

- **Conflicts.** A copy's conflict is left the way git leaves its own.
  `git status` lists it as both modified, the markers are labelled with the
  copy and `upstream <commit>`, and `git checkout -m <file>` starts it over.
  Keep the fork's change and take upstream's. Then `git add` it, run
  `scripts/check-linux-fork.sh && git commit`.
- **An upstream file was moved or removed.** The sync prints a PROBLEM
  for that copy. Merge the new file into the copy by hand, then update its
  line in `upstream-copies.txt` (the new path, and the release as its
  commit).
- **The zgx rebase stops.** Resolve the conflicts where the sync says
  (`~/Documents/zgx` itself while `zeron-fork` is checked out there) and
  run `git rebase --continue`. Then run
  `python3 scripts/sync-zgx-fork.py --to <release>` again: it is safe to
  repeat, and it now takes the rebased commit.
- **`zeron-fork` has commits `Cargo.toml` doesn't take yet.** The sync
  won't rebase work nobody has put in the `[patch]`. Put the branch's
  commit in the `[patch]` lines (then `cargo update --workspace` in
  `apps/zgx`), or move the branch back, and run the sync again.
- **`apps/zgx/Cargo.lock` conflicts.** The sync takes upstream's lock, and
  `cargo update --workspace` adds the fork's crates back.
- **Giving up.** `git merge --abort` restores the copies, the list and
  `Cargo.toml` as well. A rebased zgx fork can stay: the restored
  `Cargo.toml` still names the old commit, which `backup/zeron-fork-<commit>`
  keeps.

`python3 scripts/sync-zgx-fork.py --check` re-checks at any time. When a
fork plugin copies another upstream file, add a line for it:
`<copy> <upstream file> <upstream commit it was copied from>`.

### Installing afterwards

For a clean, committed change confined to `apps/zgx/ui/`, run
`python3 scripts/install-linux-fork.py --reuse-installed --prepare`.
This checks the previous package, compares all other sources to the original
binary revision, and verifies the new UI package with the existing binaries.
Use the normal installation procedure with `--reuse-installed` in place of
the binary arguments. A plugin change or uncommitted input requires a rebuild.

For a full build, commit first so the engine build ID matches `HEAD`.
Run the following from the repository root in the normal build environment.

```sh
source scripts/linux-env.sh
export LUAU_CXXFLAGS=-DNDEBUG
touch crates/engine/build.rs   # else --build-id keeps the previous commit
ZERON_LINUX_FORK_BUNDLE=1 cargo build --locked --release -p zeron --bin zeron-engine
cargo build --locked --release -p zeron-rpc --bin zeron-remote
(cd apps/zgx && cargo build --locked --release --features beta)
scripts/build-sandbox-helper.sh   # target/sandbox-helper/zeron-sandbox
python3 -c 'import hashlib, json, pathlib; print(json.dumps({str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(pathlib.Path("apps/zgx/src").rglob("*.rs"))}, indent=2))' > target/app-native-source.json
python3 scripts/install-linux-fork.py --app apps/zgx/target/release/zeron-zgx \
  --native-source target/app-native-source.json --engine target/release/zeron-engine \
  --remote target/release/zeron-remote --sandbox-helper target/sandbox-helper/zeron-sandbox
```

The last command only checks. Run it again with `--apply` to install the
release beside the earlier ones, then restart the engine and the phone
gateway (`systemctl --user restart zeron-host.service zeron-remote.service`:
running agent turns stop) and open Zeron again (`zeron --stop`, then open it).
