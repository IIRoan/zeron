"""winvm's starts and stops against each other, with stand-ins for QEMU and its helpers: no VM, no systemd, a home of its own."""
import argparse
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import json
import os
from pathlib import Path
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

WINVM = Path(__file__).resolve().parents[2] / 'scripts/winvm/winvm'

# Answers its monitor, and goes off as it is told to (`stubborn`: only by `quit`).
QEMU = '''#!/usr/bin/env python3
import json, os, socket, sys
here = os.path.dirname(sys.argv[0])
if 'help' in sys.argv: print('dbus'); sys.exit()
open(here + '/pids', 'a').write(f'{os.getpid()}\\n')
server = socket.socket(socket.AF_UNIX); server.bind(next(a for a in sys.argv if 'qmp.sock' in a)[5:].split(',')[0]); server.listen()
while True:
    talk = server.accept()[0].makefile('rw'); talk.write('{"QMP": {}}\\n'); talk.flush()
    for line in talk:
        asked = json.loads(line)['execute']
        talk.write('{"return": {}}\\n'); talk.flush()
        if asked == 'system_powerdown': open(here + '/powerdown', 'w')
        if asked == 'quit' or asked == 'system_powerdown' and not os.path.exists(here + '/stubborn'): os._exit(0)
'''
# passt and swtpm: leaves a process behind and its number in the file asked for, after as long as `<name>.wait` says.
HELPER = '''#!/usr/bin/env python3
import os, subprocess, sys, time
here, name = os.path.split(sys.argv[0]); null = subprocess.DEVNULL
open(f'{here}/{name}.asked', 'w')
if os.path.exists(f'{here}/{name}.wait'): time.sleep(float(open(f'{here}/{name}.wait').read()))
left = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)', name], stdin=null, stdout=null, stderr=null, start_new_session=True)
open(here + '/pids', 'a').write(f'{left.pid}\\n')
open(sys.argv[sys.argv.index('--pid') + 1].removeprefix('file='), 'w').write(str(left.pid))
'''


