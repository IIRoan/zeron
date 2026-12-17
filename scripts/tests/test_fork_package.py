"""Check the staged Linux plugins against the engine's build-time inventory."""
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
INSTALL = runpy.run_path(str(ROOT / 'scripts/install-linux-fork.py'))


class ForkPackage(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main()
