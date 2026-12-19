#!/usr/bin/env python3
"""Review and deploy the AWS budget from a trusted local terminal."""

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "terraform"
REGION = "ap-northeast-1"
BUDGET_TYPE = "aws_budgets_budget"
MINIMUM_CREDITS = Decimal("20")


class Blocked(Exception):
    """The deployment gate could not verify a required condition."""


def command(args, profile=None, capture=False):
    env = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith(("AWS_", "TF_"))
    }
    env.update(
        AWS_EC2_METADATA_DISABLED="true",
        AWS_IGNORE_CONFIGURED_ENDPOINT_URLS="true",
        TF_IN_AUTOMATION="1",
        CHECKPOINT_DISABLE="1",
    )
    if profile is not None and args[0] == "terraform":
        env.update(terraform_credentials(profile))
        env["AWS_CONFIG_FILE"] = os.devnull
        env["AWS_SHARED_CREDENTIALS_FILE"] = os.devnull
    elif profile is not None:
        env["AWS_PROFILE"] = profile

    return subprocess.run(
        args, cwd=ROOT, env=env, check=True, text=True, stdout=subprocess.PIPE if capture else None
    ).stdout


def object_response(raw):
    try:
        data = json.loads(raw, parse_float=Decimal, parse_int=Decimal, parse_constant=Decimal)
    except (TypeError, ValueError) as error:
        raise Blocked("Invalid JSON response.") from error
    if not isinstance(data, dict):
        raise Blocked("Expected a JSON object.")
    return data


def verified_credits(plan):
    if plan.get("accountPlanStatus") != "ACTIVE":
        raise Blocked("AWS did not report an active Free plan.")
    credits = plan.get("accountPlanRemainingCredits")
    if not isinstance(credits, dict) or credits.get("unit") != "USD":
        raise Blocked("AWS did not report a remaining USD credit balance.")
    amount = credits.get("amount")
    if not isinstance(amount, Decimal) or not amount.is_finite():
        raise Blocked("AWS did not report a valid numeric credit balance.")
    if amount < MINIMUM_CREDITS:
        raise Blocked(f"Remaining Free Tier credits are below USD {MINIMUM_CREDITS}.")
    return amount


def aws(operation, profile):
    return command(
        ["aws", *operation, "--region", REGION, "--output", "json",
         "--no-cli-pager", "--no-cli-auto-prompt", "--cli-connect-timeout", "10",
         "--cli-read-timeout", "20"],
        profile=profile,
        capture=True,
    )


def terraform_credentials(profile):
    # Resolve source_profile with the AWS CLI, including aws login sessions.
    raw = aws(["configure", "export-credentials", "--format", "process"], profile)
    response = object_response(raw)
    fields = {
        "AWS_ACCESS_KEY_ID": response.get("AccessKeyId"),
        "AWS_SECRET_ACCESS_KEY": response.get("SecretAccessKey"),
        "AWS_SESSION_TOKEN": response.get("SessionToken"),
    }
    version = response.get("Version")
    if not isinstance(version, Decimal) or version != 1 or not all(
        isinstance(value, str) and value.strip() for value in fields.values()
    ):
        raise Blocked(f"Profile {profile} did not provide temporary AWS credentials.")

    expires = response.get("Expiration")
    try:
        expiration = datetime.fromisoformat(expires.replace("Z", "+00:00"))
    except (AttributeError, ValueError):
        raise Blocked(f"Profile {profile} did not provide a valid AWS session expiration.") from None
    if expiration.tzinfo is None or expiration <= datetime.now(timezone.utc):
        raise Blocked(f"Profile {profile} did not provide an active AWS session.")
    return fields


def profile_identity(profile):
    identity = object_response(aws(["sts", "get-caller-identity"], profile))
    account = identity.get("Account")
    user_id = identity.get("UserId")
    if not isinstance(account, str) or not re.fullmatch(r"[0-9]{12}", account):
        raise Blocked(f"Profile {profile} did not return a valid AWS account ID.")
    # STS appends a session name to the stable role ID for assumed roles.
    principal = user_id.split(":", 1)[0] if isinstance(user_id, str) else ""
    if not principal:
        raise Blocked(f"Profile {profile} did not return a valid AWS principal.")
    return account, principal


def check_credits(plan, account):
    balance = verified_credits(plan)
    print(f"AWS account {account} has an active Free plan and USD {balance} remaining.", flush=True)


def check_account_plan(profile, account):
    plan = object_response(aws(["freetier", "get-account-plan-state"], profile))
    if plan.get("accountId") != account:
        raise Blocked("The plan response is for a different AWS account.")
    plan_type = plan.get("accountPlanType")
    if plan_type == "FREE":
        check_credits(plan, account)
    elif plan_type == "PAID":
        print(f"AWS account {account} has a Paid plan. Skipping the Free Tier credit check.", flush=True)
    else:
        raise Blocked("AWS did not report a known account plan type.")


