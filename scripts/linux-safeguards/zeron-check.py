#!/usr/bin/python3
"""Run a check/build in its own systemd service, preserving cwd, env and stdio."""
import argparse
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import uuid


def size(value):
    match = re.fullmatch(r"(\d+(?:\.\d+)?)([KMGT]?)(?:I?B)?", value.upper())
    if not match:
        raise argparse.ArgumentTypeError("use a size such as 8G or 512M")
    return int(float(match[1]) * 1024 ** (" KMGT".index(match[2]) if match[2] else 0))


def execute_payload(filename):
    path = Path(filename)
    info = path.stat(follow_symlinks=False)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise SystemExit("Refusing an unprotected command environment file")
    payload = json.loads(path.read_text())
    path.unlink()
    # pidfds remain bound to this exact runner even if its numeric PID is reused.
    # The in-service guardian also handles SIGKILL, which a Python finally block
    # cannot catch. Opening cgroup.kill before starting work fails closed if this
    # kernel/user session cannot provide complete descendant cleanup.
    owner = os.pidfd_open(payload["ownerPid"])
    relative = Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1].lstrip("/")
    kill_group = os.open(Path("/sys/fs/cgroup") / relative / "cgroup.kill", os.O_WRONLY)
    if os.fork() == 0:
        for descriptor in (0, 1, 2):
            os.close(descriptor)
        poll = select.poll()
        poll.register(owner, select.POLLIN)
        poll.poll()
        try:
            path.parent.rmdir()
        except OSError:
            pass
        os.write(kill_group, b"1\n")
        os._exit(0)
    os.close(owner)
    os.close(kill_group)
    os.chdir(payload["cwd"])
    os.execvpe(payload["argv"][0], payload["argv"], payload["env"])


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--exec-file":
        execute_payload(sys.argv[2])
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--memory", type=size, default=8 * 1024**3, help="RAM cap; default 8G")
    parser.add_argument("--swap", type=size, default=1024**3, help="swap cap; default 1G")
    parser.add_argument("--timeout", default="30min", help="maximum duration; default 30min")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        parser.error("supply a command after --")
    if args.memory < 64 * 1024**2:
        parser.error("the RAM cap must be at least 64M")
    duration = re.fullmatch(r"(\d+(?:\.\d+)?)(?:ms|s|min|h)", args.timeout)
    if not duration or float(duration[1]) <= 0:
        parser.error("use a duration such as 30min or 2h")
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    if not runtime.is_dir():
        parser.error("a running systemd user session is required")
    unit = "zeron-check-" + uuid.uuid4().hex + ".service"
    env = dict(os.environ)
    # The native TypeScript/Go compiler otherwise scales workers to all CPUs.
    # Existing explicit settings always win. These do not disable any checks.
    env.setdefault("GOMAXPROCS", "4")
    env.setdefault("GOMEMLIMIT", str(args.memory * 3 // 4))
    env.setdefault("CARGO_BUILD_JOBS", "4")
    directory = Path(tempfile.mkdtemp(prefix="zeron-check-", dir=runtime))
    payload = directory / "command.json"
    fd = os.open(payload, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as handle:
        json.dump({"cwd": os.getcwd(), "argv": command, "env": env, "ownerPid": os.getpid()}, handle)
    executable = Path(__file__).resolve()
    invocation = [
        "/usr/bin/systemd-run", "--user", "--wait", "--pipe", "--collect",
        "--unit=" + unit, "--slice=app-zeronchecks.slice",
        "--property=MemoryMax=" + str(args.memory),
        "--property=MemorySwapMax=" + str(args.swap),
        "--property=OOMPolicy=kill", "--property=KillMode=control-group",
        "--property=TimeoutStopSec=5s", "--property=RuntimeMaxSec=" + args.timeout,
        "--property=TimeoutStopFailureMode=kill", "--property=LimitCORE=0",
        "/usr/bin/python3", str(executable), "--exec-file", str(payload),
    ]
    # An agent-owned check must also end if its engine stops/crashes. BindsTo
    # also pulls the unit in, so bind only to a running engine: a check must
    # never start the host (for example while an install has it stopped).
    if env.get("ZERON_ORIGIN", "").startswith(("chat:", "terminal:")) and subprocess.run(
        ["/usr/bin/systemctl", "--user", "is-active", "--quiet", "zeron-host.service"], check=False
    ).returncode == 0:
        invocation.insert(-4, "--property=BindsTo=zeron-host.service")

    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)

    old_handlers = {sig: signal.signal(sig, interrupted) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        result = subprocess.run(invocation, check=False)
        return result.returncode if result.returncode >= 0 else 128 - result.returncode
    finally:
        for sig, handler in old_handlers.items():
            signal.signal(sig, handler)
        # Covers interruption and startup failure, in addition to the service's
        # normal control-group cleanup. Never fall back to running unbounded.
        subprocess.run(
            ["/usr/bin/systemctl", "--user", "stop", unit],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15, check=False,
        )
        shutil.rmtree(directory, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
