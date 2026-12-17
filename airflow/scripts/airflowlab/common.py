"""Shared helpers: configuration, AWS CLI calls, EC2/SSM waits and SSM Run Command.

Adapted from the TiDB lab (tidb/scripts/tidblab/common.py). Contract of the
configuration: docs/architecture.md ("Contract lab_config"). Tests replace RUNNER,
now() and sleep().
"""

from __future__ import annotations

import datetime as _dt
import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional

LAB_DIR = Path(__file__).resolve().parents[2]
TERRAFORM_DIR = LAB_DIR / "terraform"
SERVICES_SCRIPT = "/usr/local/bin/airflow-lab-services"
CONFIG_ENV = "AIRFLOW_LAB_CONFIG"

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_USAGE = 2
EXIT_PRECONDITION = 3
EXIT_TIMEOUT = 4

REQUIRED_KEYS = (
    "schema_version",
    "account_id",
    "region",
    "name",
    "airflow_version",
    "airflow_image",
    "control_node",
    "nodes",
    "ports",
    "lifecycle",
)
SSM_TERMINAL = {"Success", "Failed", "Cancelled", "TimedOut", "DeliveryTimedOut", "Undeliverable", "Terminated"}


class LabError(Exception):
    def __init__(self, message: str, exit_code: int = EXIT_ERROR):
        super().__init__(message)
        self.exit_code = exit_code


class AwsCliError(LabError):
    def __init__(self, argv: List[str], returncode: int, stderr: str):
        match = re.search(r"An error occurred \(([A-Za-z0-9.]+)\)", stderr or "")
        self.error_code = match.group(1) if match else None
        self.returncode = returncode
        self.stderr = (stderr or "").strip()
        command = " ".join(argv[:3])
        super().__init__(f"{command} failed ({self.error_code or returncode}): {self.stderr}")


class TimeoutError_(LabError):
    def __init__(self, message: str):
        super().__init__(message, EXIT_TIMEOUT)


@dataclass
class SsmResult:
    status: str
    exit_code: int
    stdout: str
    stderr: str

    @property
    def ok(self) -> bool:
        return self.status == "Success" and self.exit_code == 0


def _default_runner(argv: List[str], timeout: float) -> subprocess.CompletedProcess:
    return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)


RUNNER: Callable[[List[str], float], subprocess.CompletedProcess] = _default_runner


def now() -> float:
    return time.time()


def sleep(seconds: float) -> None:
    time.sleep(seconds)


def utcnow() -> _dt.datetime:
    return _dt.datetime.fromtimestamp(now(), tz=_dt.timezone.utc)


def log(msg: str) -> None:
    stamp = utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"[{stamp}] {msg}", file=sys.stderr, flush=True)


def run(argv: List[str], timeout: float = 120) -> subprocess.CompletedProcess:
    try:
        return RUNNER(list(argv), timeout)
    except subprocess.TimeoutExpired as exc:
        raise TimeoutError_(f"{' '.join(argv[:3])} timed out after {timeout}s") from exc
    except FileNotFoundError as exc:
        raise LabError(f"executable not found: {argv[0]}") from exc


# --- configuration -----------------------------------------------------------------


def validate_config(cfg: dict) -> dict:
    if not isinstance(cfg, dict):
        raise LabError("lab_config must be a JSON object")
    missing = [key for key in REQUIRED_KEYS if key not in cfg]
    if missing:
        raise LabError(f"lab_config is missing keys: {', '.join(missing)}")
    if cfg["schema_version"] != 1:
        raise LabError(f"unsupported lab_config schema_version {cfg['schema_version']}")
    if not re.fullmatch(r"[0-9]{12}", str(cfg["account_id"])):
        raise LabError("lab_config.account_id must have 12 digits")
    if cfg["control_node"] not in cfg["nodes"]:
        raise LabError(f"control node {cfg['control_node']} is not in lab_config.nodes")
    for key, node in cfg["nodes"].items():
        for field in ("role", "instance_id", "private_ip"):
            if not node.get(field):
                raise LabError(f"node {key} has no {field}")
    return cfg


def load_config(path: Optional[str] = None) -> dict:
    source = path or os.environ.get(CONFIG_ENV)
    if source:
        try:
            cfg = json.loads(Path(source).read_text())
        except (OSError, ValueError) as exc:
            raise LabError(f"cannot read lab config {source}: {exc}") from exc
        return validate_config(cfg)
    proc = run(["terraform", f"-chdir={TERRAFORM_DIR}", "output", "-json", "lab_config"], timeout=120)
    if proc.returncode != 0:
        raise LabError(
            "cannot read `terraform output -json lab_config`; run terraform apply first "
            f"or pass --config.\n{proc.stderr.strip()}",
            EXIT_PRECONDITION,
        )
    try:
        cfg = json.loads(proc.stdout)
    except ValueError as exc:
        raise LabError(f"terraform output is not JSON: {exc}") from exc
    return validate_config(cfg)


# --- AWS CLI -----------------------------------------------------------------------


def aws(cfg: dict, service: str, operation: str, *args: str, parse: bool = True, timeout: float = 120):
    argv = ["aws", service, operation, *args, "--region", cfg["region"], "--output", "json"]
    proc = run(argv, timeout=timeout)
    if proc.returncode != 0:
        raise AwsCliError(argv, proc.returncode, proc.stderr)
    if not parse:
        return proc.stdout
    text = (proc.stdout or "").strip()
    if not text:
        return None
    try:
        return json.loads(text)
    except ValueError as exc:
        raise LabError(f"aws {service} {operation} returned invalid JSON: {exc}") from exc


