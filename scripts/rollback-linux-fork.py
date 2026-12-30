#!/usr/bin/env python3
"""Check or restore the previous installed Linux fork release, leaving the profile intact.

Use the installer's backup directory. Run outside Zeron with --apply
to wait for idle, switch versions, restart services, and verify processes.
Requires a running engine supporting the idle probe. Save drafts before
closing windows. Without --apply, only the package and paths are checked.
"""
import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import time

import linux_update

installer = runpy.run_path(str(Path(__file__).with_name('install-linux-fork.py')))
atomic = installer['atomic']
HOST = 'zeron-host.service'
REMOTE = 'zeron-remote.service'


def replace_link(path, target):
    temp = path.with_name(f'.{path.name}-{os.getpid()}')
    temp.symlink_to(target)
    try:
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def service_pid(unit):
    result = subprocess.check_output(
        ['systemctl', '--user', 'show', '-p', 'MainPID', '--value', unit], text=True, timeout=10)
    return int(result.strip())


def matches(pid, executable):
    try:
        return bool(pid) and (Path('/proc') / str(pid) / 'exe').samefile(executable)
    except FileNotFoundError:
        return False


def await_version(check, name):
    deadline = time.monotonic() + 60
    while not check():
        if time.monotonic() >= deadline:
            raise RuntimeError(f'{name} did not start on the selected release')
        time.sleep(0.5)


def restart(release, gateway):
    linux_update.control('daemon-reload')
    linux_update.control('restart', HOST)
    await_version(lambda: matches(service_pid(HOST), release / 'zeron-engine'), HOST)
    if gateway:
        linux_update.control('restart', REMOTE)
        await_version(lambda: matches(service_pid(REMOTE), release / 'zeron-remote'), REMOTE)


def rollback(home, backup, apply=False):
    base = (home / '.local/share/zeron-linux-fork').resolve(strict=True)
    current = base / 'current'
    original = current.resolve(strict=True)
    backup = backup.resolve(strict=True)
    if backup.parent != base / 'backups' or not current.is_symlink():
        raise SystemExit('Expected an installer backup and a current release link.')
    previous = Path((backup / 'previous-current.txt').read_text().strip()).resolve(strict=True)
    if previous.parent != base / 'releases' or original.parent != previous.parent or previous == original:
        raise SystemExit('Expected two distinct installed releases.')
    built = json.loads((original / 'build.json').read_text())
    if built.get('previous') != str(previous):
        raise SystemExit('This backup does not match the current release.')
    metadata = json.loads((previous / 'build.json').read_text())
    if set(metadata['binaries']) != {'zeron', 'zeron-engine', 'zeron-remote', 'zeron-sandbox'}:
        raise SystemExit('Incomplete previous release.')
    installer['verify_release'](previous, metadata['version'], metadata['binaries'])
    launcher = home / '.local/bin/zeron'
    files = {launcher: (backup / 'zeron', 0o755),
             home / '.local/share/applications/zeron.desktop': (backup / 'zeron.desktop', 0o644)}
    groups = home / '.config/systemd/user/zeron-host.service.d/groups.conf'
    if (backup / 'zeron-host-groups.conf').is_file():
        files[groups] = (backup / 'zeron-host-groups.conf', 0o644)
    if any(not src.is_file() or src.is_symlink() for src, _ in files.values()):
        raise SystemExit('Missing installer backup files.')
    print(f'Checked {previous.name} for rollback from {original.name}.')
    if not apply:
        return
    reopen = linux_update.queue(home, current, original, original / 'zeron-engine', installer['clean_env']())
    gateway = bool(service_pid(REMOTE))
    saved = {path: (path.read_bytes(), path.stat().st_mode & 0o777) for path in files}
    if current.resolve(strict=True) != original or linux_update.windows(home):
        raise SystemExit('Installation or desktop changed. Rollback cancelled.')
    # The VM launcher remains pinned, as in the installer. No profile is restored.
    try:
        for path, (src, mode) in files.items():
            atomic(path, src.read_bytes(), mode)
        replace_link(current, previous)
        restart(previous, gateway)
    except (Exception, KeyboardInterrupt):
        print('Rollback failed. Restoring the original release.')
        replace_link(current, original)
        for path, (data, mode) in saved.items():
            atomic(path, data, mode)
        restart(original, gateway)
        raise
    if reopen:
        subprocess.run(['systemd-run', '--user', '--quiet', '--collect', str(launcher)], check=True)
        await_version(lambda: any(matches(pid, previous / 'zeron') for pid in linux_update.windows(home)), 'window')
    print(f'Running {previous.name}.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('backup', type=Path)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    rollback(Path.home(), args.backup, args.apply)
