"""Run scripts/remote/tidb-lab-services.sh against a fake tiup binary."""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "remote" / "tidb-lab-services.sh"

FAKE_TIUP = textwrap.dedent(
    """\
    #!/usr/bin/env bash
    # Fake tiup: records argv, answers list/display, start/stop per role.
    echo "$*" >> "$FAKE_LOG"
    if [ "$1" != "cluster" ]; then exit 0; fi
    case "$2" in
      list)
        echo "Name      User  Version  Path  PrivateKey"
        echo "----      ----  -------  ----  ----------"
        if [ "${FAKE_DEPLOYED:-1}" = "1" ]; then echo "tidb-lab  tidb  v8.5.0  /x  /y"; fi
        exit 0 ;;
      display)
        echo "Cluster type:       tidb"
        echo "Cluster name:       $3"
        echo "ID               Role  Host        Ports      OS/Arch       Status  Data Dir  Deploy Dir"
        echo "--               ----  ----        -----      -------       ------  --------  ----------"
        i=10
        for r in ${FAKE_ROLES:-pd tikv tidb}; do
          i=$((i + 1))
          echo "10.42.1.$i:1234  $r  10.42.1.$i  1234  linux/x86_64  Up  /d  /e"
        done
        echo "Total nodes: $i"
        exit 0 ;;
      start|stop)
        role=$5
        if [ "$role" = "${FAKE_SLEEP_ROLE:-}" ]; then sleep 5; fi
        if [ "$role" = "${FAKE_FAIL_ROLE:-}" ]; then echo "boom" >&2; exit 1; fi
        exit 0 ;;
    esac
    exit 0
    """
)


@unittest.skipUnless(shutil.which("bash") and shutil.which("timeout"), "bash and timeout are required")
class RemoteServicesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.tiup = self.tmp / "tiup"
        self.tiup.write_text(FAKE_TIUP)
        self.tiup.chmod(self.tiup.stat().st_mode | stat.S_IXUSR)
        self.env_file = self.tmp / "services.env"
        self.env_file.write_text("CLUSTER_NAME=tidb-lab\nTIUP_USER=ubuntu\n")
        self.log = self.tmp / "calls.log"

    def run_script(self, *args, **env):
        full_env = dict(os.environ)
        full_env.update(
            TIDB_LAB_SERVICES_ENV=str(self.env_file),
            TIUP_BIN=str(self.tiup),
            TIDB_LAB_NO_SUDO="1",
            FAKE_LOG=str(self.log),
        )
        full_env.update(env)
        return subprocess.run(
            ["bash", str(SCRIPT), *args], env=full_env, capture_output=True, text=True, timeout=60
        )

    def calls(self, verb):
        if not self.log.exists():
            return []
        out = []
        for line in self.log.read_text().splitlines():
            parts = line.split()
            if len(parts) >= 5 and parts[1] == verb:
                self.assertEqual(parts[2], "tidb-lab")
                self.assertEqual(parts[3], "-R")
                self.assertIn("--wait-timeout", parts)
                out.append(parts[4])
        return out

    def test_start_order_skips_absent_roles(self):
        proc = self.run_script("start", FAKE_ROLES="tidb pd tikv tiproxy")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(self.calls("start"), ["pd", "tikv", "tidb", "tiproxy"])
        self.assertIn("skip tiflash", proc.stdout)

    def test_start_all_roles_order(self):
        proc = self.run_script("start", FAKE_ROLES="grafana tiproxy tiflash tidb tikv pd prometheus")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls("start"), ["pd", "tikv", "tiflash", "tidb", "tiproxy", "prometheus", "grafana"])

    def test_start_stops_at_first_failure(self):
        proc = self.run_script("start", FAKE_FAIL_ROLE="tikv")
        self.assertEqual(proc.returncode, 1)
        self.assertEqual(self.calls("start"), ["pd", "tikv"])

    def test_stop_reverse_order(self):
        proc = self.run_script("stop", FAKE_ROLES="pd tikv tiflash tidb tiproxy prometheus grafana")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls("stop"), ["grafana", "prometheus", "tiproxy", "tidb", "tiflash", "tikv", "pd"])

    def test_stop_continues_after_failure(self):
        proc = self.run_script("stop", FAKE_FAIL_ROLE="tidb")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls("stop"), ["tidb", "tikv", "pd"])
        self.assertIn("failures: tidb", proc.stdout)

    def test_not_deployed_exits_3(self):
        for action in ("start", "stop", "status"):
            with self.subTest(action=action):
                proc = self.run_script(action, FAKE_DEPLOYED="0")
                self.assertEqual(proc.returncode, 3, proc.stderr)
        self.assertEqual(self.calls("start") + self.calls("stop"), [])

    def test_tiup_missing_exits_3(self):
        proc = self.run_script("start", TIUP_BIN=str(self.tmp / "missing"))
        self.assertEqual(proc.returncode, 3)

    def test_missing_env_file_exits_3(self):
        proc = self.run_script("status", TIDB_LAB_SERVICES_ENV=str(self.tmp / "nope.env"))
        self.assertEqual(proc.returncode, 3)

    def test_status_prints_display(self):
        proc = self.run_script("status")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("Cluster name:       tidb-lab", proc.stdout)

    def test_stop_step_timeout_honored(self):
        proc = self.run_script("stop", "--step-timeout", "1", FAKE_SLEEP_ROLE="tidb")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("stop tidb timed out after 1s", proc.stdout)
        self.assertEqual(self.calls("stop"), ["tidb", "tikv", "pd"])

    def test_start_step_timeout_exits_4(self):
        proc = self.run_script("start", "--step-timeout=1", FAKE_SLEEP_ROLE="pd")
        self.assertEqual(proc.returncode, 4)
        self.assertEqual(self.calls("start"), ["pd"])

    def test_usage_errors(self):
        for args in ([], ["restart"], ["start", "--step-timeout", "abc"], ["stop", "--bogus"]):
            with self.subTest(args=args):
                self.assertEqual(self.run_script(*args).returncode, 2)


if __name__ == "__main__":
    unittest.main()
