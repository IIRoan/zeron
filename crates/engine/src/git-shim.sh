#!/bin/sh
# zeron-managed-cli-shim
# `git` for agents in Zeron chats. Every command goes straight to the real git,
# except `git worktree add` in a Zeron project: `worktree_create` makes those,
# in Zeron's worktree folder and with the project's setup.

# The real git is the first after this folder's last place on PATH. Looking only
# past ourselves keeps two installs' shims from calling each other forever.
_zeron_git=
_zeron_ifs=$IFS
IFS=:
set -f
for _zeron_dir in $PATH; do
  if [ "$_zeron_dir/git" -ef "$0" ]; then
    _zeron_git=
  elif [ -z "$_zeron_git" ] && [ -f "$_zeron_dir/git" ] && [ -x "$_zeron_dir/git" ]; then
    _zeron_git=$_zeron_dir/git
  fi
done
set +f
IFS=$_zeron_ifs
if [ -z "$_zeron_git" ]; then
  echo "git: command not found" >&2
  exit 127
fi

# Count git's own options (`-C dir`, `-c k=v`, …) in front of the subcommand.
_zeron_options=0
_zeron_value=
_zeron_command=
for _zeron_arg do
  if [ -n "$_zeron_value" ]; then
    _zeron_value=
  else
    case $_zeron_command:$_zeron_arg in
      :-C | :-c | :--git-dir | :--work-tree | :--namespace | :--config-env | :--attr-source) _zeron_value=1 ;;
      :-*) ;;
      :worktree) _zeron_command=worktree; continue ;;
      worktree:add) _zeron_command=add; break ;;
      *) break ;;
    esac
  fi
  _zeron_options=$((_zeron_options + 1))
done

# Claude Code makes these itself for an isolated subagent, and removes them.
case "$*" in */.claude/worktrees/agent-*) _zeron_command= ;; esac

if [ "$_zeron_command" = add ] && [ -n "${ZERON_RUN_FILE:-}" ] && [ "${ZERON_ALLOW_GIT_WORKTREE:-}" != 1 ]; then
  _zeron_root=$(
    _zeron_at=0
    for _zeron_arg do
      shift
      [ "$_zeron_at" -lt "$_zeron_options" ] && set -- "$@" "$_zeron_arg"
      _zeron_at=$((_zeron_at + 1))
    done
    "$_zeron_git" "$@" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
  )
  _zeron_root=${_zeron_root%/.git}
  # The refusal doesn't name ZERON_ALLOW_GIT_WORKTREE: told about it, agents
  # used it at once. Other repositories (a test's fixture, a clone in /tmp) and
  # an engine that doesn't answer pass through: this steers, it isn't a sandbox.
  if [ -n "$_zeron_root" ] &&
    "${0%/*}/zeron" tool call list_projects </dev/null 2>/dev/null | grep -qF "\"path\": \"$_zeron_root\""; then
    cat >&2 <<MESSAGE
zeron: agents don't run \`git worktree add\` in this project. Zeron keeps its worktrees in one folder and sets them up. Use instead:
  to work in:       zeron tool call worktree_create '{"base":"origin/main","project":"$_zeron_root"}'
  for a quick look: zeron tool call worktree_create '{"base":"HEAD","temporary":true,"project":"$_zeron_root"}'
Give the person the path it returns. Don't clone the project or link to the worktree elsewhere. If they need one in another place, they can run this command in their own terminal.
MESSAGE
    exit 1
  fi
fi

exec "$_zeron_git" "$@"