class Winvm(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.bin, self.home, self.run_dir = root / 'bin', root / 'vm', root / 'run/winvm-vm'
        for folder in (self.bin, self.home / 'img', root / 'run'): folder.mkdir(parents=True)
        for name, text in {'qemu-system-x86_64': QEMU, 'passt': HELPER, 'swtpm': HELPER,
                           **dict.fromkeys(('ssh', 'systemctl', 'busctl'), '#!/bin/sh\nexit 1\n')}.items():
            (self.bin / name).write_text(text); (self.bin / name).chmod(0o755)
        (self.home / 'img/win.qcow2').touch()
        with socket.socket() as free: free.bind(('127.0.0.1', 0)); port = free.getsockname()[1]
        (self.home / 'config.json').write_text(json.dumps({'ssh_port': port}))        # (nothing answers there: Windows is always "starting")
        self.env = dict(os.environ, HOME=str(root), WINVM_HOME=str(self.home), XDG_RUNTIME_DIR=str(root / 'run'), PATH=f"{self.bin}:{os.environ['PATH']}")
        self.addCleanup(self.end_all)

    def end_all(self):
        for pid in self.left(): os.kill(pid, signal.SIGKILL)

    def left(self):
        """Every stand-in that still runs."""
        try: pids = [int(pid) for pid in (self.bin / 'pids').read_text().split()]
        except FileNotFoundError: return []
        return [pid for pid in pids if str(self.bin) in (words := self.words(pid)) or 'time.sleep(60)' in words]

    def words(self, pid):
        try: return Path(f'/proc/{pid}/cmdline').read_text()
        except OSError: return ''

    def winvm(self, *args):
        p = subprocess.Popen([sys.executable, str(WINVM), *args], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.addCleanup(lambda: (p.kill(), p.communicate()))
        return p

    def said(self, p, code=0, timeout=20):
        out = p.communicate(timeout=timeout)[0]
        self.assertEqual(p.returncode, code, out)
        return out

    def until(self, holds, what, seconds=8):
        deadline = time.time() + seconds
        while not holds():
            self.assertLess(time.time(), deadline, what)
            time.sleep(0.02)

    def started(self):
        self.said(self.winvm('up', '--wait', '1'), 4)
        self.assertEqual(len(self.left()), 3)            # QEMU, its network and its TPM

    def assert_off(self):
        self.until(lambda: not self.left(), 'something of the VM still runs')
        self.assertEqual(json.loads(self.said(self.winvm('status', '--json')))['state'], 'stopped')
        self.assertEqual([p.name for p in self.run_dir.iterdir() if p.suffix in ('.sock', '.pid') or p.name == 'stopping'], [])

    def test_a_shutdown_during_a_start_ends_what_was_being_started(self):
        (self.bin / 'passt.wait').write_text('1')
        up = self.winvm('up', '--wait', '20')
        self.until((self.bin / 'passt.asked').exists, 'the start did not begin')
        self.assertIn('stopped', self.said(self.winvm('down', '--wait', '10')))
        self.assertIn('the VM stopped while starting', self.said(up, 1))
        self.assert_off()

    def test_a_start_during_a_shutdown_waits_for_it_and_keeps_its_own_machine(self):
        self.started()
        old = (self.run_dir / 'qemu.pid').read_text()
        (self.bin / 'stubborn').touch()
        down = self.winvm('down', '--wait', '20')
        self.until((self.bin / 'powerdown').exists, 'Windows was not asked')
        down.send_signal(signal.SIGSTOP)                 # so it is slow to see that Windows is off
        os.kill(int(old), signal.SIGKILL)
        self.until(lambda: not self.words(int(old)), 'QEMU did not end')
        up = self.winvm('up', '--wait', '20')
        time.sleep(1.5)
        down.send_signal(signal.SIGCONT)
        self.assertIn('stopped', self.said(down))
        self.until(lambda: len(self.left()) == 3 and (self.run_dir / 'qmp.sock').exists(), 'the new machine is not whole')
        time.sleep(0.5)
        self.assertEqual(len(self.left()), 3)
        self.assertIsNone(up.poll())

    def test_a_forced_stop_ends_a_start_that_hangs(self):
        (self.bin / 'passt.wait').write_text('60')
        up = self.winvm('up', '--wait', '30')
        self.until((self.bin / 'passt.asked').exists, 'the start did not begin')
        self.assertIn('stopped', self.said(self.winvm('kill')))
        self.assertIn('the start was stopped', self.said(up, 1, timeout=5))
        self.assert_off()
        (self.bin / 'passt.wait').unlink()
        self.started()                                   # nothing of it is in the next one's way

    def test_a_forced_stop_ends_a_shutdown_that_hangs(self):
        self.started()
        (self.bin / 'stubborn').touch()
        down = self.winvm('down', '--wait', '60')
        self.until((self.bin / 'powerdown').exists, 'Windows was not asked')
        self.assertIn('stopped', self.said(self.winvm('kill'), timeout=8))
        self.assertIn('stopped', self.said(down, timeout=5))
        self.assert_off()

    def test_an_iso_is_attached_whatever_its_name(self):
        with patch.dict(os.environ, self.env):
            loader = SourceFileLoader('winvm', str(WINVM))
            winvm = module_from_spec(spec_from_loader('winvm', loader)); loader.exec_module(winvm)
        iso = self.home / 'Tools 2026, "x64" \\ en.iso'
        iso.touch()
        with patch.object(winvm, 'need_running'), patch.object(winvm, 'qmp') as qmp, patch.object(winvm, 'powershell') as powershell, patch('builtins.print'):
            powershell.return_value.stdout = b'1'
            winvm.cmd_media(argparse.Namespace(iso=str(iso)))
        # As QEMU reads it: words, a quoted one with \ before a quote or \; then options, a comma in one written twice.
        command, _, options = shlex.split(qmp.call_args_list[0].args[1]['command-line'])
        options = dict(one.replace('\0', ',').split('=', 1) for one in options.replace(',,', '\0').split(','))
        self.assertEqual((command, options['file'], options['media']), ('drive_add', str(iso.resolve()), 'cdrom'))


if __name__ == '__main__':
    unittest.main()
