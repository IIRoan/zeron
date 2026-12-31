<!-- zeron-resource-safeguards:start -->
## Local validation resource limits

For finite lint, typecheck, test, and build work on this Linux machine, use the
`zeron-checks` skill at `~/.agents/skills/zeron-checks/SKILL.md`. It runs existing
project checks through `~/.local/bin/zeron-check`, which shares the computer fairly
between chats, limits their runtime and cleans up reliably. Preserve project rules and report real failures. Persistent
services and other hosts keep their existing workflows.
<!-- zeron-resource-safeguards:end -->
