#!/usr/bin/python3 -I
"""Run a check/build in its own resource group, preserving cwd, env and stdio.

Started by an agent or terminal of a Zeron engine that shares the machine out
(crates/harness/src/process/groups.rs), the command becomes a job of that chat:
it gets every core nobody else needs and is paused, not killed, when memory runs
short. Anywhere else it runs as a systemd service with fixed limits.
"""
import argparse
import json
import os
from pathlib import Path
import re
import resource
import select
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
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
    # Opening cgroup.kill before starting work fails closed if this kernel/user
    # session cannot provide complete descendant cleanup.
    group = Path("/sys/fs/cgroup" + own_group())
    kill_group = os.open(group / "cgroup.kill", os.O_WRONLY)
    # A pidfd stays bound to this exact runner even if its numeric PID is reused.
    owner = os.pidfd_open(payload["ownerPid"])
    # This process stays beside the command, so that nothing the command does to
    # its own process group or children reaches it, and systemd, which counts an
    # end by SIGTERM as success, only sees an exit code. Stopping the service
    # signals both; the handler is there to outlive the command.
    signal.signal(signal.SIGTERM, lambda *_: None)
    try:
        process = subprocess.Popen(payload["argv"], cwd=payload["cwd"], env=payload["env"], start_new_session=True)
    except OSError as error:
        raise SystemExit(f"zeron-check: {error}")
    ended = os.pidfd_open(process.pid)
    if owner in select.select([ended, owner], [], [])[0]:
        try:
            path.parent.rmdir()
        except OSError:
            pass
        os.write(kill_group, b"1\n")
    code = process.wait()
    let_filters_finish(group)
    # Leftovers get no five seconds to stop: systemd reports those as a timeout.
    while left := others(group):
        for pid in left:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        time.sleep(0.01)
    if code < 0:
        say(f"zeron-check: the command was ended by {signal.Signals(-code).name}")
    raise SystemExit(255 if code < 0 else code)


def own_group():
    return Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1]


def others(group):
    try:
        return [int(pid) for pid in (group / "cgroup.procs").read_text().split() if int(pid) != os.getpid()]
    except OSError:
        return []


def let_filters_finish(group):
    """A filter behind the command (`exec > >(tee log)`) still has its last lines
    to write. Up to 2 s, and only for what writes where the command did."""
    ours = {os.readlink(f"/proc/self/fd/{fd}") for fd in (1, 2)} - {os.devnull}

    def writes(pid):
        try:
            return any(os.readlink(fd) in ours for fd in Path(f"/proc/{pid}/fd").iterdir())
        except OSError:
            return False

    until = time.monotonic() + 2
    while any(writes(pid) for pid in others(group)) and time.monotonic() < until:
        time.sleep(0.02)


def say(text):
    """On stderr. A reader that has gone or stalled must not end or hold up a check."""
    try:
        if select.select([], [2], [], 1)[1]:
            os.write(2, (text + "\n").encode())
    except OSError:
        pass


def seconds(duration):
    number, unit = re.fullmatch(r"([\d.]+)(ms|s|min|h)", duration).groups()
    return float(number) * {"ms": 0.001, "s": 1, "min": 60, "h": 3600}[unit]


def engine_groups():
    """This chat's agents and work groups, when the engine keeps them."""
    match = re.fullmatch(r"(/.+)/(?:agents|work)/([^/]+)(?:/[^/]+)?", own_group())
    if not match:
        return None
    root = Path("/sys/fs/cgroup" + match[1])
    agents, work = root / "agents" / match[2], root / "work" / match[2]
    return (agents, work) if agents.is_dir() and os.access(work / "cgroup.procs", os.W_OK) else None


def field(path, key):
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return 0
    return next((int(line.split()[1]) for line in lines if line.split()[0] == key), 0)


def end_group(job, grace=0.0):
    """Ends every process of the job, also detached ones, and removes it."""
    try:
        if grace and not field(job / "cgroup.events", "frozen"):
            for pid in (job / "cgroup.procs").read_text().split():
                try:
                    os.kill(int(pid), signal.SIGTERM)
                except ProcessLookupError:
                    pass
            until = time.monotonic() + grace
            while field(job / "cgroup.events", "populated") and time.monotonic() < until:
                time.sleep(0.05)
        (job / "cgroup.kill").write_text("1")
        for _ in range(100):
            if not field(job / "cgroup.events", "populated"):
                break
            time.sleep(0.02)
        job.rmdir()
    except OSError:
        pass  # Already gone, or removed by the engine once it is empty.


def guard(job, agents):
    """Ends the job if this runner is killed outright, which no handler sees."""
    owner = os.pidfd_open(os.getpid())
    child = os.fork()
    if child:
        os.close(owner)
        os.waitpid(child, 0)
        return
    os.setsid()
    if os.fork():
        os._exit(0)
    # A check started by a check: stay out of the outer job, whose end kills
    # all in it at once and would leave this one running.
    try:
        (agents / "cgroup.procs").write_text("0")
    except OSError:
        pass  # Still a guard, and it must never return into the runner's code.
    null = os.open(os.devnull, os.O_RDWR)
    for descriptor in (0, 1, 2):
        os.dup2(null, descriptor)
    os.closerange(3, owner)
    os.closerange(owner + 1, 64)
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_IGN)
    select.select([owner], [], [])
    end_group(job)
    os._exit(0)


def amount(size_in_bytes):
    for unit in "BKMG":
        if size_in_bytes < 1024 or unit == "G":
            return f"{size_in_bytes:.0f}B" if unit == "B" else f"{size_in_bytes:.1f}{unit}"
        size_in_bytes /= 1024


