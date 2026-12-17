"""Tests for scripts/airflowlab/ops.py, cli.py and common config handling (fake AWS CLI).

Run from airflow/: python3 -m unittest discover -s tests -t .
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from scripts.airflowlab import cli, common, ops
from tests.test_lifecycle import IDS, LifecycleTestCase, make_cfg

IID = IDS["airflow-1"]


class OpsTestCase(LifecycleTestCase):
    def run_ops(self, *argv) -> int:
        parser = argparse.ArgumentParser()
        ops.register(parser.add_subparsers(dest="command"))
        args = parser.parse_args(list(argv))
        try:
            return args.func(self.cfg, args)
        except common.LabError as exc:
            self.logs.append(f"ERROR: {exc}")
            return exc.exit_code

    def set_running(self):
        for inst in self.fake.instances.values():
            inst.update(state="running")


class ConfigureTests(OpsTestCase):
    def test_configure_runs_terraform_document_on_running_node(self):
        self.set_running()
        self.assertEqual(self.run_ops("configure"), 0, self.logs)
        command = self.fake.commands["cmd-1"]
        self.assertEqual(command["document"], "airflow-lab-configure")
        self.assertEqual(command["commands"], [])
        self.assertNotIn("/airflow-lab/airflow-lab/lock", self.fake.params)

    def test_configure_refuses_stopped_node(self):
        self.assertEqual(self.run_ops("configure"), 3)
        self.assertNotIn("ssm:send-command", self.fake.ops())
        self.assertTrue(any("lab.py start" in line for line in self.logs))

    def test_configure_failure_exit_code(self):
        self.set_running()
        self.fake.service_rc = 1
        self.assertEqual(self.run_ops("configure"), 1)

    def test_configure_respects_lock(self):
        self.set_running()
        self.fake.params["/airflow-lab/airflow-lab/lock"] = json.dumps(
            {"owner": "bob", "acquired_at": "2027-01-15T07:59:00Z", "command": "stop", "token": "t"}
        )
        self.assertEqual(self.run_ops("configure", "--lock-wait", "0"), 3)
        self.assertNotIn("ssm:send-command", self.fake.ops())


class HealthLogsTests(OpsTestCase):
    def test_health_runs_status_and_probe(self):
        self.set_running()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.run_ops("health"), 0)
        cmds = [c["commands"][0] for c in self.fake.commands.values()]
        self.assertEqual(cmds, [f"{common.SERVICES_SCRIPT} status", f"{common.SERVICES_SCRIPT} health"])

    def test_health_failure(self):
        self.set_running()
        self.fake.service_rc = 1
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.run_ops("health"), 1)

    def test_logs_commands(self):
        self.assertIn("journalctl -u airflow-lab.service -n 50 --no-pager", ops.logs_command(50, False))
        self.assertIn("logs --tail 50", ops.logs_command(50, False))
        self.assertIn("cloud-init-output.log", ops.logs_command(50, True))
        self.assertIn("airflow-lab-bootstrap", ops.logs_command(50, True))

    def test_logs_line_limit(self):
        self.set_running()
        self.assertEqual(self.run_ops("logs", "--lines", "0"), 2)
        self.assertEqual(self.run_ops("logs", "--lines", "5000"), 2)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.run_ops("logs", "--lines", "20", "--bootstrap"), 0)


class TunnelTests(OpsTestCase):
    def test_tunnel_argv(self):
        argv = ops.tunnel_argv(self.cfg, IID, 8080, 18080)
        self.assertEqual(argv[:3], ["aws", "ssm", "start-session"])
        self.assertEqual(argv[argv.index("--target") + 1], IID)
        self.assertEqual(argv[argv.index("--document-name") + 1], "AWS-StartPortForwardingSession")
        self.assertEqual(json.loads(argv[-1]), {"portNumber": ["8080"], "localPortNumber": ["18080"]})

    def test_tunnel_ports(self):
        self.set_running()
        for name, port in (("web", 8080),):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(self.run_ops("tunnel", "--port", name, "--print-only"), 0)
            self.assertIn(f'"portNumber": ["{port}"]', out.getvalue())

    def test_tunnel_runs_aws_cli(self):
        self.set_running()
        with mock.patch.object(subprocess, "call", return_value=0) as call:
            self.assertEqual(self.run_ops("tunnel", "--local-port", "18080"), 0)
        argv = call.call_args[0][0]
        self.assertEqual(json.loads(argv[-1])["localPortNumber"], ["18080"])

    def test_tunnel_refuses_stopped_node(self):
        self.assertEqual(self.run_ops("tunnel", "--print-only"), 3)

    def test_tunnel_bad_local_port(self):
        self.set_running()
        self.assertEqual(self.run_ops("tunnel", "--local-port", "70000"), 2)


class ConfigTests(unittest.TestCase):
    def test_valid_config(self):
        self.assertEqual(common.validate_config(make_cfg())["name"], "airflow-lab")

    def test_missing_keys(self):
        cfg = make_cfg()
        del cfg["airflow_version"]
        with self.assertRaisesRegex(common.LabError, "airflow_version"):
            common.validate_config(cfg)

    def test_bad_account_and_schema(self):
        cfg = make_cfg()
        cfg["account_id"] = "123"
        with self.assertRaises(common.LabError):
            common.validate_config(cfg)
        cfg = make_cfg()
        cfg["schema_version"] = 2
        with self.assertRaises(common.LabError):
            common.validate_config(cfg)

    def test_control_node_must_exist(self):
        cfg = make_cfg()
        cfg["control_node"] = "airflow-9"
        with self.assertRaisesRegex(common.LabError, "control node"):
            common.validate_config(cfg)

    def test_terraform_output_failure_is_precondition(self):
        failing = lambda argv, timeout: subprocess.CompletedProcess(argv, 1, "", "No outputs found")  # noqa: E731
        with mock.patch.object(common, "RUNNER", failing), mock.patch.dict("os.environ", {}, clear=False) as env:
            env.pop(common.CONFIG_ENV, None)
            with self.assertRaises(common.LabError) as ctx:
                common.load_config()
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)


class CliTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.mkdtemp()
        self.config = Path(tmp) / "lab_config.json"
        self.config.write_text(json.dumps(make_cfg()))

    def test_parser_has_all_commands(self):
        parser = cli.build_parser()
        for name in ("start", "stop", "status", "configure", "health", "logs", "tunnel"):
            args = parser.parse_args(["tunnel"] if name == "tunnel" else [name])
            self.assertTrue(args.mutates, name)  # every command checks the AWS account first

    def test_wrong_account_is_refused_before_any_change(self):
        calls = []

        def runner(argv, timeout):
            calls.append(argv[1:3])
            return subprocess.CompletedProcess(argv, 0, json.dumps({"Account": "999999999999", "Arn": "x"}), "")

        with mock.patch.object(common, "RUNNER", runner), mock.patch.object(common, "log"):
            rc = cli.main(["--config", str(self.config), "start"])
        self.assertEqual(rc, common.EXIT_PRECONDITION)
        self.assertEqual(calls, [["sts", "get-caller-identity"]])

    def test_bad_config_file(self):
        with mock.patch.object(common, "log"):
            self.assertEqual(cli.main(["--config", str(self.config) + ".missing", "status"]), common.EXIT_ERROR)


if __name__ == "__main__":
    unittest.main()
