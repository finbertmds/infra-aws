"""Run scripts/remote/*.sh with fake docker/systemctl/curl binaries (no root, no AWS).

Run from dremio/: python3 -m unittest discover -s tests -t .
Needs bash and timeout (Linux, macOS, or Git Bash on Windows).
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

REMOTE = Path(__file__).resolve().parents[1] / "scripts" / "remote"
RUN_SCRIPT = REMOTE / "dremio-lab-run.sh"
SERVICES_SCRIPT = REMOTE / "dremio-lab-services.sh"
IMAGE = "dremio/dremio-oss:26.0.5@sha256:" + "b" * 64
# Resolve bash through PATH: on Windows a bare "bash" in subprocess would start
# the WSL launcher from System32 instead of Git Bash.
BASH = shutil.which("bash")

# Every fake appends its argv to $FAKE_LOG and reads its behaviour from files in $FAKE_DIR.
FAKES = {
    "docker": """\
        #!/usr/bin/env bash
        echo "docker $*" >> "$FAKE_LOG"
        case "$1" in
          inspect) if [ -f "$FAKE_DIR/running" ]; then echo true; else echo false; fi ;;
          image) [ -f "$FAKE_DIR/image_present" ] ;;
          kill) rm -f "$FAKE_DIR/running" ;;
          *) exit 0 ;;
        esac
        """,
    "systemctl": """\
        #!/usr/bin/env bash
        echo "systemctl $*" >> "$FAKE_LOG"
        case "$1" in
          cat) [ -f "$FAKE_DIR/installed" ] ;;
          is-active)
            if [ -f "$FAKE_DIR/active" ]; then [ "$2" = "--quiet" ] || echo active; exit 0; fi
            [ "$2" = "--quiet" ] || echo inactive; exit 3 ;;
          is-failed) [ -f "$FAKE_DIR/failed" ] ;;
          start) touch "$FAKE_DIR/active" "$FAKE_DIR/running" ;;
          stop)
            if [ -f "$FAKE_DIR/hang_stop" ]; then sleep 5; exit 1; fi
            rm -f "$FAKE_DIR/active" "$FAKE_DIR/running" ;;
          *) exit 0 ;;
        esac
        """,
    "curl": """\
        #!/usr/bin/env bash
        echo "curl $*" >> "$FAKE_LOG"
        [ -f "$FAKE_DIR/healthy" ] || [ -f "$FAKE_DIR/healthy_after_start" -a -f "$FAKE_DIR/active" ]
        """,
    "shutdown": """\
        #!/usr/bin/env bash
        echo "shutdown $*" >> "$FAKE_LOG"
        [ -f "$FAKE_DIR/guard_pending" ] && rm -f "$FAKE_DIR/guard_pending"
        """,
    "journalctl": """\
        #!/usr/bin/env bash
        echo "journalctl $*" >> "$FAKE_LOG"
        echo "fake journal line"
        """,
    "df": """\
        #!/usr/bin/env bash
        echo "Filesystem Size Used Avail Use% Mounted"
        echo "/dev/nvme1n1 100G 5G 95G 5% /dremio-data"
        """,
    "mountpoint": """\
        #!/usr/bin/env bash
        echo "mountpoint $*" >> "$FAKE_LOG"
        [ -f "$FAKE_DIR/mounted" ]
        """,
}


def meminfo(total_mib: int) -> str:
    return f"MemTotal:       {total_mib * 1024} kB\nMemFree:        1000 kB\n"


@unittest.skipUnless(shutil.which("bash") and shutil.which("timeout"), "bash and timeout are required")
class RemoteScriptTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.state = self.tmp / "state"
        self.state.mkdir()
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name, body in FAKES.items():
            path = self.bin / name
            path.write_bytes(textwrap.dedent(body).encode())
            path.chmod(0o755)
        self.log = self.tmp / "calls.log"
        self.log.write_bytes(b"")
        self.data = self.tmp / "data"
        self.data.mkdir()

    def flag(self, *names):
        for name in names:
            (self.state / name).write_bytes(b"")

    def has(self, name):
        return (self.state / name).exists()

    def calls(self):
        return self.log.read_text().splitlines()

    def env(self, **extra):
        env = dict(os.environ)
        env.update(
            FAKE_LOG=self.log.as_posix(),
            FAKE_DIR=self.state.as_posix(),
            DOCKER_BIN=(self.bin / "docker").as_posix(),
            SYSTEMCTL_BIN=(self.bin / "systemctl").as_posix(),
            CURL_BIN=(self.bin / "curl").as_posix(),
            SHUTDOWN_BIN=(self.bin / "shutdown").as_posix(),
            JOURNALCTL_BIN=(self.bin / "journalctl").as_posix(),
            MOUNTPOINT_BIN=(self.bin / "mountpoint").as_posix(),
            DF_BIN=(self.bin / "df").as_posix(),
            DREMIO_LAB_POLL_INTERVAL="1",
            DREMIO_LAB_DATA_MOUNT=self.data.as_posix(),
        )
        env.update(extra)
        return env

    def bash(self, script: Path, *args, **extra) -> subprocess.CompletedProcess:
        return subprocess.run(
            [BASH, script.as_posix(), *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=self.env(**extra),
            timeout=60,
            check=False,
        )


class RunScriptTests(RemoteScriptTestCase):
    def write_env(self, heap="", direct="", image=IMAGE, mount=None):
        env_file = self.tmp / "dremio.env"
        env_file.write_bytes(
            (
                "# comment\n"
                f"DREMIO_IMAGE={image}\n"
                f"DATA_MOUNT={(mount or self.data).as_posix() if not isinstance(mount, str) else mount}\n"
                f"HEAP_MB={heap}\nDIRECT_MB={direct}\nSTOP_TIMEOUT=120\nCONTAINER_NAME=dremio\n"
            ).encode()
        )
        return env_file

    def run_print(self, total_mib, **env_kwargs):
        env_file = self.write_env(**env_kwargs)
        mem = self.tmp / "meminfo"
        mem.write_bytes(meminfo(total_mib).encode())
        return self.bash(RUN_SCRIPT, "--print", DREMIO_LAB_ENV=env_file.as_posix(), DREMIO_LAB_MEMINFO=mem.as_posix())

    def plan(self, proc):
        lines = proc.stdout.splitlines()
        values = dict(line.split("=", 1) for line in lines[:2])
        return int(values["HEAP_MB"]), int(values["DIRECT_MB"]), lines[2:]

    def test_auto_memory_64gib(self):
        self.flag("mounted")
        proc = self.run_print(63 * 1024)  # r6i.2xlarge reports ~63 GiB MemTotal
        self.assertEqual(proc.returncode, 0, proc.stderr)
        heap, direct, args = self.plan(proc)
        total = 63 * 1024
        self.assertEqual(heap, (total - total // 8) // 4)
        self.assertEqual(heap + direct, total - total // 8)
        self.assertLessEqual(heap, 16384)
        self.assertIn("--network", args)
        self.assertEqual(args[args.index("--network") + 1], "host")
        self.assertEqual(args[-1], IMAGE)
        self.assertIn(f"{self.data.as_posix()}/dremio:/opt/dremio/data", args)
        self.assertIn("DREMIO_JAVA_SERVER_EXTRA_OPTS=-Dpaths.dist=file:///opt/dremio/data/dist", args)
        self.assertIn("999:999", args)

    def test_auto_memory_caps_heap_at_16gib(self):
        self.flag("mounted")
        heap, direct, _ = self.plan(self.run_print(256 * 1024))
        self.assertEqual(heap, 16384)
        self.assertEqual(direct, 256 * 1024 - 256 * 1024 // 8 - 16384)

    def test_host_network_container_can_resolve_its_hostname(self):
        self.flag("mounted")
        proc = self.run_print(15 * 1024)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        _, _, args = self.plan(proc)
        hostname = subprocess.check_output(["hostname"], text=True).strip()
        self.assertEqual(args[args.index("--hostname") + 1], hostname)
        self.assertEqual(args[args.index("--add-host") + 1], f"{hostname}:127.0.0.1")

    def test_auto_memory_16gib_reserves_2gib(self):
        self.flag("mounted")
        heap, direct, _ = self.plan(self.run_print(15 * 1024))
        self.assertEqual(heap + direct, 15 * 1024 - 2048)
        self.assertGreaterEqual(heap, 2048)

    def test_too_small_instance_is_refused(self):
        self.flag("mounted")
        proc = self.run_print(7 * 1024)  # the PoC's 8 GB machine
        self.assertEqual(proc.returncode, 3)
        self.assertIn("at least 16 GiB", proc.stderr)

    def test_fixed_memory(self):
        self.flag("mounted")
        heap, direct, _ = self.plan(self.run_print(63 * 1024, heap="8192", direct="40000"))
        self.assertEqual((heap, direct), (8192, 40000))

    def test_fixed_memory_must_leave_room_for_os(self):
        self.flag("mounted")
        proc = self.run_print(31 * 1024, heap="16384", direct="16384")
        self.assertEqual(proc.returncode, 3)

    def test_half_fixed_memory_is_refused(self):
        self.flag("mounted")
        self.assertEqual(self.run_print(63 * 1024, heap="8192").returncode, 3)

    def test_refuses_to_start_without_mounted_data_volume(self):
        proc = self.run_print(63 * 1024)
        self.assertEqual(proc.returncode, 3)
        self.assertIn("not a mounted volume", proc.stderr)
        self.assertFalse(any(c.startswith("docker run") for c in self.calls()))

    def test_missing_config_is_a_precondition_error(self):
        proc = self.bash(RUN_SCRIPT, "--print", DREMIO_LAB_ENV=(self.tmp / "missing.env").as_posix())
        self.assertEqual(proc.returncode, 3)

    def test_config_values_are_not_executed(self):
        self.flag("mounted")
        marker = self.tmp / "pwned"
        env_file = self.write_env(image=f"$(touch {marker.as_posix()})")
        mem = self.tmp / "meminfo"
        mem.write_bytes(meminfo(63 * 1024).encode())
        self.bash(RUN_SCRIPT, "--print", DREMIO_LAB_ENV=env_file.as_posix(), DREMIO_LAB_MEMINFO=mem.as_posix())
        self.assertFalse(marker.exists())

    def test_usage(self):
        self.assertEqual(self.bash(RUN_SCRIPT, "--bogus").returncode, 2)


class ServicesScriptTests(RemoteScriptTestCase):
    def test_start_cancels_guard_starts_unit_and_waits_for_health(self):
        self.flag("installed", "healthy_after_start", "guard_pending")
        proc = self.bash(SERVICES_SCRIPT, "start", "--timeout", "10")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = self.calls()
        self.assertIn("shutdown -c", calls)
        self.assertIn("systemctl start dremio.service", calls)
        self.assertLess(calls.index("shutdown -c"), calls.index("systemctl start dremio.service"))
        self.assertIn("Web UI is up", proc.stdout)

    def test_start_when_already_active_does_not_restart(self):
        self.flag("installed", "active", "running", "healthy")
        self.assertEqual(self.bash(SERVICES_SCRIPT, "start").returncode, 0)
        self.assertNotIn("systemctl start dremio.service", self.calls())

    def test_start_not_installed_exits_3(self):
        proc = self.bash(SERVICES_SCRIPT, "start", "--timeout", "5")
        self.assertEqual(proc.returncode, 3)

    def test_start_health_timeout_exits_4(self):
        self.flag("installed")
        proc = self.bash(SERVICES_SCRIPT, "start", "--timeout", "2")
        self.assertEqual(proc.returncode, 4)
        self.assertIn("journalctl -u dremio.service -n 50 --no-pager", self.calls())

    def test_start_failed_unit_exits_1(self):
        self.flag("installed", "failed")
        self.assertEqual(self.bash(SERVICES_SCRIPT, "start", "--timeout", "10").returncode, 1)

    def test_stop_graceful(self):
        self.flag("installed", "active", "running")
        proc = self.bash(SERVICES_SCRIPT, "stop", "--timeout", "10")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("systemctl stop dremio.service", self.calls())
        self.assertFalse(any(c.startswith("docker kill") for c in self.calls()))

    def test_stop_timeout_falls_back_to_docker_kill(self):
        self.flag("installed", "active", "running", "hang_stop")
        proc = self.bash(SERVICES_SCRIPT, "stop", "--timeout", "1")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("docker kill dremio", self.calls())
        self.assertFalse(self.has("running"))

    def test_stop_is_idempotent(self):
        self.flag("installed")
        proc = self.bash(SERVICES_SCRIPT, "stop")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("already stopped", proc.stdout)
        self.assertNotIn("systemctl stop dremio.service", self.calls())

    def test_health(self):
        self.assertEqual(self.bash(SERVICES_SCRIPT, "health").returncode, 1)
        self.flag("healthy")
        proc = self.bash(SERVICES_SCRIPT, "health")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(proc.stdout.strip(), "OK")

    def test_status_reports_unit_container_health(self):
        self.flag("installed", "active", "running", "healthy")
        proc = self.bash(SERVICES_SCRIPT, "status")
        self.assertEqual(proc.returncode, 0)
        for needle in ("unit: dremio.service active", "container: dremio running", "health: OK", "used 5G of 100G"):
            self.assertIn(needle, proc.stdout)

    def test_usage_errors(self):
        for args in ((), ("bogus",), ("start", "--timeout"), ("start", "--timeout", "x"), ("stop", "--timeout", "0")):
            self.assertEqual(self.bash(SERVICES_SCRIPT, *args).returncode, 2, args)


class ScriptHygieneTests(unittest.TestCase):
    def test_scripts_have_lf_line_endings_and_shebang(self):
        for script in (RUN_SCRIPT, SERVICES_SCRIPT):
            raw = script.read_bytes()
            self.assertNotIn(b"\r\n", raw, script.name)
            self.assertTrue(raw.startswith(b"#!/usr/bin/env bash\n"), script.name)

    @unittest.skipUnless(shutil.which("bash"), "bash is required")
    def test_bash_syntax(self):
        for script in (RUN_SCRIPT, SERVICES_SCRIPT):
            proc = subprocess.run([BASH, "-n", script.as_posix()], capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == "__main__":
    unittest.main()
