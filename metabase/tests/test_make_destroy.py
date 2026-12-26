"""Check Makefile initialization and destruction with a fake Terraform CLI."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


MAKEFILE = Path(__file__).resolve().parents[1] / "Makefile"


class MakeDestroyTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="metabase-destroy-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.dev = self.root / "environments/dev"
        self.dev.mkdir(parents=True)
        (self.dev / "terraform.tfvars").write_text("")
        self.log = self.root / "calls.jsonl"
        self.cli = self.root / "terraform"
        self.cli.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, pathlib, sys\n"
            "args = sys.argv[1:]\n"
            "with open(os.environ['MOCK_TERRAFORM_LOG'], 'a') as log:\n"
            "    log.write(json.dumps(args) + '\\n')\n"
            "if os.environ.get('MOCK_FAIL_STAGE') == args[0]:\n"
            "    sys.exit(9)\n"
            "if args[0] == 'plan':\n"
            "    filename = next(a.split('=', 1)[1] for a in args if a.startswith('-out='))\n"
            "    pathlib.Path('environments/dev', filename).write_text('mock destroy plan')\n"
            "    print('Mock destruction plan')\n"
        )
        self.cli.chmod(0o755)

    def run_make(self, target="destroy", environment="dev", answer="", fail_stage=""):
        return subprocess.run(
            ["make", "--no-print-directory", "-f", str(MAKEFILE), target,
             f"ENV={environment}", f"TF={self.cli}"],
            cwd=self.root,
            env={**os.environ, "MOCK_TERRAFORM_LOG": str(self.log),
                 "MOCK_FAIL_STAGE": fail_stage},
            input=answer,
            text=True,
            capture_output=True,
        )

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_local_init_needs_no_backend_config_or_tfvars(self):
        (self.dev / "terraform.tfvars").unlink()
        result = self.run_make(target="init")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [["init", "-input=false"]])

    def test_migration_copies_state_and_keeps_interactive_confirmation(self):
        result = self.run_make(target="init-migrate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [["init", "-migrate-state"]])

    def test_preview_never_applies(self):
        result = self.run_make(target="plan-destroy")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [["plan", "-destroy", "-input=false", "-out=tfplan-destroy-dev"]])
        self.assertTrue((self.dev / "tfplan-destroy-dev").exists())

    def test_confirmation_applies_saved_plan_and_removes_it(self):
        result = self.run_make(answer="destroy-metabase-dev\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [
            ["plan", "-destroy", "-input=false", "-out=tfplan-destroy-dev"],
            ["apply", "-input=false", "tfplan-destroy-dev"],
        ])
        self.assertFalse((self.dev / "tfplan-destroy-dev").exists())

    def test_wrong_confirmation_and_eof_never_apply(self):
        for answer in ["yes\n", ""]:
            with self.subTest(answer=answer):
                self.log.unlink(missing_ok=True)
                result = self.run_make(answer=answer)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(len(self.calls()), 1)
                self.assertEqual(self.calls()[0][0], "plan")

    def test_production_is_blocked_before_terraform(self):
        for target in ["plan-destroy", "destroy"]:
            with self.subTest(target=target):
                result = self.run_make(target=target, environment="prod", answer="destroy-metabase-dev\n")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Refusing to destroy prod", result.stderr)
                self.assertEqual(self.calls(), [])

    def test_invalid_or_missing_environment_is_blocked(self):
        for environment in ["", "staging"]:
            with self.subTest(environment=environment):
                result = self.run_make(environment=environment)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.calls(), [])

    def test_missing_tfvars_is_blocked(self):
        (self.dev / "terraform.tfvars").unlink()
        result = self.run_make(answer="destroy-metabase-dev\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing environments/dev/terraform.tfvars", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_plan_failure_never_applies(self):
        result = self.run_make(answer="destroy-metabase-dev\n", fail_stage="plan")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.calls()[0][0], "plan")

    def test_apply_failure_keeps_plan(self):
        result = self.run_make(answer="destroy-metabase-dev\n", fail_stage="apply")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls()[-1][0], "apply")
        self.assertTrue((self.dev / "tfplan-destroy-dev").exists())


if __name__ == "__main__":
    unittest.main()
