"""Coordinate an explicitly requested Linux fork update outside the running app."""
from contextlib import contextmanager
import fcntl
import json
import subprocess
import time


def wait_until_idle(ready, seconds=10, sleep=time.sleep):
    """Any new work cancels the countdown. Interrupting here leaves the install alone."""
    remaining = seconds
    while True:
        if not ready():
            remaining = seconds
            sleep(2)
            continue
        if remaining == 0:
            return
        print(f'Installing in {remaining}s. Ctrl+C cancels.', flush=True)
        remaining -= 1
        sleep(1)


def windows(home):
    launcher = home / '.local/bin/zeron'
    reply = subprocess.check_output([launcher, '--status'], timeout=10)
    windows = json.loads(reply)['windows']
    if not isinstance(windows, list):
        raise SystemExit('Unknown desktop state. Update cancelled.')
    return windows


def engine_idle(engine, env):
    result = subprocess.check_output([engine, '--update-idle'], env=env, timeout=10).strip()
    if result not in (b'true', b'false'):
        raise SystemExit('Unknown engine state. Update cancelled.')
    return result == b'true'


def control(*args):
    subprocess.run(['systemctl', '--user', *args], check=True, timeout=90)


@contextmanager
def offline_host(home):
    """Hold the engine's InstanceLock through the release switch. Never stop a running host."""
    with (home / '.zeron/engine.lock').open('a+b') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit('The engine profile is in use. Offline rollback cancelled.') from None
        reply = subprocess.check_output(
            ['systemctl', '--user', 'show', '-p', 'LoadState,ActiveState,MainPID', 'zeron-host.service'],
            text=True, timeout=10)
        state = dict(line.split('=', 1) for line in reply.splitlines())
        if (state.get('LoadState') != 'loaded' or state.get('ActiveState') not in ('inactive', 'failed')
                or state.get('MainPID') != '0'):
            raise SystemExit('Could not confirm a stopped host. Offline rollback cancelled.')
        yield


def queue(home, current, previous, engine, env):
    if not previous or not current.is_symlink():
        raise SystemExit('Idle updates require a running Linux fork installation.')
    print('Waiting for closed windows and idle agents, background jobs, worktree workflows and terminals. '
          'Save your work and close Zeron. Ctrl+C cancels.', flush=True)
    reopened = False

    def ready():
        nonlocal reopened
        if current.resolve(strict=True) != previous:
            raise SystemExit('The active release changed while waiting. Update cancelled.')
        if windows(home):
            reopened = True
            return False
        return engine_idle(engine, env)

    wait_until_idle(ready)
    return reopened


def restart(home, release, reopen, env):
    control('daemon-reload')
    control('restart', 'zeron-host.service')
    # Never activate a gateway the person disabled.
    control('try-restart', 'zeron-remote.service')
    deadline = time.monotonic() + 60
    while True:
        try:
            engine_idle(release / 'zeron-engine', env)
            break
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if time.monotonic() >= deadline:
                raise
            time.sleep(1)
    if reopen:
        subprocess.run(['systemd-run', '--user', '--quiet', '--collect',
                        str(home / '.local/bin/zeron')], check=True, timeout=10)
