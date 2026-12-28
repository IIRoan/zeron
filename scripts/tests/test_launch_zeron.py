"""The launcher opens the window where its memory is never swapped out, and still opens it without systemd."""
import os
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

    def test_never_swapped(self):
        if subprocess.run(['systemd-run', '--user', '--scope', '--quiet', 'true'], capture_output=True).returncode:
            self.skipTest('no systemd user session')
        self.assertEqual(self.opened(), ['main', '0'])

    def test_opens_without_systemd(self):
        self.assertEqual(self.opened('#!/bin/sh\nexit 1\n')[0], 'main')


if __name__ == '__main__':
    unittest.main()
