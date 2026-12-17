#!/usr/bin/env python3
"""Run service/cache and per-turn progress regressions in Zeron's real Luau runtime.

Requires a native Linux app and desktop session. No engine, services or agents
are started. Usage: python3 scripts/tests/test_service_status.py --app PATH
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='zeron-service-status-') as temporary:
        folder = Path(temporary)
        for source, name in [
            ('apps/zgx/plugins-fork/fork_project.luau', 'fork_project.luau'),
            ('apps/zgx/plugins-fork/project-services/model.luau', 'model.luau'),
            ('apps/zgx/plugins-fork/project-services/running_model.luau', 'running_model.luau'),
            ('apps/zgx/plugins-fork/linux-workbench/screens/setup_wait.luau', 'setup_wait.luau'),
            ('scripts/tests/fixtures/service_status.luau', 'app.luau'),
        ]:
            shutil.copy2(ROOT / source, folder / name)
        env = dict(os.environ, XDG_DATA_HOME=str(folder / 'data'), ZERON_DATA_DIR=str(folder / 'profile'), ZERON_AUTO_UPDATE='0')
        for key in ['ZERON_ZGX_DEV_PLUGINS', 'ZERON_IPC_TOKEN', 'ZERON_IPC_TOKEN_FILE']:
            env.pop(key, None)
        # A private bus isolates the application ID. No activation directories:
        # tests must not start portals that share the desktop's FUSE mount.
        config = folder / 'bus.conf'
        config.write_text(f'''<busconfig>
<type>session</type><listen>unix:tmpdir={folder}</listen><auth>EXTERNAL</auth>
<policy context="default"><allow user="*"/><allow own="*"/>
<allow send_destination="*"/><allow receive_sender="*"/></policy>
</busconfig>''')
        dbus = shutil.which('dbus-run-session') or '/home/linuxbrew/.linuxbrew/opt/dbus/bin/dbus-run-session'
        command = [dbus, '--config-file=' + str(config)]
        daemon = Path(dbus).parent / 'dbus-daemon'
        if daemon.is_file():
            command.append('--dbus-daemon=' + str(daemon))
        command += ['--', str(args.app.resolve()), 'fixture=' + str(folder / 'app.luau')]
        with (folder / 'app.log').open('w') as log:
            process = subprocess.Popen(command, env=env, stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                text = (folder / 'app.log').read_text()
                passed = next((line for line in text.splitlines() if 'PASS service status regressions:' in line), None)
                if passed:
                    print(json.dumps({'passed': True, 'result': passed}))
                    return
                if process.poll() is not None:
                    break
                time.sleep(.05)
            raise RuntimeError('Native Luau regression fixture failed:\n' + (folder / 'app.log').read_text()[-5000:])
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


if __name__ == '__main__':
    main()
