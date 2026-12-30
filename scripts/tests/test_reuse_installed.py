"""Build inputs must remain identical outside the packaged UI."""
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

installer = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'install-linux-fork.py'))
reuse = installer['installed_binaries']


class Reuse(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.repo, text=True).strip()

    def commit(self, path):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('change')
        self.git('add', path)
        self.git('-c', 'user.name=Test', '-c', 'user.email=test@example.test', 'commit', '-qm', path)
        return self.git('rev-parse', 'HEAD')

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / 'source'
        self.repo.mkdir()
        self.git('init', '-q')
        self.old = self.commit('Cargo.toml')
        self.head = self.commit('apps/zgx/ui/ds/button.luau')
        self.current = Path(tmp.name) / 'installed'
        self.current.mkdir()
        (self.current / 'source-changes.patch').touch()
        names = ('zeron', 'zeron-engine', 'zeron-remote', 'zeron-sandbox')
        self.manifest = dict(source_revision=self.head, binary_revision=self.old,
                             source_files={}, binaries=dict.fromkeys(names, 'sum'), version='1')
        (self.current / 'build.json').write_text(json.dumps(self.manifest))

    def test_ui_keeps_original_provenance_and_verifies_package(self):
        with patch.dict(reuse.__globals__, verify_release=unittest.mock.Mock()):
            revision, paths = reuse(self.repo, self.current, self.head)
            self.assertEqual(self.old, revision)
            self.assertEqual(self.current / 'zeron-engine', paths[1])
            reuse.__globals__['verify_release'].assert_called_once_with(self.current, '1', self.manifest['binaries'])

    def test_native_plugin_and_protocol_changes_require_rebuild(self):
        for path in ('apps/zgx/src/main.rs', 'apps/zgx/plugins-fork/init.luau', 'crates/proto/src/lib.rs'):
            with self.subTest(path=path):
                self.git('switch', '--detach', '-q', self.head)
                with self.assertRaisesRegex(SystemExit, 'full build'):
                    reuse(self.repo, self.current, self.commit(path))

    def test_dirty_inputs_are_rejected(self):
        (self.repo / 'untracked').touch()
        with self.assertRaisesRegex(SystemExit, 'Commit all changes'):
            reuse(self.repo, self.current, self.head)
        (self.repo / 'untracked').unlink()
        (self.current / 'source-changes.patch').write_text('dirty')
        with self.assertRaisesRegex(SystemExit, 'uncommitted inputs'):
            reuse(self.repo, self.current, self.head)


if __name__ == '__main__':
    unittest.main()
