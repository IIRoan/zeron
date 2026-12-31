#!/usr/bin/python3
"""Install isolated check guardrails without capping existing shared workloads."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def atomic(path, content, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix="." + path.name, dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(content)
            os.fchmod(handle.fileno(), mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def atomic_link(path, target):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".zeron-checks-", dir=path.parent) as directory:
        temporary = Path(directory) / "link"
        temporary.symlink_to(target, target_is_directory=True)
        os.replace(temporary, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--agent-instructions", action="store_true", help="add bounded-check guidance to local Codex, Claude, and Pi instruction files")
    args = parser.parse_args()
    source = Path(__file__).resolve().parent
    home = Path.home()
    skill = home / ".agents/skills/zeron-checks"
    links = {home / suffix / "zeron-checks": skill for suffix in [".codex/skills", ".claude/skills", ".pi/agent/skills"]}
    # Never replace a user-maintained provider skill with the same name.
    for destination, target in links.items():
        if destination.is_symlink():
            if destination.resolve() != target.resolve():
                raise SystemExit(f"Refusing to replace an unrelated skill link: {destination}")
        elif destination.exists():
            raise SystemExit(f"Refusing to replace an existing provider skill: {destination}")
    state_root = home / ".local/state/zeron-safeguards"
    state_root.mkdir(parents=True, exist_ok=True, mode=0o700)
    state = Path(tempfile.mkdtemp(prefix=datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ-"), dir=state_root))
    units = home / ".config/systemd/user"
    files = {
        units / "app-zeronchecks.slice": (source / "app-zeronchecks.slice", 0o644),
        units / "zeron-check-.service.d/80-timeouts.conf": (source / "80-check-timeouts.conf", 0o644),
        units / "zeron-host.service.d/groups.conf": (source / "zeron-host-groups.conf", 0o644),
        home / ".local/bin/zeron-check": (source / "zeron-check.py", 0o755),
        skill / "SKILL.md": (source / "skills/zeron-checks/SKILL.md", 0o644),
    }
    generated = {}
    if args.agent_instructions:
        block = (source / "agent-instructions.md").read_text().strip()
        begin, end = "<!-- zeron-resource-safeguards:start -->", "<!-- zeron-resource-safeguards:end -->"
        for destination in [home / ".codex/AGENTS.md", home / ".claude/CLAUDE.md", home / ".pi/agent/AGENTS.md"]:
            old = destination.read_text() if destination.exists() else ""
            if begin in old and end in old:
                prefix, rest = old.split(begin, 1)
                _, suffix = rest.split(end, 1)
                content = prefix.rstrip() + "\n\n" + block + suffix
            else:
                content = old.rstrip() + ("\n\n" if old.strip() else "") + block + "\n"
            generated[destination] = content.encode()
            files[destination] = (None, destination.stat().st_mode & 0o777 if destination.exists() else 0o600)
    changes = []
    for destination in [*files, *links]:
        backup = state / str(len(changes))
        existed = destination.exists() or destination.is_symlink()
        if existed:
            shutil.copy2(destination, backup, follow_symlinks=False)
        changes.append({"path": str(destination), "existed": existed, "backup": str(backup) if existed else None})
    (state / "rollback.json").write_text(json.dumps(changes, indent=2))
    before = subprocess.check_output(["systemctl", "--user", "show", "zeron-host.service", "-p", "MainPID", "--value"], text=True).strip()
    for destination, (original, mode) in files.items():
        atomic(destination, generated[destination] if destination in generated else original.read_bytes(), mode)
    for destination, target in links.items():
        atomic_link(destination, target)
    subprocess.run(["systemctl", "--user", "daemon-reload"], check=True)
    after = subprocess.check_output(["systemctl", "--user", "show", "zeron-host.service", "-p", "MainPID", "--value"], text=True).strip()
    receipt = {"backup": str(state), "sharedLimitsApplied": False, "enginePidBefore": before, "enginePidAfter": after, "enginePreserved": before == after, "skill": {"name": "zeron-checks", "path": str(skill), "providerLinks": [str(p) for p in links]}, "files": changes}
    (state / "installation.json").write_text(json.dumps(receipt, indent=2))
    print(json.dumps(receipt, indent=2))


if __name__ == "__main__":
    main()
