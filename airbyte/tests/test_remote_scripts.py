"""Run scripts/remote/airbyte-lab-services.sh with fake docker/systemctl/abctl/aws binaries.

No root, no AWS, no Kubernetes. Run from airbyte/: python3 -m unittest discover -s tests -t .
Needs bash and timeout (Linux, macOS, or Git Bash on Windows).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "remote" / "airbyte-lab-services.sh"
# Resolve bash through PATH: on Windows a bare "bash" would start the WSL launcher.
BASH = shutil.which("bash")
SECRET_PASSWORD = "S3cr3t-Pa55word-should-never-print"
SECRET_CLIENT = "client-secret-value-should-never-print"

FAKES = {
    "docker": """\
        #!/usr/bin/env bash
        echo "docker $*" >> "$FAKE_LOG"
        case "$1" in
          inspect)
            if [ -f "$FAKE_DIR/node_exists" ]; then
              if [ -f "$FAKE_DIR/node_running" ]; then echo true; else echo false; fi
            else exit 1; fi ;;
          start) touch "$FAKE_DIR/node_running" ;;
          stop|kill) rm -f "$FAKE_DIR/node_running" ;;
          exec)
            if [ -f "$FAKE_DIR/sync_running" ]; then
              echo "pod/replication-job-12-attempt-0"
              n=$(cat "$FAKE_DIR/sync_polls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_DIR/sync_polls"
              if [ "$n" -ge 2 ] && [ -f "$FAKE_DIR/sync_finishes" ]; then rm -f "$FAKE_DIR/sync_running"; fi
            fi
            echo "pod/airbyte-abctl-server-abc" ;;
        esac
        exit 0
        """,
    "systemctl": """\
        #!/usr/bin/env bash
        echo "systemctl $*" >> "$FAKE_LOG"
        case "$1" in
          cat) [ -f "$FAKE_DIR/installed_unit" ] ;;
          is-active)
            if [ -f "$FAKE_DIR/active" ]; then [ "$2" = "--quiet" ] || echo active; exit 0; fi
            [ "$2" = "--quiet" ] || echo inactive; exit 3 ;;
          start)
            if [ -f "$FAKE_DIR/hang_start" ]; then sleep 5; exit 1; fi
            touch "$FAKE_DIR/active" "$FAKE_DIR/node_exists" "$FAKE_DIR/node_running" ;;
          stop)
            if [ -f "$FAKE_DIR/hang_stop" ]; then sleep 5; exit 1; fi
            rm -f "$FAKE_DIR/active" "$FAKE_DIR/node_running" ;;
          *) exit 0 ;;
        esac
        """,
    "curl": """\
        #!/usr/bin/env bash
        echo "curl $*" >> "$FAKE_LOG"
        url=""; data=""
        while [ $# -gt 0 ]; do
          case "$1" in --data) data=$2; shift ;; http*) url=$1 ;; esac
          shift
        done
        case "$url" in
          */instance_configuration/setup)
            [ ! -f "$FAKE_DIR/setup_fails" ] || exit 22
            printf '%s' "$data" > "$FAKE_DIR/setup_body"
            printf '%s' "$data" | sed 's/.*"email":"\\([^"]*\\)".*/\\1/' > "$FAKE_DIR/org_email"
            exit 0 ;;
          */instance_configuration)
            if [ -f "$FAKE_DIR/org_email" ]; then
              printf '{"initialSetupComplete": true, "defaultOrganizationEmail": "%s"}' "$(cat "$FAKE_DIR/org_email")"
            else echo '{"initialSetupComplete": false}'; fi
            exit 0 ;;
        esac
        [ -f "$FAKE_DIR/healthy" ] || [ -f "$FAKE_DIR/healthy_when_running" -a -f "$FAKE_DIR/node_running" ]
        """,
    "shutdown": """\
        #!/usr/bin/env bash
        echo "shutdown $*" >> "$FAKE_LOG"
        """,
    "journalctl": """\
        #!/usr/bin/env bash
        echo "journalctl $*" >> "$FAKE_LOG"
        """,
    "mountpoint": """\
        #!/usr/bin/env bash
        [ -f "$FAKE_DIR/mounted" ]
        """,
    "abctl": """\
        #!/usr/bin/env bash
        echo "abctl $* HOME=$HOME TMPDIR=${TMPDIR:-}" >> "$FAKE_LOG"
        case "$1 $2" in
          "version "*) echo "version: v0.30.4" ;;
          "local install")
            if [ -f "$FAKE_DIR/install_fails" ]; then echo "boom"; exit 1; fi
            touch "$FAKE_DIR/node_exists" "$FAKE_DIR/node_running" ;;
          "local credentials")
            printf '  \\033[32mINFO\\033[0m    Retrieving your credentials\\n'
            echo "    Email: $(cat "$FAKE_DIR/org_email" 2>/dev/null || echo '[not set]')"
            echo "    Password: $FAKE_PASSWORD"
            echo "    Client-Id: 1111-2222"
            echo "    Client-Secret: $FAKE_CLIENT_SECRET" ;;
        esac
        """,
    "aws": """\
        #!/usr/bin/env bash
        name=""; value=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --name) name=$2; shift ;;
            --value) value=$2; shift ;;
          esac
          shift
        done
        file=${value#file://}
        echo "aws put $name" >> "$FAKE_LOG"
        cp "$file" "$FAKE_DIR/param_$(basename "$name")"
        """,
}


@unittest.skipUnless(BASH and shutil.which("timeout"), "bash and timeout are required")
class ServicesTestCase(unittest.TestCase):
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
        (self.data / "state").mkdir(parents=True)
        values = self.data / "values.yaml"
        values.write_bytes(b"global:\n  edition: community\n")
        self.env_file = self.tmp / "airbyte.env"
        self.write_env()

    def write_env(self, **overrides):
        values = {
            "DATA_MOUNT": self.data.as_posix(),
            "ABCTL_HOME": (self.data / "abctl-home").as_posix(),
            "CHART_VERSION": "2.1.1",
            "PORT": "8000",
            "LOW_RESOURCE_MODE": "false",
            "VALUES_FILE": (self.data / "values.yaml").as_posix(),
            "SYNC_DRAIN_SECONDS": "3",
            "STOP_TIMEOUT": "30",
            "CREDENTIALS_PREFIX": "/airbyte-lab/airbyte-lab/credentials",
            "REGION": "ap-northeast-1",
        }
        values.update(overrides)
        self.env_file.write_bytes(("# test\n" + "".join(f"{k}={v}\n" for k, v in values.items())).encode())

    def flag(self, *names):
        for name in names:
            (self.state / name).write_bytes(b"")

    def has(self, name):
        return (self.state / name).exists()

    def calls(self):
        return self.log.read_text().splitlines()

    def run_script(self, *args) -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env.update(
            FAKE_LOG=self.log.as_posix(),
            FAKE_DIR=self.state.as_posix(),
            FAKE_PASSWORD=SECRET_PASSWORD,
            FAKE_CLIENT_SECRET=SECRET_CLIENT,
            AIRBYTE_LAB_ENV=self.env_file.as_posix(),
            SYSTEMCTL_BIN=(self.bin / "systemctl").as_posix(),
            DOCKER_BIN=(self.bin / "docker").as_posix(),
            CURL_BIN=(self.bin / "curl").as_posix(),
            SHUTDOWN_BIN=(self.bin / "shutdown").as_posix(),
            JOURNALCTL_BIN=(self.bin / "journalctl").as_posix(),
            ABCTL_BIN=(self.bin / "abctl").as_posix(),
            AWS_BIN=(self.bin / "aws").as_posix(),
            MOUNTPOINT_BIN=(self.bin / "mountpoint").as_posix(),
            AIRBYTE_LAB_POLL_INTERVAL="1",
            AIRBYTE_LAB_RUN_DIR=(self.tmp / "run").as_posix(),
            AIRBYTE_LAB_UP_HEALTH_WAIT="3",
            AIRBYTE_LAB_START_HEALTH_WAIT="3",
        )
        return subprocess.run(
            [BASH, SCRIPT.as_posix(), *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=env,
            timeout=120,
            check=False,
        )

    def assert_no_secret(self, proc):
        text = proc.stdout + proc.stderr + self.log.read_text()
        self.assertNotIn(SECRET_PASSWORD, text)
        self.assertNotIn(SECRET_CLIENT, text)


class UpTests(ServicesTestCase):
    def test_first_up_installs_with_pinned_chart_and_stores_credentials(self):
        self.flag("mounted", "healthy_when_running")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        install = [c for c in self.calls() if c.startswith("abctl local install")]
        self.assertEqual(len(install), 1)
        for flag in ("--chart-version 2.1.1", "--port 8000", "--insecure-cookies", "--no-browser", "--values"):
            self.assertIn(flag, install[0])
        self.assertNotIn("--low-resource-mode", install[0])
        self.assertIn(f"HOME={(self.data / 'abctl-home').as_posix()}", install[0])
        self.assertTrue((self.data / "state" / "installed").exists())
        self.assertEqual((self.state / "param_password").read_text(), SECRET_PASSWORD)
        self.assertEqual((self.state / "param_client-secret").read_text(), SECRET_CLIENT)
        self.assertEqual((self.state / "param_client-id").read_text(), "1111-2222")
        self.assertFalse((self.state / "param_email").exists(), "'[not set]' must not be stored")
        self.assertFalse(any(p.exists() for p in (self.tmp / "run").glob("*")), "temporary secret files must be removed")
        self.assert_no_secret(proc)

    def test_second_up_reuses_installation_and_only_starts_the_node(self):
        self.flag("mounted", "healthy_when_running")
        self.assertEqual(self.run_script("up").returncode, 0)
        (self.state / "node_running").unlink()
        self.log.write_bytes(b"")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("docker start airbyte-abctl-control-plane", self.calls())
        self.assertFalse(any(c.startswith("abctl local install") for c in self.calls()))
        self.assertFalse(any(c.startswith("aws put") for c in self.calls()), "unchanged credentials are not rewritten")

    def test_changed_values_trigger_reinstall(self):
        self.flag("mounted", "healthy_when_running")
        self.assertEqual(self.run_script("up").returncode, 0)
        (self.data / "values.yaml").write_bytes(b"global:\n  edition: community\nworker:\n  maxSyncWorkers: '3'\n")
        self.log.write_bytes(b"")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertEqual(len([c for c in self.calls() if c.startswith("abctl local install")]), 1)

    def test_low_resource_mode_flag(self):
        self.flag("mounted", "healthy_when_running")
        self.write_env(LOW_RESOURCE_MODE="true")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertIn("--low-resource-mode", [c for c in self.calls() if c.startswith("abctl local install")][0])

    def test_install_stages_images_on_data_volume(self):
        self.flag("mounted", "healthy_when_running")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        install = [c for c in self.calls() if c.startswith("abctl local install")][0]
        self.assertIn(f"TMPDIR={self.data.as_posix()}/tmp", install)
        self.assertEqual((self.data / "tmp").stat().st_mode & 0o777, 0o700)

    def test_ingress_host_flag_and_reinstall_on_change(self):
        self.flag("mounted", "healthy_when_running")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertNotIn("--host", [c for c in self.calls() if c.startswith("abctl local install")][0])
        self.write_env(INGRESS_HOST="ip-10-42-1-20.ap-northeast-1.compute.internal")
        self.log.write_bytes(b"")
        self.assertEqual(self.run_script("up").returncode, 0)
        install = [c for c in self.calls() if c.startswith("abctl local install")]
        self.assertEqual(len(install), 1, "changing the host must re-run abctl install")
        self.assertIn("--host ip-10-42-1-20.ap-northeast-1.compute.internal", install[0])

    def test_refuses_without_mounted_data_volume(self):
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 3)
        self.assertIn("not mounted", proc.stderr)
        self.assertFalse(any(c.startswith("abctl") and "install" in c for c in self.calls()))

    def test_install_failure_is_reported(self):
        self.flag("mounted", "install_fails")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 1)
        self.assertFalse((self.data / "state" / "installed").exists())

    def test_incomplete_config_exits_3(self):
        self.flag("mounted")
        self.write_env(CHART_VERSION="")
        self.assertEqual(self.run_script("up").returncode, 3)

    def test_config_values_are_not_executed(self):
        self.flag("mounted", "healthy_when_running")
        marker = self.tmp / "pwned"
        self.write_env(CHART_VERSION=f"$(touch {marker.as_posix()})")
        self.run_script("up")
        self.assertFalse(marker.exists())


class AdminSetupTests(ServicesTestCase):
    def setup_calls(self):
        return [c for c in self.calls() if c.startswith("curl") and c.endswith("/instance_configuration/setup")]

    def test_first_up_completes_setup_and_stores_email_in_ssm(self):
        self.flag("mounted", "healthy_when_running")
        self.write_env(ADMIN_EMAIL="admin@example.com")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(
            json.loads((self.state / "setup_body").read_text()),
            {
                "email": "admin@example.com",
                "anonymousDataCollection": True,
                "initialSetupComplete": True,
                "displaySetupWizard": False,
            },
        )
        self.assertEqual((self.state / "param_email").read_text(), "admin@example.com")
        self.assert_no_secret(proc)

    def test_setup_is_not_repeated(self):
        self.flag("mounted", "healthy_when_running")
        self.write_env(ADMIN_EMAIL="admin@example.com")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.log.write_bytes(b"")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertEqual(self.setup_calls(), [])

    def test_changed_email_is_applied_without_reinstall(self):
        self.flag("mounted", "healthy_when_running")
        self.write_env(ADMIN_EMAIL="admin@example.com")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.write_env(ADMIN_EMAIL="new.admin@example.com")
        self.log.write_bytes(b"")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertEqual((self.state / "param_email").read_text(), "new.admin@example.com")
        self.assertFalse(any(c.startswith("abctl local install") for c in self.calls()))

    def test_without_admin_email_setup_is_left_to_the_ui(self):
        self.flag("mounted", "healthy_when_running")
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertEqual(self.setup_calls(), [])

    def test_failed_setup_warns_and_still_stores_credentials(self):
        self.flag("mounted", "healthy_when_running", "setup_fails")
        self.write_env(ADMIN_EMAIL="admin@example.com")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("WARNING: could not set the admin email", proc.stdout)
        self.assertEqual((self.state / "param_password").read_text(), SECRET_PASSWORD)
        self.assertNotEqual(self.run_script("setup-admin").returncode, 0)

    def test_setup_admin_action(self):
        self.flag("mounted", "healthy", "node_exists", "node_running")
        self.assertEqual(self.run_script("setup-admin").returncode, 3)
        self.write_env(ADMIN_EMAIL="admin@example.com")
        self.assertEqual(self.run_script("setup-admin").returncode, 0)
        self.assertEqual((self.state / "param_email").read_text(), "admin@example.com")

    def test_unsafe_email_is_never_sent(self):
        self.flag("mounted", "healthy_when_running")
        self.write_env(ADMIN_EMAIL='a"b@example.com')
        self.assertEqual(self.run_script("up").returncode, 0)
        self.assertEqual(self.setup_calls(), [])


class StartStopTests(ServicesTestCase):
    def test_start_cancels_guard_starts_unit_and_checks_health(self):
        self.flag("mounted", "installed_unit", "healthy_when_running")
        proc = self.run_script("start", "--timeout", "30")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = self.calls()
        self.assertLess(calls.index("shutdown -c"), calls.index("systemctl start airbyte-lab.service"))

    def test_start_not_installed_exits_3(self):
        self.assertEqual(self.run_script("start", "--timeout", "5").returncode, 3)

    def test_start_unit_timeout_exits_4(self):
        self.flag("installed_unit", "hang_start")
        self.assertEqual(self.run_script("start", "--timeout", "1").returncode, 4)

    def test_start_without_health_exits_4(self):
        self.flag("installed_unit", "active")
        proc = self.run_script("start", "--timeout", "5")
        self.assertEqual(proc.returncode, 4)

    def test_stop_graceful_and_idempotent(self):
        self.flag("installed_unit", "active", "node_exists", "node_running")
        proc = self.run_script("stop", "--timeout", "20")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("systemctl stop airbyte-lab.service", self.calls())
        self.assertFalse(any(c.startswith("docker kill") for c in self.calls()))
        proc = self.run_script("stop")
        self.assertIn("already stopped", proc.stdout)

    def test_stop_timeout_falls_back_to_docker_kill(self):
        self.flag("installed_unit", "active", "node_exists", "node_running", "hang_stop")
        proc = self.run_script("stop", "--timeout", "1")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("docker kill airbyte-abctl-control-plane", self.calls())

    def test_down_waits_for_running_sync_then_stops_node(self):
        self.flag("node_exists", "node_running", "sync_running", "sync_finishes")
        proc = self.run_script("down")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("waiting for 1 running sync pod(s)", proc.stdout)
        self.assertIn("docker stop -t 30 airbyte-abctl-control-plane", self.calls())

    def test_down_drain_is_bounded(self):
        self.flag("node_exists", "node_running", "sync_running")
        proc = self.run_script("down")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("docker stop -t 30 airbyte-abctl-control-plane", self.calls())

    def test_down_when_node_not_running(self):
        proc = self.run_script("down")
        self.assertEqual(proc.returncode, 0)
        self.assertFalse(any(c.startswith("docker stop") for c in self.calls()))


class MiscTests(ServicesTestCase):
    def test_health(self):
        self.assertEqual(self.run_script("health").returncode, 1)
        self.flag("healthy")
        self.assertEqual(self.run_script("health").stdout.strip(), "OK")

    def test_status_does_not_print_secrets(self):
        self.flag("mounted", "healthy", "node_exists", "node_running")
        proc = self.run_script("status")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("kind node: airbyte-abctl-control-plane running=true", proc.stdout)
        self.assert_no_secret(proc)

    def test_usage_errors(self):
        for args in ((), ("bogus",), ("start", "--timeout"), ("start", "--timeout", "x"), ("stop", "--timeout", "0")):
            self.assertEqual(self.run_script(*args).returncode, 2, args)

    def test_script_hygiene(self):
        raw = SCRIPT.read_bytes()
        self.assertNotIn(b"\r\n", raw)
        self.assertTrue(raw.startswith(b"#!/usr/bin/env bash\n"))
        proc = subprocess.run([BASH, "-n", SCRIPT.as_posix()], capture_output=True, text=True, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == "__main__":
    unittest.main()
