"""Run scripts/remote/airflow-lab-services.sh with fake docker/systemctl/aws binaries,
and statically validate the Compose file.

No root, no AWS, no Docker. Run from airflow/: python3 -m unittest discover -s tests -t .
Needs bash and timeout (Linux, macOS, or Git Bash on Windows).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

import yaml  # PyYAML, used only for the static Compose checks

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "remote" / "airflow-lab-services.sh"
COMPOSE = ROOT / "scripts" / "remote" / "docker-compose.yaml"
BASH = shutil.which("bash")
SECRET = "generated-secret-value-never-printed"

HEALTHY = json.dumps({"metadatabase": {"status": "healthy"}, "scheduler": {"status": "healthy"}, "triggerer": {"status": "healthy"}})
UNHEALTHY = json.dumps({"metadatabase": {"status": "healthy"}, "scheduler": {"status": "unhealthy"}})

FAKES = {
    "docker": """\
        #!/usr/bin/env bash
        echo "docker $*" >> "$FAKE_LOG"
        if [ "$1" = compose ]; then
          shift
          while [ "$1" = --project-directory ] || [ "$1" = -f ] || [ "$1" = --env-file ]; do shift 2; done
          case "$1" in
            up) touch "$FAKE_DIR/up" ;;
            run) [ -f "$FAKE_DIR/init_fails" ] && exit 1; touch "$FAKE_DIR/migrated" ;;
            ps) [ -f "$FAKE_DIR/up" ] && echo "c1" ;;
            stop) if [ -f "$FAKE_DIR/hang_stop" ]; then sleep 5; fi; [ "$2" = "-t" ] && echo "$4" >> "$FAKE_DIR/stop_order"; case " $* " in *" postgres "*) rm -f "$FAKE_DIR/up" ;; esac ;;
            kill) rm -f "$FAKE_DIR/up" ;;
          esac
          exit 0
        fi
        case "$1" in
          image) [ -f "$FAKE_DIR/image_present" ] ;;
          build) [ -f "$FAKE_DIR/build_fails" ] && exit 1; touch "$FAKE_DIR/image_present" ;;
        esac
        """,
    "systemctl": """\
        #!/usr/bin/env bash
        echo "systemctl $*" >> "$FAKE_LOG"
        case "$1" in
          cat) [ -f "$FAKE_DIR/installed_unit" ] ;;
          is-active)
            if [ -f "$FAKE_DIR/active" ]; then [ "$2" = "--quiet" ] || echo active; exit 0; fi
            [ "$2" = "--quiet" ] || echo inactive; exit 3 ;;
          start) touch "$FAKE_DIR/active" "$FAKE_DIR/up" ;;
          stop) if [ -f "$FAKE_DIR/hang_stop" ]; then sleep 5; exit 1; fi; rm -f "$FAKE_DIR/active" "$FAKE_DIR/up" ;;
          *) exit 0 ;;
        esac
        """,
    "curl": """\
        #!/usr/bin/env bash
        echo "curl $*" >> "$FAKE_LOG"
        if [ -f "$FAKE_DIR/health.json" ] && { [ -f "$FAKE_DIR/up" ] || [ -f "$FAKE_DIR/always_up" ]; }; then cat "$FAKE_DIR/health.json"; else exit 7; fi
        """,
    "shutdown": "#!/usr/bin/env bash\necho \"shutdown $*\" >> \"$FAKE_LOG\"\n",
    "journalctl": "#!/usr/bin/env bash\necho \"journalctl $*\" >> \"$FAKE_LOG\"\n",
    "mountpoint": "#!/usr/bin/env bash\n[ -f \"$FAKE_DIR/mounted\" ]\n",
    "chown": "#!/usr/bin/env bash\necho \"chown $*\" >> \"$FAKE_LOG\"\n",
    "openssl": """\
        #!/usr/bin/env bash
        echo "openssl $*" >> "$FAKE_LOG"
        printf '%s\\n' "$FAKE_SECRET"
        """,
    "aws": """\
        #!/usr/bin/env bash
        args="$*"
        name=""; value=""; op="$1 $2"
        while [ $# -gt 0 ]; do
          case "$1" in --name | --role-arn) name=$2; shift ;; --value) value=$2; shift ;; esac
          shift
        done
        echo "aws $op $name" >> "$FAKE_LOG"
        key=$(echo "$name" | tr '/' '_')
        case "$op" in
          "sts assume-role") [ -f "$FAKE_DIR/assume_fails" ] && exit 254; printf 'AKID\\tsecret-key\\tsession-token\\n' ;;
          "ssm get-parameter") case "$name" in /other-account/*) [ "$AWS_SESSION_TOKEN" = session-token ] || exit 254 ;; esac; [ -f "$FAKE_DIR/ssm$key" ] && cat "$FAKE_DIR/ssm$key" || exit 254 ;;
          "ssm put-parameter") cp "${value#file://}" "$FAKE_DIR/ssm$key" ;;
          "s3 sync") [ -f "$FAKE_DIR/sync_fails" ] && exit 1; echo "$args" >> "$FAKE_DIR/s3sync" ;;
        esac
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
        self.compose_dir = self.data / "compose"
        self.compose_dir.mkdir(parents=True)
        shutil.copy(COMPOSE, self.compose_dir / "docker-compose.yaml")
        self.write_env()

    def write_env(self, **overrides):
        values = {
            "AIRFLOW_LAB_DATA": self.data.as_posix(),
            "AIRFLOW_LAB_IMAGE": "airflow-lab:3.2.2-0123456789ab",
            "AIRFLOW_LAB_BASE_IMAGE": "apache/airflow:3.2.2-python3.12@sha256:" + "b" * 64,
            "AIRFLOW_LAB_VERSION": "3.2.2",
            "AIRFLOW_LAB_CONSTRAINTS_URL": "https://raw.githubusercontent.com/apache/airflow/constraints-3.2.2/constraints-3.12.txt",
            "AIRFLOW_LAB_REGION": "ap-northeast-1",
            "AIRFLOW_LAB_SECRETS_PREFIX": "/airflow-lab/airflow-lab/secrets",
            "AIRFLOW_LAB_DAGS_BUCKET": "airflow-lab-dags-123456789012-ap-northeast-1",
            "AIRFLOW_LAB_AIRBYTE_API_URL": "",
            "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX": "",
            "AIRFLOW_LAB_STOP_TIMEOUT": "7",
            "AIRFLOW_LAB_TASK_DRAIN": "11",
        }
        values.update(overrides)
        (self.compose_dir / ".env").write_bytes(("# test\n" + "".join(f"{k}={v}\n" for k, v in values.items())).encode())

    def flag(self, *names):
        for name in names:
            (self.state / name).write_bytes(b"")

    def set_health(self, body):
        (self.state / "health.json").write_bytes(body.encode())

    def ssm_value(self, name):
        path = self.state / ("ssm" + name.replace("/", "_"))
        return path.read_text() if path.exists() else None

    def put_ssm(self, name, value):
        (self.state / ("ssm" + name.replace("/", "_"))).write_bytes(value.encode())

    def calls(self):
        return self.log.read_text().splitlines()

    def run_script(self, *args):
        env = dict(os.environ)
        env.update(
            FAKE_LOG=self.log.as_posix(),
            FAKE_DIR=self.state.as_posix(),
            FAKE_SECRET=SECRET,
            AIRFLOW_LAB_ENV=(self.compose_dir / ".env").as_posix(),
            SYSTEMCTL_BIN=(self.bin / "systemctl").as_posix(),
            DOCKER_BIN=(self.bin / "docker").as_posix(),
            CURL_BIN=(self.bin / "curl").as_posix(),
            SHUTDOWN_BIN=(self.bin / "shutdown").as_posix(),
            JOURNALCTL_BIN=(self.bin / "journalctl").as_posix(),
            MOUNTPOINT_BIN=(self.bin / "mountpoint").as_posix(),
            CHOWN_BIN=(self.bin / "chown").as_posix(),
            OPENSSL_BIN=(self.bin / "openssl").as_posix(),
            AWS_BIN=(self.bin / "aws").as_posix(),
            PYTHON_BIN=Path(sys.executable).as_posix(),
            AIRFLOW_LAB_POLL_INTERVAL="1",
            AIRFLOW_LAB_UP_HEALTH_WAIT="3",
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


class UpTests(ServicesTestCase):
    def test_first_up_generates_secrets_builds_migrates_and_starts(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        secrets = self.data / "secrets"
        for key in ("fernet-key", "jwt-secret", "api-secret-key", "postgres-password", "admin-password"):
            self.assertTrue((secrets / key).exists(), key)
            self.assertEqual(self.ssm_value(f"/airflow-lab/airflow-lab/secrets/{key}"), (secrets / key).read_text())
        env = (secrets / "airflow.env").read_text()
        self.assertIn("AIRFLOW__CORE__FERNET_KEY=", env)
        self.assertIn("AIRFLOW__DATABASE__SQL_ALCHEMY_CONN=postgresql+psycopg2://airflow:", env)
        self.assertNotIn("AIRFLOW_CONN_AIRBYTE_DEFAULT", env)
        self.assertNotIn("AIRFLOW__API__BASE_URL", env)
        self.assertIn("POSTGRES_PASSWORD=", (secrets / "postgres.env").read_text())
        calls = self.calls()
        build = [c for c in calls if c.startswith("docker build")]
        self.assertEqual(len(build), 1)
        self.assertIn("AIRFLOW_VERSION=3.2.2", build[0])
        self.assertIn("constraints-3.2.2/constraints-3.12.txt", build[0])
        run_idx = next(i for i, c in enumerate(calls) if " run --rm airflow-init" in c)
        up_idx = next(i for i, c in enumerate(calls) if " up -d" in c)
        self.assertLess(run_idx, up_idx, "DB migration must run before the services start")
        self.assertTrue((self.data / "state" / "db-migrated-3.2.2").exists())
        self.assertTrue((self.state / "s3sync").exists())
        self.assertNotIn(SECRET, proc.stdout + proc.stderr)

    def test_second_up_keeps_secrets_and_does_not_migrate_or_rebuild_again(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.assertEqual(self.run_script("up").returncode, 0)
        before = {p.name: p.read_text() for p in (self.data / "secrets").iterdir()}
        self.log.write_bytes(b"")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        after = {p.name: p.read_text() for p in (self.data / "secrets").iterdir()}
        self.assertEqual(before, after, "secrets (Fernet key!) must never change across restarts")
        calls = self.calls()
        self.assertFalse(any(c.startswith("openssl") for c in calls))
        self.assertFalse(any(c.startswith("docker build") for c in calls))
        self.assertFalse(any(" run --rm airflow-init" in c for c in calls))

    def test_lost_local_secrets_are_restored_from_ssm_not_regenerated(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        for key in ("fernet-key", "jwt-secret", "api-secret-key", "postgres-password", "admin-password"):
            self.put_ssm(f"/airflow-lab/airflow-lab/secrets/{key}", f"restored-{key}")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual((self.data / "secrets" / "fernet-key").read_text(), "restored-fernet-key")
        self.assertFalse(any(c.startswith("openssl") for c in self.calls()))
        self.assertIn("restored from SSM", proc.stdout)

    def test_public_base_url_reaches_airflow(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.write_env(AIRFLOW_LAB_BASE_URL="https://airflow.finbert.ngo")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        env = (self.data / "secrets" / "airflow.env").read_text().splitlines()
        self.assertIn("AIRFLOW__API__BASE_URL=https://airflow.finbert.ngo", env)

    def test_airbyte_connection_from_ssm(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.write_env(
            AIRFLOW_LAB_AIRBYTE_API_URL="http://10.42.1.20:8000/api/public/v1",
            AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX="/airbyte-lab/airbyte-lab/credentials",
        )
        self.put_ssm("/airbyte-lab/airbyte-lab/credentials/client-id", "cid-123")
        self.put_ssm("/airbyte-lab/airbyte-lab/credentials/client-secret", "airbyte-client-secret")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        line = next(l for l in (self.data / "secrets" / "airflow.env").read_text().splitlines() if l.startswith("AIRFLOW_CONN_AIRBYTE_DEFAULT="))
        conn = json.loads(line.split("=", 1)[1])
        self.assertEqual(conn, {
            "conn_type": "airbyte",
            "host": "http://10.42.1.20:8000/api/public/v1",
            "login": "cid-123",
            "password": "airbyte-client-secret",
            "schema": "/api/public/v1/applications/token",
        })
        self.assertNotIn("airbyte-client-secret", proc.stdout + proc.stderr)

    def cross_account_env(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.write_env(
            AIRFLOW_LAB_AIRBYTE_API_URL="http://10.44.1.20:8000/api/public/v1",
            AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX="/other-account/credentials",
            AIRFLOW_LAB_AIRBYTE_CREDENTIALS_ROLE_ARN="arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader",
        )
        self.put_ssm("/other-account/credentials/client-id", "cid-123")
        self.put_ssm("/other-account/credentials/client-secret", "airbyte-client-secret")

    def test_airbyte_connection_through_assumed_role(self):
        self.cross_account_env()
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        env = (self.data / "secrets" / "airflow.env").read_text()
        line = next(l for l in env.splitlines() if l.startswith("AIRFLOW_CONN_AIRBYTE_DEFAULT="))
        conn = json.loads(line.split("=", 1)[1])
        self.assertEqual((conn["login"], conn["password"]), ("cid-123", "airbyte-client-secret"))
        self.assertIn("aws sts assume-role arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader", self.calls())
        for text in (env, proc.stdout, proc.stderr):
            self.assertNotIn("session-token", text)

    def test_failed_assume_role_only_warns(self):
        self.cross_account_env()
        self.flag("assume_fails")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("could not assume", proc.stderr)
        self.assertNotIn("AIRFLOW_CONN_AIRBYTE_DEFAULT", (self.data / "secrets" / "airflow.env").read_text())

    def test_airbyte_without_auth_gets_a_connection_without_credentials(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.write_env(AIRFLOW_LAB_AIRBYTE_API_URL="http://10.44.1.20:8000/api/public/v1")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        line = next(l for l in (self.data / "secrets" / "airflow.env").read_text().splitlines() if l.startswith("AIRFLOW_CONN_AIRBYTE_DEFAULT="))
        self.assertEqual(json.loads(line.split("=", 1)[1]), {"conn_type": "airbyte", "host": "http://10.44.1.20:8000/api/public/v1"})

    def test_missing_airbyte_credentials_only_warn(self):
        self.flag("mounted")
        self.set_health(HEALTHY)
        self.write_env(AIRFLOW_LAB_AIRBYTE_API_URL="http://x:8000/api/public/v1", AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX="/airbyte-lab/x/credentials")
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("airbyte_default not configured", proc.stderr)

    def test_refuses_without_mounted_volume(self):
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 3)
        self.assertFalse(any("compose" in c for c in self.calls()))

    def test_failed_migration_stops_before_compose_up(self):
        self.flag("mounted", "init_fails")
        self.set_health(HEALTHY)
        self.assertEqual(self.run_script("up").returncode, 1)
        self.assertFalse(any(" up -d" in c for c in self.calls()))
        self.assertFalse((self.data / "state" / "db-migrated-3.2.2").exists())

    def test_unhealthy_scheduler_fails_up(self):
        self.flag("mounted")
        self.set_health(UNHEALTHY)
        self.assertEqual(self.run_script("up").returncode, 1)

    def test_dag_sync_failure_keeps_local_copy(self):
        self.flag("mounted", "sync_fails")
        self.set_health(HEALTHY)
        proc = self.run_script("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("keeping the local copy", proc.stdout)

    def test_sync_dags_uses_delete_and_bucket(self):
        self.flag("mounted")
        self.assertEqual(self.run_script("sync-dags").returncode, 0)
        args = (self.state / "s3sync").read_text()
        self.assertIn("s3://airflow-lab-dags-123456789012-ap-northeast-1/dags/", args)
        self.assertIn("--delete", args)


class StartStopTests(ServicesTestCase):
    def test_down_stops_in_dependency_order_with_drain(self):
        self.flag("up")
        proc = self.run_script("down")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        stops = [c for c in self.calls() if " stop -t " in c]
        self.assertEqual(len(stops), 4)
        self.assertTrue(stops[0].endswith("stop -t 7 airflow-scheduler airflow-dag-processor airflow-triggerer"))
        self.assertTrue(stops[1].endswith("stop -t 11 airflow-worker"))
        self.assertTrue(stops[2].endswith("stop -t 7 airflow-apiserver"))
        self.assertTrue(stops[3].endswith("stop -t 7 redis postgres"))

    def test_start_cancels_guard_and_checks_health(self):
        self.flag("installed_unit")
        self.set_health(HEALTHY)
        proc = self.run_script("start", "--timeout", "30")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = self.calls()
        self.assertLess(calls.index("shutdown -c"), calls.index("systemctl start airflow-lab.service"))

    def test_start_not_installed(self):
        self.assertEqual(self.run_script("start").returncode, 3)

    def test_stop_idempotent_and_fallback_kill(self):
        proc = self.run_script("stop")
        self.assertIn("already stopped", proc.stdout)
        self.flag("installed_unit", "active", "up", "hang_stop")
        proc = self.run_script("stop", "--timeout", "1")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertTrue(any(c.endswith(" kill") for c in self.calls()))

    def test_health_command(self):
        self.set_health(HEALTHY)
        self.flag("always_up")
        self.assertEqual(self.run_script("health").stdout.strip(), "OK")
        self.set_health(UNHEALTHY)
        self.assertEqual(self.run_script("health").returncode, 1)

    def test_usage(self):
        for args in ((), ("bogus",), ("start", "--timeout", "x")):
            self.assertEqual(self.run_script(*args).returncode, 2, args)

    def test_script_hygiene(self):
        raw = SCRIPT.read_bytes()
        self.assertNotIn(b"\r\n", raw)
        proc = subprocess.run([BASH, "-n", SCRIPT.as_posix()], capture_output=True, text=True, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)


class ComposeFileTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.doc = yaml.safe_load(COMPOSE.read_text(encoding="utf-8"))
        cls.services = cls.doc["services"]

    def test_expected_services(self):
        self.assertEqual(
            set(self.services),
            {"postgres", "redis", "airflow-apiserver", "airflow-scheduler", "airflow-dag-processor",
             "airflow-worker", "airflow-triggerer", "airflow-init"},
        )

    def test_exactly_one_scheduler(self):
        schedulers = [s for s in self.services.values() if s.get("command") == "scheduler"]
        self.assertEqual(len(schedulers), 1)
        self.assertNotIn("deploy", self.services["airflow-scheduler"])

    def test_only_the_api_server_is_published_and_on_localhost_by_default(self):
        for name, svc in self.services.items():
            ports = svc.get("ports", [])
            if name == "airflow-apiserver":
                self.assertEqual(ports, ["${AIRFLOW_LAB_WEB_BIND:-127.0.0.1}:8080:8080"])
            else:
                self.assertEqual(ports, [], f"{name} must not publish ports")

    def test_airflow3_settings(self):
        env = self.services["airflow-scheduler"]["environment"]
        self.assertEqual(env["AIRFLOW__CORE__EXECUTOR"], "CeleryExecutor")
        self.assertEqual(env["AIRFLOW__CORE__AUTH_MANAGER"], "airflow.providers.fab.auth_manager.fab_auth_manager.FabAuthManager")
        self.assertEqual(env["AIRFLOW__CORE__EXECUTION_API_SERVER_URL"], "http://airflow-apiserver:8080/execution/")
        self.assertEqual(env["AIRFLOW__CORE__LOAD_EXAMPLES"], "false")
        self.assertEqual(env["AIRFLOW__CORE__DAGS_ARE_PAUSED_AT_CREATION"], "true")
        self.assertEqual(self.services["airflow-apiserver"]["command"], "api-server --proxy-headers")
        api_env = self.services["airflow-apiserver"]["environment"]
        self.assertEqual(api_env["FORWARDED_ALLOW_IPS"], "${AIRFLOW_LAB_FORWARDED_ALLOW_IPS:-127.0.0.1}")
        self.assertNotIn("FORWARDED_ALLOW_IPS", env)
        self.assertEqual(self.services["airflow-dag-processor"]["command"], "dag-processor")
        self.assertNotIn("webserver", json.dumps(self.doc))

    def test_no_secret_defaults_in_compose(self):
        text = COMPOSE.read_text(encoding="utf-8")
        for bad in ("airflow:airflow@", "FERNET_KEY", "JWT_SECRET:", "_AIRFLOW_WWW_USER_PASSWORD", "POSTGRES_PASSWORD"):
            self.assertNotIn(bad, text)
        for name in ("airflow-scheduler", "airflow-init"):
            self.assertIn("${AIRFLOW_LAB_SECRETS_ENV}", self.services[name]["env_file"])

    def test_images_come_from_pinned_variables(self):
        self.assertEqual(self.services["postgres"]["image"], "${AIRFLOW_LAB_POSTGRES_IMAGE}")
        self.assertEqual(self.services["redis"]["image"], "${AIRFLOW_LAB_REDIS_IMAGE}")
        self.assertEqual(self.services["airflow-worker"]["image"], "${AIRFLOW_LAB_IMAGE}")
        self.assertNotIn(":latest", COMPOSE.read_text(encoding="utf-8"))

    def test_init_is_a_profile_and_never_resets_admin(self):
        init = self.services["airflow-init"]
        self.assertEqual(init["profiles"], ["init"])
        script = "\n".join(init["command"])
        self.assertIn("airflow db migrate", script)
        self.assertIn("not touching it", script)
        self.assertNotIn("reset", script)

    def test_worker_drain_and_persistence(self):
        self.assertEqual(self.services["airflow-worker"]["stop_grace_period"], "${AIRFLOW_LAB_TASK_DRAIN}s")
        self.assertIn("${AIRFLOW_LAB_DATA}/postgres:/var/lib/postgresql/data", self.services["postgres"]["volumes"])
        self.assertIn("${AIRFLOW_LAB_DATA}/dags:/opt/airflow/dags", self.services["airflow-scheduler"]["volumes"])


if __name__ == "__main__":
    unittest.main()
