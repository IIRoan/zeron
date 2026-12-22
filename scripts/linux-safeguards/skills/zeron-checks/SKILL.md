---
name: zeron-checks
description: Run project lint, typechecks, tests, and builds through Zeron's local resource-limited runner. Use when validating code on this Linux host with zeron-check installed; persistent dev servers, databases, VMs, remote hosts, and hosted CI use their existing workflows.
---

# Zeron Checks

Use the project's existing validation commands through `~/.local/bin/zeron-check`.
The runner bounds RAM, swap, and runtime and removes detached child processes
when a job ends, times out, or its launcher is killed.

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

Current defaults are **8 GiB RAM, 1 GiB swap, and 30 minutes per job**. All jobs
share **16 GiB RAM and 2 GiB swap**, so run large checks sequentially. Existing
explicit compiler settings are preserved; otherwise Go/TypeScript and Cargo
default to four workers/jobs. Select a larger finite budget when the workload
justifies it, accounting for other jobs already using the shared budget.

## Interpret the result

- A nonzero linter/compiler/test exit is a check failure. Preserve its diagnostics.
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
