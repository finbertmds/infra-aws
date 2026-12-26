"""purge-parameters: delete the SSM parameters left behind by `terraform destroy`.

The node and lab.py create them at run time (secrets must not enter Terraform
state), so destroy does not remove them. This command runs after destroy, when
`terraform output lab_config` no longer exists: name, region and account come from
the tfvars files (or flags).
"""

from __future__ import annotations

import argparse
import re
from typing import List, Optional

from . import common

PARAMETER_ROOT = "/airbyte-lab"
CLUSTER_TAG = "AirbyteLabCluster"
DELETE_BATCH = 10  # limit of ssm delete-parameters

_ASSIGNMENT = r'^{key}\s*=\s*"([^"]*)"'


# --- configuration without Terraform outputs -----------------------------------------


def _tfvars_value(key: str) -> Optional[str]:
    """Last top-level string assignment, in the order Terraform loads the files."""
    value = None
    files = [common.TERRAFORM_DIR / "terraform.tfvars", *sorted(common.TERRAFORM_DIR.glob("*.auto.tfvars"))]
    for path in files:
        if path.is_file():
            found = re.findall(_ASSIGNMENT.format(key=key), path.read_text(encoding="utf-8"), re.M)
            value = found[-1] if found else value
    return value


def _variable_default(key: str) -> Optional[str]:
    text = (common.TERRAFORM_DIR / "variables.tf").read_text(encoding="utf-8")
    block = re.search(rf'^variable "{key}" {{(.*?)^}}', text, re.M | re.S)
    match = re.search(r'^\s*default\s*=\s*"([^"]*)"', block.group(1), re.M) if block else None
    return match.group(1) if match else None


def load_config(args: argparse.Namespace) -> dict:
    cfg = {
        "name": args.name or _tfvars_value("name") or _variable_default("name"),
        "region": args.region or _tfvars_value("region") or _variable_default("region"),
        "account_id": args.account_id or _tfvars_value("account_id"),
    }
    if not re.fullmatch(r"[0-9]{12}", cfg["account_id"] or ""):
        raise common.LabError(
            "account_id not found in terraform/*.auto.tfvars; pass --account-id", common.EXIT_PRECONDITION
        )
    # The name becomes part of the path that is deleted: never empty, never with a slash.
    if not re.fullmatch(r"[a-z][a-z0-9-]*", cfg["name"] or ""):
        raise common.LabError(f"invalid lab name {cfg['name']!r}; pass --name", common.EXIT_PRECONDITION)
    if not cfg["region"]:
        raise common.LabError("region not found; pass --region", common.EXIT_PRECONDITION)
    return cfg


# --- AWS ------------------------------------------------------------------------------


def remaining_resources(cfg: dict) -> List[str]:
    """EC2 instances and EBS volumes of this lab that still exist."""
    tag = f"Name=tag:{CLUSTER_TAG},Values={cfg['name']}"
    instances = common.aws(
        cfg, "ec2", "describe-instances", "--filters", tag,
        "Name=instance-state-name,Values=pending,running,stopping,stopped",
        "--query", "Reservations[].Instances[].InstanceId",
    ) or []
    volumes = common.aws(cfg, "ec2", "describe-volumes", "--filters", tag, "--query", "Volumes[].VolumeId") or []
    return [*instances, *volumes]


def list_parameters(cfg: dict) -> List[str]:
    """Names only; values are never requested in decrypted form nor printed."""
    path = f"{PARAMETER_ROOT}/{cfg['name']}"
    names = common.aws(
        cfg, "ssm", "get-parameters-by-path", "--path", path, "--recursive", "--query", "Parameters[].Name"
    ) or []
    return sorted(n for n in names if n.startswith(f"{path}/"))


def cmd_purge(cfg: dict, args: argparse.Namespace) -> int:
    path = f"{PARAMETER_ROOT}/{cfg['name']}"
    left = remaining_resources(cfg)
    if left and not args.dry_run:
        raise common.LabError(
            f"lab {cfg['name']} still has resources in {cfg['region']}: {', '.join(left)}. "
            "Run terraform destroy first; nothing was deleted.",
            common.EXIT_PRECONDITION,
        )
    names = list_parameters(cfg)
    if not names:
        common.log(f"no parameters under {path} in {cfg['region']} (account {cfg['account_id']}); nothing to do")
        return common.EXIT_OK
    print(f"Parameters under {path} in {cfg['region']} (account {cfg['account_id']}):")
    for name in names:
        print(f"  {name}")
    if args.dry_run:
        if left:
            common.log(f"note: resources still exist ({', '.join(left)}); a real run would refuse")
        common.log(f"dry run: {len(names)} parameter(s) would be deleted")
        return common.EXIT_OK
    if not args.yes:
        try:
            answer = input(f"Permanently delete these {len(names)} parameter(s)? Type {cfg['name']} to confirm: ")
        except EOFError:
            answer = ""
        if answer.strip() != cfg["name"]:
            common.log("not confirmed; nothing was deleted")
            return common.EXIT_PRECONDITION
    failed: List[str] = []
    for i in range(0, len(names), DELETE_BATCH):
        batch = names[i : i + DELETE_BATCH]
        result = common.aws(cfg, "ssm", "delete-parameters", "--names", *batch) or {}
        failed += [n for n in batch if n not in result.get("DeletedParameters", [])]
    common.log(f"deleted {len(names) - len(failed)} of {len(names)} parameter(s)")
    if failed:
        raise common.LabError(f"not deleted: {', '.join(failed)}")
    return common.EXIT_OK


def register(subparsers) -> None:
    purge = subparsers.add_parser(
        "purge-parameters",
        help="after terraform destroy: delete the SSM parameters it leaves behind",
        description="Delete every SSM parameter under /airbyte-lab/<name> (credentials/secrets, session, lock). "
        "Refuses while EC2 instances or volumes of the lab exist. Asks for confirmation; cannot be undone.",
    )
    purge.add_argument("--dry-run", action="store_true", help="only list the parameters")
    purge.add_argument("--yes", action="store_true", help="skip the confirmation prompt")
    purge.add_argument("--name", help="lab name (default: tfvars, then variables.tf)")
    purge.add_argument("--region", help="AWS region (default: tfvars, then variables.tf)")
    purge.add_argument("--account-id", help="expected AWS account (default: tfvars)")
    purge.set_defaults(func=cmd_purge, mutates=True, load_config=load_config)
