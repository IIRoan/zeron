"""Exercise the updater in disposable local repositories, without network access."""
import os
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


UPDATER = Path(__file__).resolve().parents[1] / "update-upstream.sh"


class UpdateUpstreamTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.upstream = self.root / "upstream"
        self.fork = self.root / "fork"
        self.env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull,
                        ZERON_RELEASE_NOTES_OFFLINE="1",
                        GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="Updater Test",
                        GIT_AUTHOR_EMAIL="test@example.invalid",
                        GIT_COMMITTER_NAME="Updater Test",
                        GIT_COMMITTER_EMAIL="test@example.invalid")
        self.upstream.mkdir()
        self.git(self.upstream, "init", "-q", "-b", "main")
        (self.upstream / "shared.txt").write_text("base\n")
        (self.upstream / "Cargo.toml").write_text('[workspace.package]\nversion = "9.9.8"\n')
        self.commit(self.upstream, "base")
        self.git(self.upstream, "tag", "v9.9.8")
        self.git(self.root, "clone", "-q", str(self.upstream), str(self.fork))
        self.git(self.fork, "remote", "add", "upstream", str(self.upstream))
        scripts = self.fork / "scripts"
        scripts.mkdir()
        shutil.copy2(UPDATER, scripts / "update-upstream.sh")
        shutil.copy2(UPDATER.parent / "snapshot-release-notes.py", scripts / "snapshot-release-notes.py")
        self.checker = scripts / "check-linux-fork.sh"
        self.checker.write_text("#!/bin/sh\nexit 0\n")
        self.checker.chmod(0o755)
        (self.fork / "custom.txt").write_text("Linux customization\n")
        self.commit(self.fork, "custom fork")

    def run_command(self, cwd, *args, check=True):
        return subprocess.run(args, cwd=cwd, env=self.env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              check=check)

    def git(self, cwd, *args):
        return self.run_command(cwd, "git", "-c", "commit.gpgsign=false", *args).stdout.strip()

    def commit(self, cwd, message):
        self.git(cwd, "add", "-A")
        self.git(cwd, "commit", "-qm", message)

    def release(self, path="upstream.txt"):
        (self.upstream / "Cargo.toml").write_text('[workspace.package]\nversion = "9.9.9"\n')
        (self.upstream / path).write_text("upstream update\n")
        self.commit(self.upstream, "release")
        self.git(self.upstream, "tag", "v9.9.9")

    def update(self, *args):
        # Disable signing locally in these temporary repositories only.
        self.git(self.fork, "config", "commit.gpgsign", "false")
        return self.run_command(self.fork, "bash", "scripts/update-upstream.sh",
                                *(args or ("v9.9.9",)), check=False)

    def mock_action(self, bundle, conclusion="success"):
        commands = self.root / "bin"
        commands.mkdir()
        gh = commands / "gh"
        gh.write_text("#!/usr/bin/env python3\n"
                      "import pathlib, shutil, sys\n"
                      "if sys.argv[1] == 'api':\n"
                      f"    print({(conclusion + '\tworkflow_dispatch\t.github/workflows/update-linux-fork.yml\tmain')!r})\n"
                      "elif sys.argv[1:3] == ['run', 'download']:\n"
                      "    dest = pathlib.Path(sys.argv[sys.argv.index('--dir') + 1])\n"
                      f"    shutil.copyfile({str(bundle)!r}, dest / 'linux-fork-update.bundle')\n"
                      "else: sys.exit(1)\n")
        gh.chmod(0o755)
        self.env["PATH"] = str(commands) + os.pathsep + self.env["PATH"]

    def test_merge_preserves_customizations_and_repeat_is_noop(self):
        self.release()
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.fork / "custom.txt").read_text(), "Linux customization\n")
        self.assertEqual((self.fork / "upstream.txt").read_text(), "upstream update\n")
        catalog = json.loads((self.fork / "docs/releases/changelog.json").read_text())
        self.assertEqual([e["version"] for e in catalog["releases"]], ["9.9.9", "9.9.8"])
        self.assertIn("custom fork", catalog["releases"][0]["fork_changes"])
        self.assertEqual(self.git(self.fork, "status", "--porcelain"), "")
        head = self.git(self.fork, "rev-parse", "HEAD")
        self.assertEqual(self.update().returncode, 0)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)
        self.assertTrue(self.git(self.fork, "branch", "--list", "backup/pre-upstream-*"))

    def test_dirty_work_is_preserved(self):
        self.release()
        (self.fork / "custom.txt").write_text("unsaved local work\n")
        (self.fork / "untracked.txt").write_text("keep me\n")
        self.git(self.fork, "add", "custom.txt")
        head = self.git(self.fork, "rev-parse", "HEAD")
        self.assertNotEqual(self.update().returncode, 0)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)
        self.assertEqual(self.git(self.fork, "show", ":custom.txt"), "unsaved local work")
        self.assertEqual((self.fork / "untracked.txt").read_text(), "keep me\n")

    def test_conflict_can_be_aborted_without_losing_the_fork(self):
        (self.fork / "shared.txt").write_text("fork edit\n")
        self.commit(self.fork, "overlapping fork edit")
        self.release("shared.txt")
        head = self.git(self.fork, "rev-parse", "HEAD")
        self.assertNotEqual(self.update().returncode, 0)
        self.assertIn("shared.txt", self.git(self.fork, "diff", "--name-only", "--diff-filter=U"))
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)
        self.git(self.fork, "merge", "--abort")
        self.assertEqual((self.fork / "shared.txt").read_text(), "fork edit\n")
        self.assertEqual(self.git(self.fork, "status", "--porcelain"), "")

    def test_template_copies_the_fork_dropped_stay_out(self):
        copy = "apps/zgx/ui/templates/zeron-v2/ds/sidebar.luau"
        kept = "apps/zgx/ui/templates/zeron-v2/screens/shell/page.luau"
        for path in (copy, kept, "other.txt"):
            (self.upstream / path).parent.mkdir(parents=True, exist_ok=True)
            (self.upstream / path).write_text("base\n")
        self.commit(self.upstream, "a template")
        self.git(self.fork, "pull", "-q", "--no-rebase", "--no-edit", "upstream", "main")
        self.git(self.fork, "rm", "-q", copy)
        self.commit(self.fork, "the template uses the app's own sidebar")
        (self.upstream / copy).write_text("upstream edit\n")
        (self.upstream / kept).write_text("upstream page\n")
        self.release()
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Left out, as the fork has it: " + copy, result.stdout)
        self.assertFalse((self.fork / copy).exists())
        self.assertEqual((self.fork / kept).read_text(), "upstream page\n")

    def test_other_files_the_fork_deleted_still_need_a_person(self):
        self.git(self.fork, "rm", "-q", "shared.txt")
        self.commit(self.fork, "drop a shared file")
        (self.upstream / "shared.txt").write_text("upstream fix\n")
        self.release()
        result = self.update()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DU shared.txt", self.git(self.fork, "status", "--porcelain"))

    def test_version_conflict_leaves_clear_recovery_instructions(self):
        (self.fork / "Cargo.toml").write_text('[workspace.package]\nversion="9.9.7"\n')
        self.commit(self.fork, "fork version edit")
        self.release()
        result = self.update()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("snapshot-release-notes.py --tag v9.9.9 --fork-head", result.stdout)
        self.assertIn("git merge --abort", result.stdout)
        self.git(self.fork, "merge", "--abort")
        self.assertEqual(self.git(self.fork, "status", "--porcelain"), "")

    def test_failed_checks_leave_merge_uncommitted(self):
        self.checker.write_text("#!/bin/sh\nexit 1\n")
        self.commit(self.fork, "failing checks")
        self.release()
        head = self.git(self.fork, "rev-parse", "HEAD")
        self.assertNotEqual(self.update().returncode, 0)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)
        self.git(self.fork, "rev-parse", "--verify", "MERGE_HEAD")
        self.assertNotEqual(self.update().returncode, 0)

    def beta(self, sync_exit=0):
        """The app's sync and notes snapshot as stubs that record their calls."""
        calls = self.root / "beta-calls"
        self.env["BETA_CALLS"] = str(calls)
        stub = ("#!/usr/bin/env python3\nimport os, sys\n"
                "open(os.environ['BETA_CALLS'], 'a').write(' '.join(sys.argv) + '\\n')\n")
        (self.fork / "scripts/sync-zgx-fork.py").write_text(stub + f"sys.exit({sync_exit})\n")
        notes = self.fork / "apps/zgx/scripts/snapshot-fork-release-notes.py"
        notes.parent.mkdir(parents=True)
        notes.write_text(stub + "open('apps/zgx/plugins-fork/linux-workbench/screens/release_data.luau', 'w')"
                                ".write('notes\\n')\n")
        (self.fork / "apps/zgx/plugins-fork/linux-workbench/screens").mkdir(parents=True)
        (self.fork / "apps/zgx/plugins-fork/linux-workbench/screens/release_data.luau").write_text("old\n")
        self.commit(self.fork, "beta")
        return calls

    def test_beta_is_synced_to_the_merged_release(self):
        calls = self.beta()
        self.release()
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stdout)
        tag = self.git(self.fork, "rev-parse", "v9.9.9^{commit}")
        self.assertIn(f"scripts/sync-zgx-fork.py --to {tag}", calls.read_text())
        self.assertEqual(self.git(self.fork, "show", "HEAD:apps/zgx/plugins-fork/linux-workbench/screens/release_data.luau"),
                         "notes")

    def test_beta_sync_problems_leave_the_merge_uncommitted(self):
        self.beta(sync_exit=1)
        self.release()
        head = self.git(self.fork, "rev-parse", "HEAD")
        result = self.update()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sync-zgx-fork.py --to", result.stdout)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)
        self.git(self.fork, "rev-parse", "--verify", "MERGE_HEAD")

    def test_trial_ref_merges_without_release_notes(self):
        self.release()
        self.git(self.fork, "fetch", "-q", "upstream")
        result = self.update("--ref", "upstream/main")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.fork / "upstream.txt").read_text(), "upstream update\n")
        self.assertFalse((self.fork / "docs/releases/changelog.json").exists())
        self.assertTrue(self.git(self.fork, "branch", "--list", "backup/pre-upstream-ref-upstream-main-*"))

    def checked_action_bundle(self):
        self.release()
        ci = self.root / "ci"
        self.git(self.root, "clone", "-q", str(self.fork), str(ci))
        self.git(ci, "switch", "-qc", "maintenance/upstream-42-1")
        self.git(ci, "fetch", str(self.upstream), "main")
        self.git(ci, "merge", "--no-ff", "-m", "Merge upstream v9.9.9 into Linux fork", "FETCH_HEAD")
        bundle = self.root / "checked.bundle"
        self.git(ci, "bundle", "create", str(bundle), "maintenance/upstream-42-1", "^main")
        self.mock_action(bundle)
        return self.git(ci, "rev-parse", "HEAD")

    def test_checked_action_bundle_preserves_new_local_commits(self):
        self.checked_action_bundle()
        (self.fork / "new-local.txt").write_text("new local customization\n")
        self.commit(self.fork, "local work since the Action")
        result = self.update("--from-run", "42")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.fork / "new-local.txt").read_text(), "new local customization\n")
        self.assertEqual((self.fork / "upstream.txt").read_text(), "upstream update\n")
        self.assertEqual(self.git(self.fork, "status", "--porcelain"), "")
        self.assertEqual(self.git(self.fork, "log", "-1", "--format=%s"),
                         "Merge upstream v9.9.9 from Action run 42 into Linux fork")
        head = self.git(self.fork, "rev-parse", "HEAD")
        self.assertEqual(self.update("--from-run", "42").returncode, 0)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)

    def test_checked_action_bundle_fast_forwards_an_unchanged_fork(self):
        checked = self.checked_action_bundle()
        result = self.update("--from-run", "42")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), checked)
        self.assertEqual((self.fork / "upstream.txt").read_text(), "upstream update\n")
        self.assertEqual(self.git(self.fork, "status", "--porcelain"), "")
        self.assertTrue(self.git(self.fork, "branch", "--list", "backup/pre-upstream-run-42-*"))

    def test_failed_action_cannot_be_imported(self):
        self.mock_action(self.root / "missing.bundle", conclusion="failure")
        head = self.git(self.fork, "rev-parse", "HEAD")
        result = self.update("--from-run", "42")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("successful manual Linux fork update", result.stdout)
        self.assertEqual(self.git(self.fork, "rev-parse", "HEAD"), head)


if __name__ == "__main__":
    unittest.main()