def run_as_job(groups, command, env, args):
    agents, work = groups
    job = work / ("check-" + uuid.uuid4().hex[:12])
    job.mkdir()
    started = time.monotonic()
    paused = 0.0
    process = None
    result = "exit-code"

    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)

    old_handlers = {sig: signal.signal(sig, interrupted) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        # Tools start as many workers as the quota they find here allows.
        (job / "cpu.max").write_text((agents / "cpu.max").read_text())
        (job / "memory.oom.group").write_text("1")
        if args.memory:
            (job / "memory.max").write_text(str(args.memory))
        if args.swap is not None:
            (job / "memory.swap.max").write_text(str(args.swap))
        guard(job, agents)

        def join():
            (job / "cgroup.procs").write_text("0")
            Path("/proc/self/oom_score_adj").write_text("500")
            resource.setrlimit(resource.RLIMIT_CORE, (0, 0))

        say(f"Running as job: {job.name}")
        try:
            # In a session of its own, as in the service: a command that signals
            # or stops its process group must not hit this runner or its caller.
            process = subprocess.Popen(command, env=env, preexec_fn=join, start_new_session=True)
        except OSError as error:
            say(f"zeron-check: {command[0]}: {error.strerror}")
            return 1
        ended = os.pidfd_open(process.pid)
        deadline = time.monotonic() + seconds(args.timeout)
        was_paused = False
        while True:
            looked = time.monotonic()
            if select.select([ended], [], [], min(1.0, max(0.0, deadline - looked)))[0]:
                break
            if field(job / "cgroup.events", "frozen"):
                # Waiting for memory is not the command's own time.
                waited = time.monotonic() - looked
                paused += waited
                deadline += waited
                if not was_paused:
                    say("zeron-check: paused while other work needs the memory; it continues by itself")
                was_paused = True
            elif time.monotonic() >= deadline:
                result = "timeout"
                break
            else:
                was_paused = False
        killed = field(job / "memory.events", "oom_kill")
        if result != "timeout":
            code = process.wait()
            let_filters_finish(job)
            result = "oom-kill" if killed else "signal" if code < 0 else "exit-code" if code else "success"
        else:
            end_group(job, grace=5.0)
            code = process.wait()
        status = f"code=killed, status={-code}/{signal.Signals(-code).name[3:]}" if code < 0 else f"code=exited, status={code}"
        summary = [
            ("Finished with result", result),
            ("Main processes terminated with", status),
            ("Service runtime", f"{time.monotonic() - started:.3f}s"),
        ]
        try:
            summary += [
                ("CPU time consumed", f"{field(job / 'cpu.stat', 'usage_usec') / 1e6:.3f}s"),
                ("Memory peak", f"{amount(int((job / 'memory.peak').read_text()))} "
                                f"(swap: {amount(int((job / 'memory.swap.peak').read_text()))})"),
            ]
        except OSError:
            pass  # The group is gone: after a timeout, or the engine removed it once it was empty.
        if paused:
            summary.append(("Paused for memory", f"{paused:.0f}s"))
        say("\n".join(f"{name:>30}: {value}" for name, value in summary))
        # As systemd-run reports them: 1 for a resource failure, 255 for a signal.
        return 1 if result in ("timeout", "oom-kill") else 255 if code < 0 else code
    finally:
        for sig, handler in old_handlers.items():
            signal.signal(sig, handler)
        end_group(job)
        if process:
            process.wait()


def main():
    for descriptor in (0, 1, 2):  # A closed one would go to the next file opened here.
        try:
            os.fstat(descriptor)
        except OSError:
            os.open(os.devnull, os.O_RDWR)
    if len(sys.argv) == 3 and sys.argv[1] == "--exec-file":
        execute_payload(sys.argv[2])
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--memory", type=size, help="RAM cap; default none in Zeron, 8G elsewhere")
    parser.add_argument("--swap", type=size, help="swap cap; default none in Zeron, 1G elsewhere")
    parser.add_argument("--timeout", default="30min", help="maximum duration; default 30min")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        parser.error("supply a command after --")
    if args.memory is not None and args.memory < 64 * 1024**2:
        parser.error("the RAM cap must be at least 64M")
    duration = re.fullmatch(r"(\d+(?:\.\d+)?)(?:ms|s|min|h)", args.timeout)
    if not duration or float(duration[1]) <= 0:
        parser.error("use a duration such as 30min or 2h")
    env = dict(os.environ)
    # A soft target for Go's collector (the native TypeScript compiler), not a cap.
    env.setdefault("GOMEMLIMIT", str((args.memory or 8 * 1024**3) * 3 // 4))
    groups = engine_groups()
    if groups:
        return run_as_job(groups, command, env, args)
    args.memory = args.memory or 8 * 1024**3
    args.swap = 1024**3 if args.swap is None else args.swap
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    if not runtime.is_dir():
        parser.error("a running systemd user session is required")
    unit = "zeron-check-" + uuid.uuid4().hex + ".service"
    # The native TypeScript/Go compiler otherwise scales workers to all CPUs.
    # Existing explicit settings always win. These do not disable any checks.
    env.setdefault("GOMAXPROCS", "4")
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
        "/usr/bin/python3", "-I", str(executable), "--exec-file", str(payload),
    ]
    # An agent-owned check must also end if its engine stops/crashes. BindsTo
    # also pulls the unit in, so bind only to a running engine: a check must
    # never start the host (for example while an install has it stopped).
    if env.get("ZERON_ORIGIN", "").startswith(("chat:", "terminal:")) and subprocess.run(
        ["/usr/bin/systemctl", "--user", "is-active", "--quiet", "zeron-host.service"], check=False
    ).returncode == 0:
        invocation.insert(-5, "--property=BindsTo=zeron-host.service")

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
