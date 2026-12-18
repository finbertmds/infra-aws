import json
import unittest
from pathlib import Path

IAM = Path(__file__).resolve().parents[1] / "iam"


class PolicyTests(unittest.TestCase):
    def test_profile_policy_scopes_access_and_denies_upgrade_paths(self):
        policy = json.loads((IAM / "apply.json").read_text())
        self.assertEqual(policy["Version"], "2012-10-17")
        credit, budget, deny = [
            {key: value for key, value in statement.items() if key != "Sid"}
            for statement in policy["Statement"]
        ]
        self.assertEqual(credit, {
            "Effect": "Allow",
            "Action": "freetier:GetAccountPlanState",
            "Resource": "*",
        })
        self.assertEqual(budget, {
            "Effect": "Allow",
            "Action": ["budgets:ViewBudget", "budgets:ListTagsForResource", "budgets:ModifyBudget"],
            "Resource": "arn:aws:budgets::ACCOUNT_ID:budget/monthly-cost-guardrail",
        })
        self.assertEqual(deny, {
            "Effect": "Deny",
            "Action": ["freetier:UpgradeAccountPlan", "organizations:*", "controltower:*"],
            "Resource": "*",
        })
