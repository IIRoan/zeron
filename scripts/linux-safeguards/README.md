# Local development memory safeguards

The engine keeps agents and the work they start in separate resource groups
(`crates/harness/src/process/groups.rs`). Builds, checks and tests get every core
that agents leave, shared equally between chats, and the newest job is paused when
memory runs short. That covers every command, with or without this runner. It needs
`zeron-host-groups.conf`, a drop-in for `zeron-host.service` that the installer
writes and that takes effect when the service next starts.

The installed `~/.local/bin/zeron-check` adds a time limit, complete cleanup and a
resource summary to finite checks and builds. It preserves arguments, cwd,
environment, stdin, stdout, stderr, and the command's exit status. It does not
change project rules. The job outcome and peak resource usage are printed on
stderr, so a memory or time limit is distinguishable from a compiler/linter
diagnostic. Started from a chat or terminal of an engine with resource groups, the
command becomes a job there; anywhere else, a separate systemd user service.

```sh
zeron-check -- bun run lint
zeron-check -- bun run typecheck
zeron-check --memory 12G --timeout 30min -- bun run typecheck --singleThreaded
zeron-check --memory 12G --timeout 2h -- cargo build --locked -j 4
```

Check compiler support before using `--singleThreaded`.

The default time limit is 30 minutes. A job in Zeron has no memory limit of its own
unless `--memory` gives it one, and time spent paused does not count.

As a systemd service the defaults are 8 GiB RAM and 1 GiB swap. Set an explicit
larger budget for a job that legitimately needs it. The shared `app-zeronchecks.slice` limits
all jobs launched through this helper to 16 GiB RAM and 2 GiB swap together.
Soft defaults limit native Go/TypeScript workers to four and Go managed memory
to three quarters of the selected RAM budget; explicit existing settings win.
Cargo defaults to four jobs unless the caller already chooses a value.

Normal completion and timeout stop the complete job cgroup, including children
that create new process groups or sessions. A pidfd guardian also kills the job
if its runner is forcibly killed. Agent-owned jobs bind to the Zeron engine's
service while it runs, or live inside it, so an engine stop also removes them; a
check never starts the engine. Start failures never fall back to
an unbounded command. These guarantees require this Linux host's cgroup v2,
pidfd, and systemd user-session support.
Timeout escalation uses SIGKILL and disables core dumps for these jobs,
overriding Fedora's inherited timeout-abort behavior for the isolated jobs.

An environment payload is transferred in a private mode-0600 runtime file,
deleted before execution. Environment secrets are not copied into command-line
arguments. Persistent dev servers, databases, and VMs keep their service managers.

The `zeron-checks` skill is installed in `~/.agents/skills/zeron-checks`, with
links in Codex, Claude, and Pi's native skill folders. It is discoverable in
Zeron's skill catalog; short global instructions route finite validation work
to it. Its description supports automatic selection, and it can also be named
explicitly as `zeron-checks`.

Install/update the runner, dedicated slice, skill, and guidance for new local
Codex, Claude, and Pi sessions:

```sh
python3 scripts/linux-safeguards/install-user.py --agent-instructions
```

The installer backs up every touched file under
`~/.local/state/zeron-safeguards/<timestamp>/`, including a `rollback.json`
manifest and installation receipt. It does not restart agents or services.
Existing warm agent sessions may not load new global instructions until their
next session.

The installer does not change SELinux policy. The optional Astral-specific
policy file grants systemd-oomd cgroup write access and DAC override. Review
these permissions separately with the host administrator before considering
a system-wide policy change. The runner does not require installing this module.

Regression checks exercise real isolated jobs, including SIGKILL, OOM,
detached-child timeout cleanup, exact exit status, environment, and stdio. Run in a
chat they cover the jobs in Zeron, anywhere else the systemd services:

```sh
zeron-check --memory 1G --timeout 2min -- python3 scripts/tests/test_linux_safeguards.py
```

To roll back, first finish active `zeron-check-*` jobs. Restore the files named
in the selected `rollback.json` from its backups (remove only entries recorded
as previously absent), then run `systemctl --user daemon-reload`. Restore the
earliest receipt containing each individual path when reverting the entire
installation rather than one update, since agent guidance may have been added
after the initial runner installation. Check for later user edits before
restoring instruction files.
