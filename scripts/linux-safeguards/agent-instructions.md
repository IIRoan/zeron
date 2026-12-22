<!-- zeron-resource-safeguards:start -->
## Local validation resource limits

For finite lint, typecheck, test, and build work on this Linux machine, use the
`zeron-checks` skill at `~/.agents/skills/zeron-checks/SKILL.md`. It runs existing
project checks through `~/.local/bin/zeron-check` with bounded resources and
reliable cleanup. Preserve project rules and report real failures. Persistent
services and other hosts keep their existing workflows.
<!-- zeron-resource-safeguards:end -->