def verify_account(cfg: dict) -> str:
    ident = aws(cfg, "sts", "get-caller-identity") or {}
    account = ident.get("Account")
    if account != str(cfg["account_id"]):
        raise LabError(
            f"AWS credentials belong to account {account}, expected {cfg['account_id']}",
            EXIT_PRECONDITION,
        )
    return ident.get("Arn", "")


# --- nodes -------------------------------------------------------------------------


def _node_sort_key(key: str):
    role, _, index = key.rpartition("-")
    return (role, int(index) if index.isdigit() else 0, key)


def node_keys(cfg: dict, role: Optional[str] = None) -> List[str]:
    keys = [k for k, n in cfg["nodes"].items() if role is None or n["role"] == role]
    return sorted(keys, key=_node_sort_key)


def instance_ids(cfg: dict, roles: Optional[Iterable[str]] = None) -> List[str]:
    wanted = set(roles) if roles is not None else None
    return [
        cfg["nodes"][k]["instance_id"]
        for k in node_keys(cfg)
        if wanted is None or cfg["nodes"][k]["role"] in wanted
    ]


def control_instance_id(cfg: dict) -> str:
    return cfg["nodes"][cfg["control_node"]]["instance_id"]


# --- EC2 / SSM waits ---------------------------------------------------------------


def instance_states(cfg: dict, ids: List[str]) -> Dict[str, str]:
    if not ids:
        return {}
    data = aws(cfg, "ec2", "describe-instances", "--instance-ids", *ids) or {}
    states = {}
    for reservation in data.get("Reservations", []):
        for inst in reservation.get("Instances", []):
            states[inst["InstanceId"]] = inst["State"]["Name"]
    missing = [i for i in ids if i not in states]
    if missing:
        raise LabError(f"instances not found: {', '.join(missing)}")
    return states


def wait_until(check: Callable[[], bool], timeout: float, interval: float, what: str) -> None:
    deadline = now() + timeout
    while True:
        if check():
            return
        if now() >= deadline:
            raise TimeoutError_(f"timed out after {int(timeout)}s waiting for {what}")
        sleep(interval)


def wait_instance_state(cfg: dict, ids: List[str], state: str, timeout: float = 600, interval: float = 10) -> None:
    def check() -> bool:
        states = instance_states(cfg, ids)
        pending = {i: s for i, s in states.items() if s != state}
        if pending:
            log(f"waiting for {state}: " + ", ".join(f"{i}={s}" for i, s in sorted(pending.items())))
        return not pending

    wait_until(check, timeout, interval, f"instances to be {state}")


def ssm_online(cfg: dict, ids: List[str]) -> Dict[str, bool]:
    if not ids:
        return {}
    data = aws(
        cfg,
        "ssm",
        "describe-instance-information",
        "--filters",
        f"Key=InstanceIds,Values={','.join(ids)}",
    ) or {}
    online = {i: False for i in ids}
    for info in data.get("InstanceInformationList", []):
        if info.get("InstanceId") in online:
            online[info["InstanceId"]] = info.get("PingStatus") == "Online"
    return online


def wait_ssm_online(cfg: dict, ids: List[str], timeout: float = 600, interval: float = 10) -> None:
    def check() -> bool:
        offline = [i for i, ok in ssm_online(cfg, ids).items() if not ok]
        if offline:
            log("waiting for SSM agent: " + ", ".join(sorted(offline)))
        return not offline

    wait_until(check, timeout, interval, "SSM agents to come online")


# --- SSM Run Command ---------------------------------------------------------------


def ssm_run(
    cfg: dict,
    instance_id: str,
    commands: List[str],
    timeout_seconds: int,
    comment: str = "",
    poll_interval: float = 3,
    document_name: str = "AWS-RunShellScript",
) -> SsmResult:
    """Run shell commands (or a Command document) on one instance and wait for the result.

    With the default document the commands run through AWS-RunShellScript. With
    another document_name (the Terraform-managed configure document) commands
    must be empty and the document runs with its own content.
    Returns the result even when the command fails; raises only when the command
    cannot be sent or does not finish within timeout_seconds plus a grace period.
    """
    if document_name == "AWS-RunShellScript":
        params = json.dumps({"commands": list(commands), "executionTimeout": [str(int(timeout_seconds))]})
    else:
        if commands:
            raise LabError(f"document {document_name} takes no commands")
        params = json.dumps({})
    args = [
        "--document-name",
        document_name,
        "--instance-ids",
        instance_id,
        "--parameters",
        params,
        "--timeout-seconds",
        str(max(30, min(int(timeout_seconds), 2592000))),
    ]
    if comment:
        args += ["--comment", comment[:100]]
    sent = aws(cfg, "ssm", "send-command", *args) or {}
    command_id = sent.get("Command", {}).get("CommandId")
    if not command_id:
        raise LabError("ssm send-command returned no CommandId")

    deadline = now() + timeout_seconds + 120
    while True:
        try:
            inv = aws(
                cfg,
                "ssm",
                "get-command-invocation",
                "--command-id",
                command_id,
                "--instance-id",
                instance_id,
            ) or {}
        except AwsCliError as exc:
            if exc.error_code != "InvocationDoesNotExist":
                raise
            inv = {"Status": "Pending"}
        status = inv.get("Status", "Pending")
        if status in SSM_TERMINAL:
            return SsmResult(
                status=status,
                exit_code=int(inv.get("ResponseCode", -1)),
                stdout=inv.get("StandardOutputContent", ""),
                stderr=inv.get("StandardErrorContent", ""),
            )
        if now() >= deadline:
            raise TimeoutError_(f"SSM command {command_id} on {instance_id} did not finish ({status})")
        sleep(poll_interval)
