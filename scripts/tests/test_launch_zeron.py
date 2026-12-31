"""The launcher opens the window where its memory is never swapped out, and still opens it without systemd."""
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

LAUNCHER = Path(__file__).resolve().parents[1] / 'launch-zeron.py'
WINDOW = '''#!/bin/sh
{ echo "$@"; cat "/sys/fs/cgroup$(cut -d: -f3- /proc/self/cgroup)/memory.swap.max"; } > "$HOME/opened"
'''


class Launch(unittest.TestCase):
    def opened(self, systemd_run=None):
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            release = home / '.local/share/zeron-linux-fork/releases/one'
            release.mkdir(parents=True)
            (release.parents[1] / 'current').symlink_to(release)
            (release / 'zeron').write_text(WINDOW)
            (release / 'zeron').chmod(0o755)
            env = {**os.environ, 'HOME': str(home), 'NIRI_SOCKET': ''}
            if systemd_run:
                fake = home / '.local/bin/systemd-run'
                fake.parent.mkdir(parents=True)
                fake.write_text(systemd_run)
                fake.chmod(0o755)
            subprocess.run([sys.executable, str(LAUNCHER), 'main'], env=env, check=True, timeout=20)
            return (home / 'opened').read_text().split()

    def test_status_distinguishes_running_and_selected_releases(self):
        with tempfile.TemporaryDirectory() as home:
            base = Path(home) / '.local/share/zeron-linux-fork'
            old, new = (base / 'releases' / name for name in ('old', 'new'))
            old.mkdir(parents=True)
            new.mkdir()
            current = base / 'current'
            current.symlink_to(old)

            def status():
                return json.loads(subprocess.check_output(
                    [sys.executable, str(LAUNCHER), '--status'], env={**os.environ, 'HOME': home}, timeout=5))

            # Each stand-in blocks on its full stdout pipe without running Zeron.
            for name in ('zeron', 'zeron-engine'):
                shutil.copy('/usr/bin/yes', old / name)
            with subprocess.Popen([old / 'zeron', 'main'], stdout=subprocess.PIPE) as window, \
                    subprocess.Popen([old / 'zeron-engine', 'headless'], stdout=subprocess.PIPE) as engine:
                try:
                    self.assertFalse(status()['restart_needed'])
                    current.unlink()
                    current.symlink_to(new)
                    result = status()
                    self.assertEqual(result['release'], str(new))
                    self.assertEqual(result['windows'], [window.pid])
                    self.assertTrue(result['restart_needed'])
                    self.assertCountEqual(result['processes'], [
                        {'pid': window.pid, 'kind': 'window', 'release': str(old)},
                        {'pid': engine.pid, 'kind': 'engine', 'release': str(old)}])
                finally:
                    window.terminate()
                    engine.terminate()
            self.assertFalse(status()['restart_needed'])

    def test_never_swapped(self):
        if subprocess.run(['systemd-run', '--user', '--scope', '--quiet', 'true'], capture_output=True).returncode:
            self.skipTest('no systemd user session')
        self.assertEqual(self.opened(), ['main', '0'])

    def test_opens_without_systemd(self):
        self.assertEqual(self.opened('#!/bin/sh\nexit 1\n')[0], 'main')


if __name__ == '__main__':
    unittest.main()
