import copy
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import deploy

ACCOUNT = "123456789012"
PROFILE = "budget"
FREE = {
    "accountId": ACCOUNT,
    "accountPlanType": "FREE",
    "accountPlanStatus": "ACTIVE",
    "accountPlanRemainingCredits": {"amount": 20, "unit": "USD"},
    "accountPlanExpirationDate": "2099-01-01T00:00:00Z",
}
BUDGET = {
    "address": "aws_budgets_budget.monthly",
    "mode": "managed",
    "type": "aws_budgets_budget",
    "change": {"actions": ["create"]},
}


class CreditTests(unittest.TestCase):
    def test_exact_minimum(self):
        self.assertEqual(deploy.verified_credits(deploy.object_response(json.dumps(FREE))), 20)

    def test_unverified_and_ineligible_accounts(self):
        for key, value in [
            ("accountPlanStatus", "EXPIRED"),
            ("accountPlanRemainingCredits", None),
            ("accountPlanRemainingCredits", {"amount": 19.999, "unit": "USD"}),
            ("accountPlanRemainingCredits", {"amount": 100, "unit": "EUR"}),
            ("accountPlanRemainingCredits", {"amount": "20", "unit": "USD"}),
            ("accountPlanRemainingCredits", {"amount": True, "unit": "USD"}),
            ("accountPlanRemainingCredits", {"amount": float("inf"), "unit": "USD"}),
        ]:
            with self.subTest(key=key, value=value), self.assertRaises(deploy.Blocked):
                plan = deploy.object_response(json.dumps(dict(FREE, **{key: value})))
                deploy.verified_credits(plan)

    def test_invalid_plan_lookup_is_blocked(self):
        for response in [
            "not json",
            json.dumps({"accountId": ACCOUNT}),
            json.dumps({"accountId": "999999999999", "accountPlanType": "PAID"}),
        ]:
            with self.subTest(response=response), patch.object(deploy, "aws", return_value=response):
                with self.assertRaises(deploy.Blocked):
                    deploy.check_account_plan(PROFILE, ACCOUNT)


class CredentialHandoffTests(unittest.TestCase):
    def test_terraform_uses_temporary_credentials_resolved_by_aws_cli(self):
        credentials = {
            "Version": 1,
            "AccessKeyId": "fixture-key",
            "SecretAccessKey": "fixture-secret",
            "SessionToken": "fixture-token",
            "Expiration": "2099-01-01T00:00:00Z",
        }
        for operation in ("plan", "apply"):
            with self.subTest(operation=operation), patch.dict(
                os.environ, {"AWS_ACCESS_KEY_ID": "unrelated-key", "AWS_PROFILE": "default"}
            ), patch.object(deploy.subprocess, "run") as run:
                run.side_effect = [
                    subprocess.CompletedProcess([], 0, json.dumps(credentials)),
                    subprocess.CompletedProcess([], 0),
                ]
                deploy.command(["terraform", operation], profile=PROFILE)
                export, terraform = run.call_args_list
                self.assertEqual(export.args[0][:5], [
                    "aws", "configure", "export-credentials", "--format", "process",
                ])
                self.assertEqual(export.kwargs["env"]["AWS_PROFILE"], PROFILE)
                self.assertNotIn("AWS_ACCESS_KEY_ID", export.kwargs["env"])
                self.assertEqual(export.kwargs["stdout"], subprocess.PIPE)
                self.assertEqual(terraform.args[0], ["terraform", operation])
                env = terraform.kwargs["env"]
                self.assertNotIn("AWS_PROFILE", env)
                self.assertEqual(env["AWS_CONFIG_FILE"], os.devnull)
                self.assertEqual(env["AWS_SHARED_CREDENTIALS_FILE"], os.devnull)
                self.assertEqual(env["AWS_ACCESS_KEY_ID"], "fixture-key")
                self.assertEqual(env["AWS_SECRET_ACCESS_KEY"], "fixture-secret")
                self.assertEqual(env["AWS_SESSION_TOKEN"], "fixture-token")

    def test_incomplete_credentials_block_before_terraform(self):
        with patch.object(deploy.subprocess, "run") as run:
            run.return_value = subprocess.CompletedProcess(
                [], 0, '{"Version": 1, "AccessKeyId": "fixture-key"}'
            )
            with self.assertRaises(deploy.Blocked):
                deploy.command(["terraform", "plan"], profile=PROFILE)
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0][:3], ["aws", "configure", "export-credentials"])


