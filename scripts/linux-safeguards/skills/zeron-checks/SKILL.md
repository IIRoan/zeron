---
name: zeron-checks
description: Run project lint, typechecks, tests, and builds through Zeron's local resource-limited runner. Use when validating code on this Linux host with zeron-check installed; persistent dev servers, databases, VMs, remote hosts, and hosted CI use their existing workflows.
---

# Zeron Checks

Use the project's existing validation commands through `~/.local/bin/zeron-check`.
In a Zeron chat or terminal the command becomes a job of that chat. It uses
every core that agents and other chats leave free, and is paused, not killed,
while memory is short. The runner bounds its runtime and removes detached child
processes when a job ends, times out, or its launcher is killed.

## Run the existing checks

Read the repository's instructions and package/task scripts to select the
appropriate checks. Keep the same working directory, arguments, environment,
and failure status. Wrap the command instead of changing the checks:

```sh
~/.local/bin/zeron-check -- bun run lint
~/.local/bin/zeron-check -- bun run typecheck
~/.local/bin/zeron-check -- bun test path/to/affected.test.ts
~/.local/bin/zeron-check --memory 12G --timeout 2h -- cargo build --locked
```

Use the actual script names for that repository. For a pipeline or compound
command, wrap the complete shell command with `bash -o pipefail -c '...'` so its
processes share the job and failures are preserved. Environment values are
inherited; do not echo credentials or add them to command arguments.

The default limit is **30 minutes per job**, without time spent paused. Leave
`--memory` and worker counts alone: Zeron shares cores and memory between chats
as they come and go, so there is no need to run checks one after another or to
lower `-j` for the sake of other chats. Existing explicit compiler settings are
preserved.

Outside Zeron (the runner prints `Running as unit:` instead of `Running as job:`)
fixed limits apply: 8 GiB RAM and 1 GiB swap per job, 16 GiB RAM and 2 GiB swap
for all jobs together, and four Go/TypeScript and Cargo workers. Select a larger
`--memory` there when the workload justifies it.

## Interpret the result

- A nonzero linter/compiler/test exit is a check failure. Preserve its diagnostics.
- `paused while other work needs the memory` is not a failure; the job continues
  by itself. Do not stop and restart it.
- `oom-kill` or `timeout` in the runner's resource summary is a resource failure,
  not evidence that the code passed. Inspect peak usage and choose an appropriate
  retry budget or narrower relevant check. Do not repeatedly increase limits or
  retry unbounded.
- Do not remove rules, suppress errors, or skip required suites to fit a budget.
  State exactly what passed, failed, or could not be completed.

The native TypeScript 7 compiler supports `--singleThreaded`, which retains type
analysis and can reduce simultaneous allocations. Confirm the compiler supports
it before using it; older TypeScript versions reject it. This option does not
establish that a slow full-project typecheck will finish within its budget.

## Availability and scope

The runner requires this host's Linux cgroup v2 and systemd user session. If the
installed runner fails to start, surface the setup failure and repair it within
the authorized scope before retrying. Do not silently fall back to an unbounded
job. On another host without this runner, follow that environment's workflow.

Keep persistent dev servers, shared databases, and VMs in their existing service
managers. This skill does not authorize restarting Zeron, changing host-wide
limits, installing tools, or altering project dependencies.
