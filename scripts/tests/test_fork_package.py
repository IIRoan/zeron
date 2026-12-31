"""Check the staged Linux plugins against the engine's build-time inventory, and an install into a home of its own."""
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
INSTALL = runpy.run_path(str(ROOT / 'scripts/install-linux-fork.py'))


class ForkPackage(unittest.TestCase):
    def test_shared_modules_ship_only_where_needed(self):
        app = ROOT / 'apps/zgx'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            INSTALL['stage_plugins'](root)
            for line in (app / 'plugins-fork/shared-files.txt').read_text().splitlines():
                source, *targets = line.split()
                for target in targets:
                    module = Path(target) / Path(source).name
                    self.assertFalse((app / 'plugins-fork' / module).exists(), module)
                    self.assertEqual((root / 'plugins-builtin' / module).read_bytes(), (app / source).read_bytes())
            self.assertFalse((root / 'plugins-builtin/pr-review/fork_sdk.luau').exists())

    def test_inventory_matches_engine_and_detects_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            probe = root / 'metadata'
            subprocess.run(['rustc', '--edition=2024', ROOT / 'crates/engine/build.rs', '-o', probe],
                           check=True)
            env = dict(os.environ, CARGO_MANIFEST_DIR=str(ROOT / 'crates/engine'),
                       ZERON_LINUX_FORK_BUNDLE='1')
            metadata = subprocess.check_output([probe], cwd=ROOT, env=env, text=True)
            prefix = 'cargo:rustc-env=ZERON_BUILTIN_PLUGINS_DIGEST='
            expected = next(line[len(prefix):] for line in metadata.splitlines() if line.startswith(prefix))
            INSTALL['stage_plugins'](root)
            plugins = INSTALL['package_manifest'](root, 'test')['builtins_sha256']
            self.assertTrue(set(INSTALL['PLUGINS']).issubset(plugins))
            self.assertEqual(INSTALL['builtin_digest'](plugins), expected)
            del plugins['zeron-git']['zeron-plugin.json']
            self.assertNotEqual(INSTALL['builtin_digest'](plugins), expected)

    def test_an_install_gives_the_engine_its_resource_groups(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, home = Path(tmp), Path(tmp) / 'home'
            for folder in ('home', 'bin', 'stage'):
                (root / folder).mkdir()
            INSTALL['stage_plugins'](root / 'stage')
            digest = INSTALL['builtin_digest'](INSTALL['package_manifest'](root / 'stage', 'test')['builtins_sha256'])
            head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
            stand_ins = {'app': 'echo zeron 9.9.9', 'remote': '', 'helper': '', 'bin/file': 'echo statically linked',
                         'bin/systemctl': f'echo "$@" >> {root}/systemctl', 'bin/update-desktop-database': '',
                         'engine': f'case $1 in --build-id) echo {head};; --version) echo zeron-engine 9.9.9;; *) echo {digest};; esac'}
            for name, script in stand_ins.items():
                (root / name).write_text(f'#!/bin/sh\n{script}\n')
                (root / name).chmod(0o755)
            (root / 'native.json').write_text(json.dumps(
                {str(p.relative_to(ROOT)): INSTALL['sha'](p) for p in (ROOT / 'apps/zgx/src').rglob('*.rs')}))

            def install(*flags):
                return subprocess.check_output(
                    [sys.executable, ROOT / 'scripts/install-linux-fork.py', '--app', root / 'app', '--engine', root / 'engine', '--remote', root / 'remote',
                     '--sandbox-helper', root / 'helper', '--native-source', root / 'native.json', *flags],
                    env=dict(os.environ, HOME=str(home), PATH=f'{root}/bin:{os.environ["PATH"]}'), text=True)

            install()
            self.assertEqual(list(home.iterdir()), [])
            drop_in = home / '.config/systemd/user/zeron-host.service.d/groups.conf'
            for label, before in (('first', None), ('again', '[Service]\n# the person changed it\n')):
                if before:
                    install('--prepare', '--label', 'prepared')
                    drop_in.write_text(before)
                said = install('--apply', '--label', label)
                self.assertEqual(drop_in.read_bytes(), (ROOT / 'scripts/linux-safeguards/zeron-host-groups.conf').read_bytes())
                self.assertIn('Restart the app and the engine together', said)
            self.assertIn(before, [p.read_text() for p in home.glob('.local/share/zeron-linux-fork/backups/*/zeron-host-groups.conf')])
            # Nothing is restarted by itself.
            self.assertEqual((root / 'systemctl').read_text(), '--user daemon-reload\n' * 2)

            # A release prepared on 'first' must roll back to 'again' when applied now.
            base = home / '.local/share/zeron-linux-fork'
            previous = (base / 'current').resolve()
            install('--apply', '--label', 'prepared')
            backup, = (base / 'backups').glob('*-prepared')
            self.assertEqual((backup / 'previous-current.txt').read_text().strip(), str(previous))
            self.assertEqual((backup / 'installed-current.txt').read_text().strip(), str((base / 'current').resolve()))
            subprocess.run([sys.executable, ROOT / 'scripts/rollback-linux-fork.py', backup],
                           env=dict(os.environ, HOME=str(home)), check=True)


if __name__ == '__main__':
    unittest.main()
