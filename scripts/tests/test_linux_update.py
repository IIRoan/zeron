import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts import linux_update as update


class IdleUpdate(unittest.TestCase):
    def test_activity_during_countdown_requires_new_quiet_period(self):
        pauses = []
        checks = iter([False, True, False, True, True, True])
        update.wait_until_idle(lambda: next(checks), 2, pauses.append)
        self.assertEqual(pauses, [2, 1, 2, 1, 1])

    def test_interruption_abandons_wait(self):
        def interrupt(_):
            raise KeyboardInterrupt

        with self.assertRaises(KeyboardInterrupt):
            update.wait_until_idle(lambda: True, sleep=interrupt)

    def test_unknown_engine_is_never_idle(self):
        with patch.object(subprocess, 'check_output', return_value=b''):
            with self.assertRaises(SystemExit):
                update.engine_idle(Path('engine'), {})

    def test_windows_and_background_work_postpone_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            current = home / 'current'
            current.symlink_to(home)
            wait = update.wait_until_idle
            with (
                patch.object(update, 'windows', side_effect=[[1], [], [], []]),
                patch.object(update, 'engine_idle', side_effect=[False, True, True]) as probe,
                patch.object(update, 'wait_until_idle', side_effect=lambda ready: wait(ready, 1, lambda _: None)),
            ):
                self.assertTrue(update.queue(home, current, home.resolve(), home / 'engine', os.environ))
                self.assertEqual(probe.call_count, 3)

    def test_restart_preserves_disabled_gateway_and_closed_window(self):
        with patch.object(update, 'control') as service, patch.object(update, 'engine_idle', return_value=False):
            update.restart(Path('/home'), Path('/package'), False, {})
            service.assert_any_call('restart', 'zeron-host.service')
            service.assert_any_call('try-restart', 'zeron-remote.service')
