#!/usr/bin/python3
"""Live, isolated regression checks for the installed bounded command runner.

Run from an agent or terminal of an engine that keeps resource groups, they cover
the runner's jobs there; anywhere else its systemd services.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import unittest


RUNNER = os.environ.get("ZERON_CHECK", str(Path.home() / ".local/bin/zeron-check"))
OWN = Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1]
# <service>/agents/<chat> or <service>/work/<chat>/<job>
IN_ENGINE = "/agents/" in OWN or "/work/" in OWN


@unittest.skipUnless(Path(RUNNER).is_file() and (IN_ENGINE or os.environ.get("DBUS_SESSION_BUS_ADDRESS")), "requires the installed runner and a Linux systemd user session")
class LinuxSafeguards(unittest.TestCase):
    def job(self, first_line):
        """The group of the job that a runner in an engine names on its first line."""
        root, chat = re.fullmatch(r"(/.+)/(?:agents|work)/([^/]+)(?:/[^/]+)?", OWN).groups()
        return Path("/sys/fs/cgroup" + root) / "work" / chat / first_line.split()[-1]

    def wait_for(self, running, name):
        """Whether the process that calls itself `name` is there, or gone, within 8 s."""
        deadline = time.monotonic() + 8
        while True:
            found = subprocess.run(["pgrep", "-f", f"^{name} "], stdout=subprocess.DEVNULL).returncode == 0
            if found == running or time.monotonic() > deadline:
                return found == running
            time.sleep(0.05)

    def test_stdio_environment_cwd_limits_and_exit_status(self):
        code = """import json,os,pathlib,resource,subprocess,sys
in_engine=IN_ENGINE
cg=pathlib.Path('/sys/fs/cgroup')/pathlib.Path('/proc/self/cgroup').read_text().strip().split('::')[1].lstrip('/')
failure='kill' if in_engine else subprocess.check_output(['systemctl','--user','show',cg.name,'-p','TimeoutStopFailureMode','--value'],text=True).strip()
print(json.dumps({'cwd':os.getcwd(),'sentinel':os.environ['GUARD_TEST_SENTINEL'],'workers':os.environ['GOMAXPROCS'],'input':sys.stdin.read(),'max':(cg/'memory.max').read_text().strip(),'swap':(cg/'memory.swap.max').read_text().strip(),'core':resource.getrlimit(resource.RLIMIT_CORE),'timeoutFailureMode':failure}))
print('stderr-preserved',file=sys.stderr)
raise SystemExit(23)
""".replace("IN_ENGINE", str(IN_ENGINE))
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

    def test_exit_status_of_signals_and_missing_commands(self):
        signals = [(["sh", "-c", f"kill -{name} $$"], 255) for name in ("KILL", "TERM", "INT", "HUP", "PIPE")]
        # A failing test script that ends its helpers, and with them itself, as it exits.
        cleanup = ["bash", "-c", "trap 'kill 0' EXIT; sleep 60 & echo '1 test failed'; exit 3"]
        waits = [sys.executable, "-c", "import os\nif os.fork() == 0: os._exit(0)\ntry:\n    while True: os.wait()\nexcept ChildProcessError: raise SystemExit(3)"]
        stubborn = ["bash", "-c", "(trap '' TERM; sleep 60) >/dev/null 2>&1 & sleep 0.3; exit 0"]
        cases = [*signals, (cleanup, 255), (waits, 3), (stubborn, 0), (["/no/such/command"], 1), (["true"], 0)]
        runs = [subprocess.Popen([RUNNER, "--memory", "128M", "--timeout", "10s", "--", *command], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for command, _ in cases]
        for (command, expected), run in zip(cases, runs):
            _, errors = run.communicate(timeout=30)
            self.assertEqual(run.returncode, expected, f"{command}: {errors}")
            self.assertNotIn("timeout", errors)

    def test_a_command_that_signals_its_group_does_not_outlive_its_runner(self):
        name = f"group-check-{os.getpid()}"
        runner = subprocess.Popen([RUNNER, "--memory", "128M", "--timeout", "30s", "--", "bash", "-c", f"trap '' TERM; kill 0; exec -a {name} sleep 30"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertTrue(self.wait_for(True, name), "fixture did not start")
        runner.kill()
        runner.wait(timeout=5)
        self.assertTrue(self.wait_for(False, name), "the command survived its runner")

    def test_the_last_lines_of_a_filter_arrive(self):
        script = "exec > >(sed -u 's/^/[build] /') 2>&1; seq 1 3000; echo 'ERROR: the reason'; exit 3"
        run = subprocess.run([RUNNER, "--memory", "128M", "--timeout", "20s", "--", "bash", "-c", script], capture_output=True, text=True, timeout=30)
        lines = run.stdout.splitlines()
        self.assertEqual((run.returncode, len(lines), lines[-1]), (3, 3001, "[build] ERROR: the reason"))

    def test_closed_streams_do_not_end_the_command(self):
        with tempfile.TemporaryDirectory() as directory:
            for closed in ("<&-", ">&-", "2>&-"):
                marker = Path(directory) / closed.replace("&", "").replace("<", "0").replace(">", "o")
                code = subprocess.run(["bash", "-c", f'"$0" --memory 128M --timeout 20s -- sh -c \'sleep 0.3; : > "$1"; exit 7\' sh "$1" {closed}', RUNNER, str(marker)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30).returncode
                self.assertEqual((code, marker.exists()), (7, True), closed)

    @unittest.skipUnless(IN_ENGINE, "a service's stderr belongs to systemd-run")
    def test_a_reader_of_stderr_that_has_gone_changes_nothing(self):
        run = subprocess.Popen([RUNNER, "--memory", "128M", "--timeout", "20s", "--", "sh", "-c", "sleep 3; exit 7"], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        freeze = self.job(run.stderr.readline()) / "cgroup.freeze"
        run.stderr.close()
        freeze.write_text("1")
        time.sleep(2)
        freeze.write_text("0")
        self.assertEqual(run.wait(timeout=20), 7)

    @unittest.skipUnless(IN_ENGINE, "only an engine pauses jobs")
    def test_paused_time_does_not_count_towards_the_timeout(self):
        run = subprocess.Popen([RUNNER, "--timeout", "4s", "--", "sh", "-c", "sleep 2; echo finished"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        freeze = self.job(run.stderr.readline()) / "cgroup.freeze"
        time.sleep(0.5)
        freeze.write_text("1")
        time.sleep(6)
        freeze.write_text("0")
        output, errors = run.communicate(timeout=15)
        self.assertEqual((run.returncode, output), (0, "finished\n"), errors)
        self.assertIn("paused while other work needs the memory", errors)
        self.assertIn("Paused for memory", errors)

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

    def test_ending_a_check_ends_the_check_inside_it(self):
        for end in ("terminate", "kill"):
            name = f"nested-check-{os.getpid()}-{end}"
            outer = subprocess.Popen([RUNNER, "--", RUNNER, "--timeout", "30s", "--", "bash", "-c", f"exec -a {name} sleep 30"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.assertTrue(self.wait_for(True, name), "fixture did not start")
            getattr(outer, end)()
            outer.wait(timeout=20)
            self.assertTrue(self.wait_for(False, name), f"the inner check survived {end} of the outer one")


if __name__ == "__main__":
    unittest.main(verbosity=2)