class WorkflowTests(unittest.TestCase):
    def run_workflow(self, *, approval=True, second_balance=20, changes=None,
                     tamper=False, second_account=ACCOUNT, second_principal="role",
                     expected_account=None, terminal=True, credit_error=False, complete=True,
                     plan_type="FREE"):
        calls = []
        plan_path = None
        state_arg = None

        def command(args, profile=None, capture=False):
            nonlocal plan_path
            calls.append((tuple(map(str, args)), profile))
            if args[:3] == ["aws", "freetier", "get-account-plan-state"]:
                self.assertEqual(profile, PROFILE)
                if plan_type == "PAID":
                    return json.dumps({"accountId": ACCOUNT, "accountPlanType": "PAID"})
                response = copy.deepcopy(FREE)
                count = sum(call[0][:2] == ("aws", "freetier") for call in calls)
                if count == 2 and credit_error:
                    raise subprocess.CalledProcessError(255, args)
                if count == 2:
                    response["accountPlanRemainingCredits"]["amount"] = second_balance
                return json.dumps(response)
            if args[:3] == ["aws", "sts", "get-caller-identity"]:
                self.assertEqual(profile, PROFILE)
                if sum(call[0][:2] == ("aws", "sts") for call in calls) == 1:
                    return json.dumps({"Account": ACCOUNT, "UserId": "role:first-session"})
                return json.dumps({
                    "Account": second_account, "UserId": f"{second_principal}:second-session",
                })
            if args[:2] == ["terraform", "plan"]:
                self.assertEqual(profile, PROFILE)
                self.assertIn(f"-var=account_id={ACCOUNT}", args)
                self.assertIn(state_arg, args)
                plan_path = Path(next(arg[5:] for arg in args if arg.startswith("-out=")))
                self.assertNotIn(deploy.ROOT, plan_path.parents)
                plan_path.write_bytes(b"reviewed plan")
            if args[:3] == ["terraform", "show", "-json"]:
                return json.dumps({
                    "format_version": "1.2",
                    "complete": complete,
                    "errored": False,
                    "applyable": True,
                    "resource_changes": [BUDGET] if changes is None else changes,
                })
            if args[:2] == ["terraform", "apply"]:
                self.assertEqual(profile, PROFILE)
                self.assertIn(state_arg, args)
                self.assertEqual(Path(args[-1]), plan_path)
                self.assertEqual(plan_path.read_bytes(), b"reviewed plan")
            return ""

        def confirm(digest):
            self.assertIn((("terraform", "show", "-no-color", str(plan_path)), None), calls)
            if tamper:
                plan_path.write_bytes(b"replacement plan")
            return approval

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "terraform"
            root.mkdir()
            state_arg = f"-state={root.parent / '.guardrail-state' / f'{ACCOUNT}.tfstate'}"
            with patch.object(deploy, "ROOT", root), patch.object(
                deploy, "command", command
            ), patch.object(deploy, "confirm", confirm), patch.object(
                deploy, "interactive", return_value=terminal
            ):
                try:
                    deploy.deploy(PROFILE, expected_account)
                except (deploy.Blocked, subprocess.CalledProcessError):
                    blocked = True
                else:
                    blocked = False
                if plan_path:
                    self.assertFalse(plan_path.parent.exists())
        return blocked, [args[:2] for args, _ in calls]

    def test_applies_reviewed_plan_after_second_credit_read(self):
        blocked, calls = self.run_workflow()
        self.assertFalse(blocked)
        self.assertEqual(calls[-2:], [("aws", "freetier"), ("terraform", "apply")])
        self.assertEqual(calls.count(("aws", "freetier")), 2)

    def test_paid_account_applies_without_checking_credits(self):
        with patch.object(deploy, "check_credits") as check:
            blocked, calls = self.run_workflow(plan_type="PAID")
        self.assertFalse(blocked)
        self.assertEqual(calls[-1], ("terraform", "apply"))
        check.assert_not_called()

    def test_declined_approval_stops_before_second_identity_check(self):
        blocked, calls = self.run_workflow(approval=False)
        self.assertTrue(blocked)
        self.assertEqual(calls.count(("aws", "sts")), 1)
        self.assertNotIn(("terraform", "apply"), calls)

    def test_rechecks_credit_floor(self):
        blocked, calls = self.run_workflow(second_balance=19)
        self.assertTrue(blocked)
        self.assertEqual(calls.count(("aws", "freetier")), 2)
        self.assertNotIn(("terraform", "apply"), calls)

    def test_unpriced_resource_and_budget_deletion_are_blocked(self):
        for change in [dict(BUDGET, type="aws_instance"), dict(BUDGET, change={"actions": ["delete"]})]:
            with self.subTest(change=change):
                blocked, calls = self.run_workflow(changes=[change])
                self.assertTrue(blocked)
                self.assertNotIn(("terraform", "apply"), calls)

    def test_changed_plan_or_identity_blocks_apply(self):
        for options in [
            {"tamper": True}, {"second_account": "999999999999"}, {"second_principal": "different"},
        ]:
            with self.subTest(options=options):
                blocked, calls = self.run_workflow(**options)
                self.assertTrue(blocked)
                self.assertNotIn(("terraform", "apply"), calls)

    def test_wrong_expected_account_blocks_before_plan(self):
        blocked, calls = self.run_workflow(expected_account="999999999999")
        self.assertTrue(blocked)
        self.assertNotIn(("aws", "freetier"), calls)
        self.assertNotIn(("terraform", "plan"), calls)

    def test_failed_credit_request_blocks_and_discards_plan(self):
        blocked, calls = self.run_workflow(credit_error=True)
        self.assertTrue(blocked)
        self.assertEqual(calls.count(("aws", "freetier")), 2)
        self.assertNotIn(("terraform", "apply"), calls)

    def test_incomplete_plan_blocks_apply(self):
        blocked, calls = self.run_workflow(complete=False)
        self.assertTrue(blocked)
        self.assertNotIn(("terraform", "apply"), calls)

    def test_noop_stops_before_second_identity_check(self):
        blocked, calls = self.run_workflow(changes=[])
        self.assertFalse(blocked)
        self.assertEqual(calls.count(("aws", "sts")), 1)
        self.assertNotIn(("terraform", "apply"), calls)

    def test_unattended_run_makes_no_calls(self):
        self.assertEqual(self.run_workflow(terminal=False), (True, []))


class StateTests(unittest.TestCase):
    def test_legacy_state_is_only_used_for_its_account(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "terraform"
            root.mkdir()
            legacy = root / "terraform.tfstate"
            legacy.write_text(json.dumps({"resources": [{
                "mode": "managed",
                "type": "aws_budgets_budget",
                "name": "monthly",
                "instances": [{"attributes": {"account_id": ACCOUNT}}],
            }]}))
            other_account = "999999999999"
            with patch.object(deploy, "ROOT", root):
                other_state = deploy.state_path(other_account)
                self.assertEqual(other_state, root.parent / ".guardrail-state" / f"{other_account}.tfstate")
                self.assertEqual(deploy.state_path(ACCOUNT), legacy)
            self.assertTrue(legacy.is_file())
            self.assertFalse(other_state.exists())

    def test_new_accounts_use_distinct_state_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "terraform"
            root.mkdir()
            with patch.object(deploy, "ROOT", root):
                state = deploy.state_path(ACCOUNT)
                self.assertNotEqual(state, deploy.state_path("999999999999"))
                self.assertEqual(state, deploy.state_path(ACCOUNT))


if __name__ == "__main__":
    unittest.main()