def state_path(account):
    state = ROOT.parent / ".guardrail-state" / f"{account}.tfstate"
    legacy = ROOT / "terraform.tfstate"
    if legacy.is_file():
        # Older deployments shared this path. Only its owning account may keep using it.
        resources = object_response(legacy.read_text()).get("resources")
        if resources != []:
            try:
                resource, = resources
                instance, = resource["instances"]
                owner = instance["attributes"]["account_id"]
                valid = (
                    resource["mode"] == "managed"
                    and resource["type"] == BUDGET_TYPE
                    and resource["name"] == "monthly"
                    and re.fullmatch(r"[0-9]{12}", owner)
                )
            except (KeyError, TypeError, ValueError):
                valid = False
            if not valid:
                raise Blocked("Could not identify the AWS account in terraform.tfstate.")
            if owner == account:
                if state.exists():
                    raise Blocked(f"Found two Terraform state files for AWS account {account}.")
                return legacy
    state.parent.mkdir(mode=0o700, exist_ok=True)
    return state


def has_priced_changes(raw):
    plan = object_response(raw)
    if (
        not isinstance(plan.get("format_version"), str)
        or not plan["format_version"].startswith("1.")
        or plan.get("errored") is not False
        or plan.get("complete") is not True
        or plan.get("action_invocations")
        or plan.get("deferred_changes")
    ):
        raise Blocked("The Terraform plan could not be verified as complete.")
    changes = plan.get("resource_changes", [])
    if not isinstance(changes, list):
        raise Blocked("The Terraform resource changes could not be verified.")

    changed = False
    for resource in changes:
        if not isinstance(resource, dict):
            raise Blocked("Invalid Terraform resource change.")
        change = resource.get("change")
        if (
            resource.get("mode") != "managed"
            or resource.get("type") != BUDGET_TYPE
            or resource.get("address") != f"{BUDGET_TYPE}.monthly"
            or resource.get("previous_address") is not None
            or not isinstance(change, dict)
            or change.get("importing") is not None
            or change.get("actions") not in (["no-op"], ["create"], ["update"])
        ):
            raise Blocked("Only a create or in-place update of the notification budget is priced.")
        changed |= change["actions"] != ["no-op"]

    if changed and plan.get("applyable") is not True:
        raise Blocked("Terraform marked the saved plan as inapplicable.")
    return changed


def interactive():
    return sys.stdin.isatty() and sys.stdout.isatty()


def confirm(digest):
    print(f"Reviewed plan SHA-256 {digest}", flush=True)
    return input(f"Type APPLY {digest[:12]} to approve this plan: ") == f"APPLY {digest[:12]}"


def deploy(profile, expected_account=None):
    if not interactive():
        raise Blocked("Run this workflow in an interactive terminal.")
    if expected_account is not None and not re.fullmatch(r"[0-9]{12}", expected_account):
        raise Blocked("Provide a 12-digit AWS account ID.")

    command(["terraform", "fmt", "-check", "-diff"])
    command(["terraform", "validate", "-no-color"])
    account, principal = profile_identity(profile)
    if expected_account is not None and account != expected_account:
        raise Blocked(f"Profile {profile} resolved to account {account}, expected {expected_account}.")
    check_account_plan(profile, account)
    state = state_path(account)

    with tempfile.TemporaryDirectory(prefix="aws-budget-plan-") as directory:
        plan = Path(directory) / "review.tfplan"
        command(
            ["terraform", "plan", "-input=false", "-no-color", "-lock-timeout=30s",
             f"-var=account_id={account}", f"-state={state}", f"-out={plan}"],
            profile=profile,
        )
        digest = hashlib.sha256(plan.read_bytes()).hexdigest()
        changed = has_priced_changes(command(["terraform", "show", "-json", str(plan)], capture=True))
        print(f"Review the saved plan for AWS account {account}.", flush=True)
        command(["terraform", "show", "-no-color", str(plan)])
        print("Estimated incremental AWS cost: USD 0/month for budget monitoring and email alerts.", flush=True)
        if not changed:
            print("No budget changes to apply.")
            return

        if hashlib.sha256(plan.read_bytes()).hexdigest() != digest:
            raise Blocked("The saved plan changed during review.")
        if not confirm(digest):
            raise Blocked("Explicit approval was not given.")
        if profile_identity(profile) != (account, principal):
            raise Blocked(f"Profile {profile} changed AWS account or principal after review.")
        check_account_plan(profile, account)
        if hashlib.sha256(plan.read_bytes()).hexdigest() != digest:
            raise Blocked("The saved plan changed after review.")
        command(
            ["terraform", "apply", "-input=false", "-no-color", "-lock-timeout=30s",
             f"-state={state}", str(plan)],
            profile=profile,
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", default="default", help="AWS CLI profile (default: %(default)s)")
    parser.add_argument("--account-id", help="Require the profile to resolve to this AWS account")
    args = parser.parse_args()

    os.umask(0o077)
    try:
        deploy(args.profile, args.account_id)
    except (Blocked, subprocess.CalledProcessError, OSError, EOFError, KeyboardInterrupt) as error:
        print(f"Deployment stopped: {error or 'interrupted'}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
