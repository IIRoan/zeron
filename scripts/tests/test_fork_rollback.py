from pathlib import Path
import fcntl
import json
import runpy
import sys
import tempfile
import unittest
from unittest.mock import Mock, call, patch

SCRIPTS = Path(__file__).resolve().parents[1]
with patch.object(sys, 'path', [str(SCRIPTS), *sys.path]):
    rollback = runpy.run_path(str(SCRIPTS / 'rollback-linux-fork.py'))['rollback']
scope = rollback.__globals__
update = scope['linux_update']
restart = scope['restart']


class Rollback(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        base = self.home / '.local/share/zeron-linux-fork'
        self.before = base / 'releases/old'
        self.active = base / 'releases/new'
        self.backup = base / 'backups/from-install'
        self.files = [self.home / '.local/bin/zeron', self.home / '.local/share/applications/zeron.desktop']
        for d in (self.before, self.active, self.backup):
            d.mkdir(parents=True)
        for file in self.files:
            file.parent.mkdir(parents=True)
            file.write_text('new')
            (self.backup / file.name).write_text('old')
        self.link = base / 'current'
        self.link.symlink_to(self.active)
        (self.backup / 'previous-current.txt').write_text(str(self.before))
        (self.active / 'build.json').write_text(json.dumps({'previous': str(self.before)}))
        names = ('zeron', 'zeron-engine', 'zeron-remote', 'zeron-sandbox')
        (self.before / 'build.json').write_text(json.dumps({'version': '1', 'binaries': dict.fromkeys(names, 'sum')}))
        self.profile = self.home / '.zeron/draft'
        self.profile.parent.mkdir()
        self.profile.write_text('new unsent work')
        self.restart = Mock()
        self.check = Mock()
        self.services = Mock()
        self.services.queue.return_value = False
        self.services.windows.return_value = []
        self.enterContext(patch.dict(scope, linux_update=self.services, restart=self.restart, service_pid=lambda _: 1))
        self.enterContext(patch.dict(scope['installer'], verify_release=self.check))

    def test_check_only(self):
        rollback(self.home, self.backup)
        self.check.assert_called_once()
        self.assertEqual(self.link.resolve(), self.active)
        self.services.queue.assert_not_called()
        self.restart.assert_not_called()

    def test_switch_keeps_profile(self):
        rollback(self.home, self.backup, True)
        self.assertEqual(self.link.resolve(), self.before)
        self.restart.assert_called_once_with(self.before, True)
        self.assertEqual([p.read_text() for p in self.files], ['old', 'old'])
        self.assertEqual(self.profile.read_text(), 'new unsent work')

    def test_bad_package_never_switches(self):
        self.check.side_effect = SystemExit('digest mismatch')
        with self.assertRaises(SystemExit):
            rollback(self.home, self.backup, True)
        self.assertEqual(self.link.resolve(), self.active)
        self.restart.assert_not_called()

    def test_failed_service_restores_launcher_and_release(self):
        self.restart.side_effect = [RuntimeError('host failed'), None]
        with self.assertRaisesRegex(RuntimeError, 'host failed'):
            rollback(self.home, self.backup, True)
        self.assertEqual(self.link.resolve(), self.active)
        self.assertEqual([p.read_text() for p in self.files], ['new', 'new'])
        self.restart.assert_called_with(self.active, True)

    def test_unrelated_backup_rejected(self):
        (self.active / 'build.json').write_text('{}')
        with self.assertRaises(SystemExit):
            rollback(self.home, self.backup, True)
        self.restart.assert_not_called()

    def test_backup_for_another_target_with_same_predecessor_is_rejected(self):
        (self.backup / 'installed-current.txt').write_text(str(self.active.parent / 'other'))
        with self.assertRaisesRegex(SystemExit, 'does not match'):
            rollback(self.home, self.backup, True)
        self.services.queue.assert_not_called()

    def test_work_resuming_after_countdown_cancels_rollback(self):
        self.services.engine_idle.return_value = False
        with self.assertRaisesRegex(SystemExit, 'Work resumed'):
            rollback(self.home, self.backup, True)
        self.assertEqual(self.link.resolve(), self.active)
        self.restart.assert_not_called()

    def offline(self, state):
        self.services.offline_host = update.offline_host
        with patch.object(update.subprocess, 'check_output', return_value=state):
            rollback(self.home, self.backup, True, offline=True)

    def test_failed_host_recovers_without_ipc_or_stopping_an_engine(self):
        groups = self.home / '.config/systemd/user/zeron-host.service.d/groups.conf'
        groups.parent.mkdir(parents=True)
        groups.write_text('installed by the failed update')
        (self.backup / 'zeron-host-groups.absent').touch()
        def verify_start(release, gateway, *, offline):
            with (self.home / '.zeron/engine.lock').open('r+') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            restart(release, gateway, offline=offline)
        self.restart.side_effect = verify_start
        with patch.dict(scope, service_pid=lambda unit: int(unit == scope['HOST']), matches=lambda *_: True):
            self.offline('LoadState=loaded\nActiveState=failed\nMainPID=0\n')
        self.services.queue.assert_not_called()
        self.services.engine_idle.assert_not_called()
        self.assertEqual(self.link.resolve(), self.before)
        self.assertFalse(groups.exists())
        self.assertEqual(self.services.control.call_args_list, [
            call('daemon-reload'), call('reset-failed', scope['HOST']), call('start', scope['HOST'])])

    def test_offline_refuses_locked_profile_even_if_unit_stopped(self):
        with (self.home / '.zeron/engine.lock').open('a+') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaisesRegex(SystemExit, 'profile is in use'):
                self.offline('LoadState=loaded\nActiveState=inactive\nMainPID=0\n')
        self.assertEqual(self.link.resolve(), self.active)
        self.restart.assert_not_called()

    def test_offline_refuses_unverified_host_or_open_window(self):
        for state in ('ActiveState=inactive', 'LoadState=loaded\nActiveState=activating\nMainPID=0',
                      'LoadState=loaded\nActiveState=failed\nMainPID=5'):
            with self.subTest(state=state), self.assertRaisesRegex(SystemExit, 'stopped host'):
                self.offline(state)
        self.services.windows.return_value = [12]
        with self.assertRaisesRegex(SystemExit, 'desktop changed'):
            self.offline('LoadState=loaded\nActiveState=inactive\nMainPID=0')
        self.assertEqual(self.link.resolve(), self.active)
        self.restart.assert_not_called()
