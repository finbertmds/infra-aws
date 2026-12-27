"""Tests for scripts/tidblab/credentials.py with a fake AWS CLI runner (no AWS calls)."""

from __future__ import annotations

import contextlib
import io
import os
import unittest
from unittest.mock import patch

from scripts.tidblab import cli, common, credentials, deploy
from tests.test_deploy import DeployTestBase, FakeAws


class HashTest(unittest.TestCase):
    def test_known_vector(self):
        self.assertEqual(credentials.native_hash("password"), "*2470C0C06DEE42FD1618BB99005ADCA2EC9D1E19")


class EnsureRootPasswordTest(DeployTestBase):
    def ensure(self, fake):
        self.install(fake)
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            deploy.set_root_password(self.cfg)
        return out.getvalue()

    def test_first_run_stores_then_sets_without_leaking(self):
        fake = FakeAws(self.cfg)
        out = self.ensure(fake)
        password = fake.root_parameter
        self.assertGreaterEqual(len(password), 32)
        self.assertEqual(fake.events, ["store", "alter"])
        self.assertEqual(fake.put_request["Type"], "SecureString")
        self.assertEqual(fake.put_request["Name"], "/tidb-lab/tidb-lab/root-password")
        self.assertFalse(fake.put_request["Overwrite"])
        self.assertEqual(fake.put_mode, 0o600)
        self.assertFalse(os.path.exists(fake.put_path))
        self.assertIn(credentials.native_hash(password), "\n".join(fake.all_scripts()))
        for text in (out, *fake.all_scripts(), *(arg for argv in fake.calls for arg in argv)):
            self.assertNotIn(password, text)

    def test_retry_reuses_stored_password(self):
        fake = FakeAws(self.cfg, root_parameter="stored-earlier")
        self.ensure(fake)
        self.assertEqual(fake.events, ["alter"])
        self.assertIn(credentials.native_hash("stored-earlier"), "\n".join(fake.all_scripts()))

    def test_existing_password_is_not_changed(self):
        fake = FakeAws(self.cfg, root_empty=False)
        out = self.ensure(fake)
        self.assertEqual(fake.events, [])
        self.assertIn("--import", out)

    def test_failed_check_stops(self):
        class Broken(FakeAws):
            def respond(self, instance, script):
                return 1, ""

        fake = Broken(self.cfg)
        with self.assertRaises(common.LabError):
            self.ensure(fake)
        self.assertEqual(fake.events, [])


class RootPasswordCommandTest(DeployTestBase):
    def command(self, fake, *argv, typed=()):
        self.install(fake)
        args = cli.build_parser().parse_args(["root-password", *argv])
        self.assertTrue(args.mutates)
        with patch("getpass.getpass", side_effect=list(typed)):
            return self.run_quiet(args.func, self.cfg, args)

    def test_prints_only_the_password(self):
        self.assertEqual(self.command(FakeAws(self.cfg, root_parameter="s3cret")), (0, "s3cret\n"))

    def test_missing_parameter(self):
        with self.assertRaises(common.LabError) as ctx:
            self.command(FakeAws(self.cfg))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)

    def test_import(self):
        fake = FakeAws(self.cfg)
        rc, out = self.command(fake, "--import", typed=["mine", "mine"])
        self.assertEqual((rc, out, fake.root_parameter), (0, "", "mine"))
        self.assertEqual(fake.sent, [])

    def test_import_mismatch_or_empty_stores_nothing(self):
        for typed in (["a", "b"], [""]):
            fake = FakeAws(self.cfg)
            with self.assertRaises(common.LabError):
                self.command(fake, "--import", typed=typed)
            self.assertIsNone(fake.root_parameter)

    def test_import_needs_overwrite_to_replace(self):
        fake = FakeAws(self.cfg, root_parameter="old")
        with self.assertRaises(common.LabError):
            self.command(fake, "--import", typed=["new", "new"])
        self.assertEqual(fake.root_parameter, "old")
        self.command(fake, "--import", "--overwrite", typed=["new", "new"])
        self.assertEqual(fake.root_parameter, "new")


if __name__ == "__main__":
    unittest.main()
