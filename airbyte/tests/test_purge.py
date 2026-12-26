"""Tests for scripts/airbytelab/purge.py (fake AWS CLI, temporary tfvars)."""

from __future__ import annotations

import contextlib
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from scripts.airbytelab import cli, common, purge

ACCOUNT = "123456789012"
BASE = "/airbyte-lab/airbyte-lab"
VARIABLES = '''
variable "name" {
  type    = string
  default = "airbyte-lab"
}

variable "region" {
  type    = string
  default = "ap-northeast-1"
}
'''


class PurgeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "variables.tf").write_text(VARIABLES)
        self.tfvars(f'account_id = "{ACCOUNT}"\n')
        self.params = [f"{BASE}/session", f"{BASE}/lock"]
        self.instances, self.volumes, self.stuck = [], [], set()
        self.account = ACCOUNT
        self.calls = []
        for target, value in (("TERRAFORM_DIR", self.dir), ("RUNNER", self.fake)):
            patcher = mock.patch.object(common, target, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def tfvars(self, text):
        (self.dir / "lab.auto.tfvars").write_text(text)

    def fake(self, argv, timeout):
        self.calls.append(argv)
        self.assertEqual(argv[0], "aws", "terraform output does not exist after destroy")
        op = argv[2]
        if op == "get-caller-identity":
            out = {"Account": self.account, "Arn": "arn"}
        elif op == "describe-instances":
            out = self.instances
        elif op == "describe-volumes":
            out = self.volumes
        elif op == "get-parameters-by-path":
            self.assertNotIn("--with-decryption", argv)
            out = [p for p in self.params if p.startswith(argv[argv.index("--path") + 1] + "/")]
        elif op == "delete-parameters":
            names = argv[argv.index("--names") + 1 : argv.index("--region")]
            self.assertLessEqual(len(names), 10)
            done = [n for n in names if n not in self.stuck]
            self.params = [p for p in self.params if p not in done]
            out = {"DeletedParameters": done, "InvalidParameters": []}
        else:
            self.fail(f"unexpected call {argv}")
        return subprocess.CompletedProcess(argv, 0, json.dumps(out), "")

    def run_cli(self, *argv, answer=None):
        self.err = io.StringIO()
        reply = mock.Mock(side_effect=EOFError if answer is None else [answer])
        with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(self.err), \
                mock.patch("builtins.input", reply):
            code = cli.main(["purge-parameters", *argv])
        self.out = out.getvalue()
        return code

    def deleted(self):
        return any(c[2] == "delete-parameters" for c in self.calls)

    def test_deletes_after_typed_confirmation_only_this_lab(self):
        other = "/airbyte-lab/airbyte-lab-2/session"
        self.params.append(other)
        self.assertEqual(self.run_cli(answer="airbyte-lab"), 0, self.err.getvalue())
        self.assertEqual(self.params, [other])

    def test_wrong_answer_or_no_terminal_deletes_nothing(self):
        for answer in ("y", "", None):
            self.assertEqual(self.run_cli(answer=answer), common.EXIT_PRECONDITION)
        self.assertFalse(self.deleted())

    def test_refuses_while_instance_or_volume_exists_even_with_yes(self):
        for attr in ("instances", "volumes"):
            self.instances, self.volumes = [], []
            setattr(self, attr, ["res-1"])
            self.assertEqual(self.run_cli("--yes"), common.EXIT_PRECONDITION)
            self.assertIn("res-1", self.err.getvalue())
        self.assertFalse(self.deleted())

    def test_dry_run_lists_only(self):
        self.instances = ["i-1"]
        self.assertEqual(self.run_cli("--dry-run"), 0)
        self.assertIn(f"{BASE}/session", self.out)
        self.assertFalse(self.deleted())

    def test_batches_of_ten(self):
        self.params = [f"{BASE}/p{i:02d}" for i in range(23)]
        self.assertEqual(self.run_cli("--yes"), 0)
        self.assertEqual(self.params, [])
        self.assertEqual(sum(c[2] == "delete-parameters" for c in self.calls), 3)

    def test_reports_parameters_that_were_not_deleted(self):
        self.stuck = {f"{BASE}/lock"}
        self.assertEqual(self.run_cli("--yes"), common.EXIT_ERROR)
        self.assertIn(f"{BASE}/lock", self.err.getvalue())

    def test_nothing_left(self):
        self.params = []
        self.assertEqual(self.run_cli(), 0)
        self.assertFalse(self.deleted())

    def test_wrong_account_stops_first(self):
        self.account = "999999999999"
        self.assertEqual(self.run_cli("--yes"), common.EXIT_PRECONDITION)
        self.assertEqual(len(self.calls), 1)

    def test_configuration_from_tfvars_and_flags(self):
        self.tfvars(f'account_id = "{ACCOUNT}"\n# name = "commented"\nname   = "mylab" # note\nregion = "ap-southeast-2"\n')
        args = cli.build_parser().parse_args(["purge-parameters"])
        self.assertEqual(purge.load_config(args), {"name": "mylab", "region": "ap-southeast-2", "account_id": ACCOUNT})
        args = cli.build_parser().parse_args(["purge-parameters", "--region", "us-east-1", "--name", "x1"])
        self.assertEqual(purge.load_config(args)["region"], "us-east-1")
        self.assertEqual(purge.load_config(args)["name"], "x1")

    def test_missing_account_or_unsafe_name(self):
        self.assertEqual(self.run_cli("--name", "a/b", "--yes"), common.EXIT_PRECONDITION)
        self.tfvars("")
        self.assertEqual(self.run_cli("--yes"), common.EXIT_PRECONDITION)
        self.assertEqual(self.calls, [])


if __name__ == "__main__":
    unittest.main()
