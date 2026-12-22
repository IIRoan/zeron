#!/usr/bin/python3
"""Live, isolated regression checks for the installed bounded command runner."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


RUNNER = str(Path.home() / ".local/bin/zeron-check")


@unittest.skipUnless(Path(RUNNER).is_file() and os.environ.get("DBUS_SESSION_BUS_ADDRESS"), "requires the installed runner and a Linux systemd user session")
class LinuxSafeguards(unittest.TestCase):
    def test_stdio_environment_cwd_limits_and_exit_status(self):
        code = """import json,os,pathlib,resource,subprocess,sys
cg=pathlib.Path('/sys/fs/cgroup')/pathlib.Path('/proc/self/cgroup').read_text().strip().split('::')[1].lstrip('/')
failure=subprocess.check_output(['systemctl','--user','show',cg.name,'-p','TimeoutStopFailureMode','--value'],text=True).strip()
print(json.dumps({'cwd':os.getcwd(),'sentinel':os.environ['GUARD_TEST_SENTINEL'],'workers':os.environ['GOMAXPROCS'],'input':sys.stdin.read(),'max':(cg/'memory.max').read_text().strip(),'swap':(cg/'memory.swap.max').read_text().strip(),'core':resource.getrlimit(resource.RLIMIT_CORE),'timeoutFailureMode':failure}))
print('stderr-preserved',file=sys.stderr)
raise SystemExit(23)
"""
        env = dict(os.environ, GUARD_TEST_SENTINEL="$(must remain literal)", GOMAXPROCS="3")
        with tempfile.TemporaryDirectory() as cwd:
            run = subprocess.run([RUNNER, "--memory", "256MiB", "--swap", "0", "--timeout", "20s", "--", "/usr/bin/python3", "-c", code], cwd=cwd, env=env, input="stdin-preserved", capture_output=True, text=True, timeout=30)
        self.assertEqual(run.returncode, 23, run.stderr)
        data = json.loads(run.stdout)
        self.assertEqual(data["cwd"], cwd)
        self.assertEqual(data["sentinel"], env["GUARD_TEST_SENTINEL"])
        self.assertEqual(data["workers"], "3")
        self.assertEqual(data["input"], "stdin-preserved")
        self.assertEqual(data["max"], str(256 * 1024**2))
        self.assertEqual(data["swap"], "0")
        self.assertEqual(data["core"], [0, 0])
        self.assertEqual(data["timeoutFailureMode"], "kill")
        self.assertIn("stderr-preserved", run.stderr)

    def test_oversized_allocation_is_killed_inside_its_job(self):
        run = subprocess.run([RUNNER, "--memory", "96M", "--swap", "0", "--timeout", "10s", "--", "/usr/bin/python3", "-c", "payload=bytearray(256*1024*1024);print('unexpected success')"], capture_output=True, text=True, timeout=25)
        self.assertNotEqual(run.returncode, 0)
        self.assertNotIn("unexpected success", run.stdout)
        self.assertIn("oom-kill", run.stderr)

    def test_timeout_removes_detached_descendants(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "pid.json"
            child = f"import os,pathlib,json,time;os.setsid();pathlib.Path({str(marker)!r}).write_text(json.dumps({{'pid':os.getpid(),'start':pathlib.Path('/proc/self/stat').read_text().split()[21]}}));time.sleep(30)"
            parent = f"import subprocess,pathlib,time;subprocess.Popen(['/usr/bin/python3','-c',{child!r}]);p=pathlib.Path({str(marker)!r});deadline=time.monotonic()+5\nwhile not p.exists() and time.monotonic()<deadline:time.sleep(0.02)\nassert p.exists()\ntime.sleep(30)"
            run = subprocess.run([RUNNER, "--memory", "128M", "--swap", "0", "--timeout", "7s", "--", "/usr/bin/python3", "-c", parent], capture_output=True, text=True, timeout=20)
            self.assertNotEqual(run.returncode, 0)
            self.assertIn("timeout", run.stderr)
            self.assertTrue(marker.exists(), run.stderr)
            info = json.loads(marker.read_text())
            statfile = Path("/proc") / str(info["pid"]) / "stat"
            alive = statfile.exists() and statfile.read_text().split()[21] == info["start"]
            self.assertFalse(alive, "a detached descendant survived the job timeout")

    def test_killed_runner_removes_its_job(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "pid.json"
            code = f"import os,pathlib,json,time;pathlib.Path({str(marker)!r}).write_text(json.dumps({{'pid':os.getpid(),'start':pathlib.Path('/proc/self/stat').read_text().split()[21]}}));time.sleep(30)"
            process = subprocess.Popen([RUNNER, "--memory", "128M", "--timeout", "20s", "--", "/usr/bin/python3", "-c", code], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                deadline = time.monotonic() + 8
                while not marker.exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(marker.exists(), "fixture did not start")
                info = json.loads(marker.read_text())
                process.kill()
                process.wait(timeout=5)
                statfile = Path("/proc") / str(info["pid"]) / "stat"
                deadline = time.monotonic() + 5
                while statfile.exists() and time.monotonic() < deadline:
                    if statfile.read_text().split()[21] != info["start"]:
                        break
                    time.sleep(0.02)
                self.assertFalse(statfile.exists() and statfile.read_text().split()[21] == info["start"], "the job survived its runner's SIGKILL")
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=10)


if __name__ == "__main__":
    unittest.main(verbosity=2)
