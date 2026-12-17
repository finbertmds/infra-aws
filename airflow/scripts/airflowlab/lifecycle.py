"""Lab lifecycle: start / stop / status of a time-boxed Airflow lab session.

Reused from the TiDB lab (tidb/scripts/tidblab/lifecycle.py); only the service
step differs (airflow-lab-services instead of TiUP). Design (docs/architecture.md):
- A session has an id, a deadline and a one-time EventBridge Scheduler schedule that
  runs the SSM Automation stop document at the deadline.
- `start` creates and confirms the schedule BEFORE starting EC2; a repeated `start`
  during an active session reuses its deadline (never extends it).
- `stop` runs the same Automation document (fallback: StopInstances), waits until
  every instance is stopped, and only then deletes the schedule.
- Session state and an operator lock live in SSM Parameter Store. The lock is
  created with put-parameter without --overwrite, which is atomic.
"""

from __future__ import annotations

import argparse
import datetime as _dt
import getpass
import json
import os
import secrets
import socket
from typing import Dict, List, Optional

from . import common

TIME_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
MANUAL_SESSION = "manual"
ACTIVE = "active"
ENDED = "ended"
SCHEDULER_TARGET_ARN = "arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution"
DEFAULT_LOCK_TTL = 3600
LOCK_RETRY_INTERVAL = 5
MIN_SESSION_MINUTES = 5
# A session this close to its deadline is about to be auto-stopped: do not start it.
DEADLINE_MARGIN_SECONDS = 120
AUTOMATION_OK = {"Success", "CompletedWithSuccess"}
AUTOMATION_TERMINAL = AUTOMATION_OK | {
    "Failed",
    "TimedOut",
    "Cancelled",
    "CompletedWithFailure",
    "Rejected",
    "Exited",
}
NOT_DEPLOYED_EXIT = 3
# A restart is healthy within minutes; the first start builds the image and migrates the DB.
HEALTH_WAIT_SECONDS = 900


# --- small helpers -------------------------------------------------------------------


def lc(cfg: dict) -> dict:
    return cfg["lifecycle"]


def fmt_time(ts: float) -> str:
    return _dt.datetime.fromtimestamp(int(ts), tz=_dt.timezone.utc).strftime(TIME_FORMAT)


def parse_time(text: str) -> Optional[float]:
    try:
        return _dt.datetime.strptime(text, TIME_FORMAT).replace(tzinfo=_dt.timezone.utc).timestamp()
    except (TypeError, ValueError):
        return None


def fmt_duration(seconds: float) -> str:
    seconds = max(0, int(seconds))
    hours, rest = divmod(seconds, 3600)
    return f"{hours}h{rest // 60:02d}m"


def new_session_id() -> str:
    stamp = _dt.datetime.fromtimestamp(common.now(), tz=_dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    return f"{stamp}-{secrets.token_hex(3)}"


def schedule_name(cfg: dict, session_id: str) -> str:
    prefix = lc(cfg).get("schedule_name_prefix") or f"{cfg['name']}-stop-"
    return f"{prefix}{session_id}"[:64]


class Budget:
    """Overall --timeout shared by every wait of one command."""

    def __init__(self, seconds: float):
        self.end = common.now() + seconds

    def remaining(self, floor: float = 1) -> float:
        return max(floor, self.end - common.now())


# --- SSM parameters: session state and lock ----------------------------------------


def get_parameter(cfg: dict, name: str) -> Optional[str]:
    try:
        data = common.aws(cfg, "ssm", "get-parameter", "--name", name) or {}
    except common.AwsCliError as exc:
        if exc.error_code == "ParameterNotFound":
            return None
        raise
    return data.get("Parameter", {}).get("Value")


def read_json_parameter(cfg: dict, name: str) -> Optional[dict]:
    value = get_parameter(cfg, name)
    if value is None:
        return None
    try:
        data = json.loads(value)
    except ValueError:
        common.log(f"WARNING: parameter {name} is not JSON; ignoring it")
        return None
    return data if isinstance(data, dict) else None


def read_session(cfg: dict) -> Optional[dict]:
    return read_json_parameter(cfg, lc(cfg)["session_parameter_name"])


def write_session(cfg: dict, session: dict) -> None:
    common.aws(
        cfg,
        "ssm",
        "put-parameter",
        "--name",
        lc(cfg)["session_parameter_name"],
        "--type",
        "String",
        "--overwrite",
        "--value",
        json.dumps(session, sort_keys=True),
    )


def session_is_active(session: Optional[dict], at: float) -> bool:
    if not session or session.get("state") != ACTIVE:
        return False
    deadline = parse_time(session.get("deadline", ""))
    return deadline is not None and deadline > at


class LockHeld(common.LabError):
    def __init__(self, holder: dict):
        super().__init__(
            "another lab.py command holds the lock: "
            + ", ".join(f"{k}={holder.get(k)}" for k in ("command", "owner", "host", "pid", "acquired_at")),
            common.EXIT_PRECONDITION,
        )


class Lock:
    """Atomic lock in SSM Parameter Store (put-parameter without --overwrite)."""

    def __init__(self, cfg: dict, command: str, wait_seconds: float):
        self.cfg = cfg
        self.name = lc(cfg)["lock_parameter_name"]
        self.ttl = float(lc(cfg).get("lock_ttl_seconds") or DEFAULT_LOCK_TTL)
        self.command = command
        self.wait_seconds = wait_seconds
        self.token = secrets.token_hex(8)
        self.held = False

    def _value(self) -> str:
        return json.dumps(
            {
                "owner": _user(),
                "host": socket.gethostname(),
                "pid": os.getpid(),
                "command": self.command,
                "token": self.token,
                "acquired_at": fmt_time(common.now()),
            },
            sort_keys=True,
        )

    def _try_put(self) -> bool:
        try:
            common.aws(
                self.cfg, "ssm", "put-parameter", "--name", self.name, "--type", "String", "--value", self._value()
            )
            return True
        except common.AwsCliError as exc:
            if exc.error_code == "ParameterAlreadyExists":
                return False
            raise

    def _break_if_stale(self) -> Optional[dict]:
        """Return the current holder, deleting the lock first if it is stale."""
        raw = get_parameter(self.cfg, self.name)
        if raw is None:
            return None  # released meanwhile; try again
        try:
            holder = json.loads(raw)
        except ValueError:
            holder = None
        if not isinstance(holder, dict):
            holder = {"owner": "?", "acquired_at": None}  # unreadable lock counts as stale
        acquired = parse_time(holder.get("acquired_at") or "")
        if acquired is None or common.now() - acquired > self.ttl:
            common.log(
                f"WARNING: breaking stale lock {self.name} held by {holder.get('owner')}@{holder.get('host')} "
                f"since {holder.get('acquired_at')} (older than {int(self.ttl)}s)"
            )
            _delete_parameter(self.cfg, self.name)
            return None
        return holder

    def acquire(self) -> "Lock":
        end = common.now() + self.wait_seconds
        while True:
            if self._try_put():
                self.held = True
                return self
            holder = self._break_if_stale()
            if holder is None:
                continue
            if common.now() >= end:
                raise LockHeld(holder)
            common.log(f"lock held by {holder.get('command')} ({holder.get('owner')}@{holder.get('host')}); waiting")
            common.sleep(LOCK_RETRY_INTERVAL)

    def release(self) -> None:
        if not self.held:
            return
        self.held = False
        try:
            holder = read_json_parameter(self.cfg, self.name)
            if holder is not None and holder.get("token") != self.token:
                common.log("WARNING: lock was taken over by another process; not releasing it")
                return
            _delete_parameter(self.cfg, self.name)
        except common.LabError as exc:
            common.log(f"WARNING: could not release lock {self.name}: {exc}")

    def __enter__(self) -> "Lock":
        return self.acquire()

    def __exit__(self, *exc) -> None:
        self.release()


def _user() -> str:
    try:
        return getpass.getuser()
    except Exception:  # noqa: BLE001 - getuser can fail in odd environments
        return "unknown"


def _delete_parameter(cfg: dict, name: str) -> None:
    try:
        common.aws(cfg, "ssm", "delete-parameter", "--name", name)
    except common.AwsCliError as exc:
        if exc.error_code != "ParameterNotFound":
            raise


# --- EventBridge Scheduler --------------------------------------------------------


def schedule_target(cfg: dict, session_id: str) -> dict:
    target_input = {"DocumentName": lc(cfg)["stop_document_name"], "Parameters": {"SessionId": [session_id]}}
    return {
        "Arn": lc(cfg).get("scheduler_target_arn") or SCHEDULER_TARGET_ARN,
        "RoleArn": lc(cfg)["scheduler_role_arn"],
        "Input": json.dumps(target_input),
        "RetryPolicy": {"MaximumRetryAttempts": 10, "MaximumEventAgeInSeconds": 3600},
    }


def at_expression(deadline: float) -> str:
    return "at(" + _dt.datetime.fromtimestamp(int(deadline), tz=_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S") + ")"


def create_schedule(cfg: dict, name: str, session_id: str, deadline: float) -> None:
    common.aws(
        cfg,
        "scheduler",
        "create-schedule",
        "--name",
        name,
        "--group-name",
        lc(cfg)["schedule_group_name"],
        "--schedule-expression",
        at_expression(deadline),
        "--schedule-expression-timezone",
        "UTC",
        "--flexible-time-window",
        json.dumps({"Mode": "OFF"}),
        "--action-after-completion",
        "DELETE",
        "--state",
        "ENABLED",
        "--description",
        f"Auto-stop {cfg['name']} session {session_id}",
        "--target",
        json.dumps(schedule_target(cfg, session_id)),
    )


def get_schedule(cfg: dict, name: str) -> Optional[dict]:
    try:
        return common.aws(
            cfg, "scheduler", "get-schedule", "--name", name, "--group-name", lc(cfg)["schedule_group_name"]
        ) or {}
    except common.AwsCliError as exc:
        if exc.error_code == "ResourceNotFoundException":
            return None
        raise


def delete_schedule(cfg: dict, name: str) -> bool:
    """Delete a schedule; returns False if it was already gone."""
    try:
        common.aws(cfg, "scheduler", "delete-schedule", "--name", name, "--group-name", lc(cfg)["schedule_group_name"])
        return True
    except common.AwsCliError as exc:
        if exc.error_code == "ResourceNotFoundException":
            return False
        raise


def ensure_schedule(cfg: dict, session: dict) -> None:
    """Make sure the session's auto-stop schedule exists and is enabled, or raise."""
    name = session["schedule_name"]
    deadline = parse_time(session["deadline"])
    existing = get_schedule(cfg, name)
    if existing is None:
        common.log(f"creating auto-stop schedule {name} at {session['deadline']}")
        try:
            create_schedule(cfg, name, session["session_id"], deadline)
            existing = get_schedule(cfg, name)
        except common.AwsCliError as exc:
            raise common.LabError(f"could not create the auto-stop schedule; EC2 was NOT started. {exc}") from exc
    if not existing or existing.get("State") != "ENABLED" or existing.get("ScheduleExpression") != at_expression(deadline):
        raise common.LabError(
            f"auto-stop schedule {name} could not be confirmed (got {existing!r}); EC2 was NOT started"
        )


# --- SSM Automation --------------------------------------------------------------


def stop_automation_in_progress(cfg: dict) -> List[str]:
    data = common.aws(
        cfg,
        "ssm",
        "describe-automation-executions",
        "--filters",
        f"Key=DocumentNamePrefix,Values={lc(cfg)['stop_document_name']}",
        "Key=ExecutionStatus,Values=Pending,InProgress,Waiting",
    ) or {}
    return [
        e.get("AutomationExecutionId", "?")
        for e in data.get("AutomationExecutionMetadataList", [])
        if e.get("DocumentName") == lc(cfg)["stop_document_name"]
    ]


def start_stop_automation(cfg: dict, session_id: str) -> str:
    data = common.aws(
        cfg,
        "ssm",
        "start-automation-execution",
        "--document-name",
        lc(cfg)["stop_document_name"],
        "--parameters",
        json.dumps({"SessionId": [session_id]}),
    ) or {}
    execution_id = data.get("AutomationExecutionId")
    if not execution_id:
        raise common.LabError("start-automation-execution returned no AutomationExecutionId")
    return execution_id


def wait_automation(cfg: dict, execution_id: str, timeout: float, interval: float = 10) -> str:
    """Wait for an automation execution; returns its final status or 'Timeout'."""
    end = common.now() + timeout
    while True:
        data = common.aws(cfg, "ssm", "get-automation-execution", "--automation-execution-id", execution_id) or {}
        status = data.get("AutomationExecution", {}).get("AutomationExecutionStatus", "Pending")
        if status in AUTOMATION_TERMINAL:
            return status
        if common.now() >= end:
            return "Timeout"
        common.sleep(interval)


# --- start -----------------------------------------------------------------------


def plan_session(cfg: dict, current: Optional[dict], duration_minutes: Optional[int]) -> dict:
    """Return the session to use: the active one (unchanged) or a new one."""
    t = common.now()
    if session_is_active(current, t):
        remaining = parse_time(current["deadline"]) - t
        if remaining < DEADLINE_MARGIN_SECONDS:
            raise common.LabError(
                f"session {current['session_id']} reaches its deadline in {int(remaining)}s and is about to be "
                "stopped; wait until `status` shows all nodes stopped, then run start again",
                common.EXIT_PRECONDITION,
            )
        if duration_minutes is not None:
            common.log("--duration-minutes ignored: a session is already active and is never extended")
        common.log(
            f"reusing active session {current['session_id']}; auto-stop stays at {current['deadline']} "
            f"({fmt_duration(remaining)} left, not extended)"
        )
        return dict(current)
    minutes = duration_minutes if duration_minutes is not None else int(lc(cfg)["session_duration_minutes"])
    session_id = new_session_id()
    return {
        "session_id": session_id,
        "started_at": fmt_time(t),
        "deadline": fmt_time(t + minutes * 60),
        "duration_minutes": minutes,
        "schedule_name": schedule_name(cfg, session_id),
        "state": ACTIVE,
    }


def wait_not_stopping(cfg: dict, ids: List[str], budget: Budget) -> Dict[str, str]:
    """Wait until no instance is in a transitional stop state; return the states."""
    states: Dict[str, str] = {}

    def check() -> bool:
        states.update(common.instance_states(cfg, ids))
        busy = sorted(i for i, s in states.items() if s in ("stopping", "shutting-down"))
        if busy:
            common.log("waiting for instances to finish stopping: " + ", ".join(busy))
        return not busy

    common.wait_until(check, budget.remaining(), 10, "instances to finish stopping")
    return states


def start_services(cfg: dict, timeout: float) -> int:
    """Start airflow.service on the node and wait until the Web UI answers."""
    script = common.SERVICES_SCRIPT
    health_wait = max(60, min(HEALTH_WAIT_SECONDS, int(timeout) - 60))
    command = (
        f"if [ -x {script} ]; then {script} start --timeout {health_wait}; "
        f"else echo 'airflow-lab-services is not installed'; exit {NOT_DEPLOYED_EXIT}; fi"
    )
    result = common.ssm_run(
        cfg, common.control_instance_id(cfg), [command], int(timeout), comment="airflow-lab start"
    )
    if result.ok:
        common.log("Airflow is up (metadatabase and scheduler healthy); open the UI with `python3 scripts/lab.py tunnel`")
        return common.EXIT_OK
    if result.status == "Failed" and result.exit_code == NOT_DEPLOYED_EXIT:
        common.log(
            "ERROR: EC2 is running but Airflow is not installed yet. Right after terraform apply the first-boot "
            "bootstrap (image build, DB migration) needs about 10-15 minutes: wait and run start again. Otherwise check "
            "`python3 scripts/lab.py logs --bootstrap` and run `python3 scripts/lab.py configure`"
        )
        return common.EXIT_ERROR
    common.log(f"ERROR: starting Airflow failed ({result.status}, exit {result.exit_code})")
    for text in (result.stdout, result.stderr):
        if text.strip():
            common.log(text.strip()[-2000:])
    return common.EXIT_ERROR


def cmd_start(cfg: dict, args: argparse.Namespace) -> int:
    configured = int(lc(cfg)["session_duration_minutes"])
    if args.duration_minutes is not None and not MIN_SESSION_MINUTES <= args.duration_minutes <= configured:
        raise common.LabError(
            f"--duration-minutes must be between {MIN_SESSION_MINUTES} and {configured} "
            "(it can only shorten a session, never extend it)",
            common.EXIT_USAGE,
        )
    budget = Budget(args.timeout)
    ids = common.instance_ids(cfg)
    with Lock(cfg, "start", args.lock_wait):
        running = stop_automation_in_progress(cfg)
        if running:
            raise common.LabError(
                f"a stop automation is in progress ({', '.join(running)}); wait for it to finish, then start again",
                common.EXIT_PRECONDITION,
            )
        session = plan_session(cfg, read_session(cfg), args.duration_minutes)
        ensure_schedule(cfg, session)  # raises -> EC2 is never started
        write_session(cfg, session)
        common.log(f"session {session['session_id']}: auto-stop scheduled at {session['deadline']}")
        kept = (
            f"start failed after scheduling; auto-stop schedule {session['schedule_name']} stays at "
            f"{session['deadline']}. Run `python3 scripts/lab.py stop` to stop now."
        )
        try:
            rc = _start_cluster(cfg, ids, budget)
        except common.LabError:
            common.log(kept)
            raise
        if rc != common.EXIT_OK:
            common.log(kept)
        else:
            common.log(f"Airflow lab is up; session {session['session_id']} auto-stops at {session['deadline']}")
        return rc


def _start_cluster(cfg: dict, ids: List[str], budget: Budget) -> int:
    states = wait_not_stopping(cfg, ids, budget)
    to_start = sorted(i for i, s in states.items() if s == "stopped")
    if to_start:
        common.log("starting instances: " + ", ".join(to_start))
        common.aws(cfg, "ec2", "start-instances", "--instance-ids", *to_start)
    common.wait_instance_state(cfg, ids, "running", timeout=budget.remaining())
    common.wait_ssm_online(cfg, ids, timeout=budget.remaining())
    return start_services(cfg, budget.remaining(120))


# --- stop ------------------------------------------------------------------------


def run_stop_procedure(cfg: dict, ids: List[str], session_id: str, budget: Budget) -> None:
    """Run the Automation stop document; fall back to StopInstances when needed."""
    automation_timeout = min(budget.remaining(), int(lc(cfg).get("service_stop_timeout_seconds", 600)) + 900)
    status = "NotStarted"
    try:
        execution_id = start_stop_automation(cfg, session_id)
        common.log(f"stop automation {execution_id} started (SessionId={session_id})")
        status = wait_automation(cfg, execution_id, automation_timeout)
        common.log(f"stop automation {execution_id}: {status}")
    except common.LabError as exc:
        common.log(f"WARNING: stop automation could not run: {exc}")
    states = common.instance_states(cfg, ids)
    not_stopping = sorted(i for i, s in states.items() if s not in ("stopped", "stopping"))
    if status not in AUTOMATION_OK or not_stopping:
        targets = sorted(i for i, s in states.items() if s != "stopped")
        if targets:
            common.log("fallback: stopping instances directly: " + ", ".join(targets))
            common.aws(cfg, "ec2", "stop-instances", "--instance-ids", *targets)


def finish_session(cfg: dict, session: Optional[dict]) -> None:
    """Called only after every instance is confirmed stopped."""
    if not session or session.get("state") == ENDED:
        return
    name = session.get("schedule_name")
    if name:
        if delete_schedule(cfg, name):
            common.log(f"auto-stop schedule {name} deleted")
        else:
            common.log(f"auto-stop schedule {name} was already gone")
    ended = dict(session, state=ENDED, ended_at=fmt_time(common.now()))
    write_session(cfg, ended)
    common.log(f"session {session.get('session_id')} ended")


def cmd_stop(cfg: dict, args: argparse.Namespace) -> int:
    budget = Budget(args.timeout)
    ids = common.instance_ids(cfg)
    with Lock(cfg, "stop", args.lock_wait):
        session = read_session(cfg)
        session_id = session.get("session_id") if session and session.get("state") == ACTIVE else None
        states = common.instance_states(cfg, ids)
        if all(s == "stopped" for s in states.values()):
            finish_session(cfg, session)
            common.log("all instances are already stopped (EBS volumes kept); nothing to do")
            return common.EXIT_OK
        run_stop_procedure(cfg, ids, session_id or MANUAL_SESSION, budget)
        try:
            common.wait_instance_state(cfg, ids, "stopped", timeout=budget.remaining())
        except common.TimeoutError_:
            if session_id:
                common.log(
                    f"not every instance is stopped yet; auto-stop schedule {session.get('schedule_name')} is kept "
                    f"(deadline {session.get('deadline')}). Run stop again or check the EC2 console."
                )
            raise
        finish_session(cfg, session)
        common.log("all instances stopped; EBS data volumes are kept")
        return common.EXIT_OK


# --- status ----------------------------------------------------------------------


def cmd_status(cfg: dict, args: argparse.Namespace) -> int:
    ids = common.instance_ids(cfg)
    states = common.instance_states(cfg, ids)
    online = common.ssm_online(cfg, ids)
    print(f"airflow lab {cfg['name']} ({cfg['region']}, account {cfg['account_id']}, Airflow {cfg['airflow_version']}, image {cfg['airflow_image']})")
    print(f"{'node':<10} {'role':<21} {'instance':<21} {'type':<12} {'state':<10} {'private_ip':<15} ssm")
    for key in common.node_keys(cfg):
        node = cfg["nodes"][key]
        iid = node["instance_id"]
        ping = "online" if online.get(iid) else "-"
        print(
            f"{key:<10} {node['role']:<21} {iid:<21} {node.get('instance_type', '?'):<12} "
            f"{states.get(iid, '?'):<10} {node['private_ip']:<15} {ping}"
        )
    if getattr(args, "health", False):
        control = common.control_instance_id(cfg)
        if states.get(control) == "running" and online.get(control):
            result = common.ssm_run(
                cfg, control, [f"{common.SERVICES_SCRIPT} status"], 60, comment="airflow-lab status"
            )
            text = (result.stdout or result.stderr or "").strip()
            print(text if text else f"airflow: status command {result.status} (exit {result.exit_code})")
        else:
            print("airflow: node not running or SSM offline; no health check")
    _print_session(cfg, read_session(cfg))
    holder = read_json_parameter(cfg, lc(cfg)["lock_parameter_name"])
    if holder:
        print(
            f"lock: held by {holder.get('command')} {holder.get('owner')}@{holder.get('host')} "
            f"pid {holder.get('pid')} since {holder.get('acquired_at')}"
        )
    else:
        print("lock: free")
    return common.EXIT_OK


def _print_session(cfg: dict, session: Optional[dict]) -> None:
    if not session:
        print("session: none")
        return
    t = common.now()
    deadline = parse_time(session.get("deadline", ""))
    if session.get("state") == ACTIVE and deadline is not None:
        left = deadline - t
        timing = f"{fmt_duration(left)} left" if left > 0 else f"deadline passed {fmt_duration(-left)} ago"
    else:
        timing = session.get("state", "?")
    print(
        f"session: {session.get('session_id')} state={session.get('state')} started={session.get('started_at')} "
        f"deadline={session.get('deadline')} ({timing})"
    )
    name = session.get("schedule_name")
    if name and session.get("state") == ACTIVE:
        sched = get_schedule(cfg, name)
        if sched is None:
            print(f"auto-stop schedule: {name} not found (already fired or deleted)")
        else:
            print(f"auto-stop schedule: {name} {sched.get('State')} {sched.get('ScheduleExpression')} UTC")


# --- registration ----------------------------------------------------------------


def register(subparsers) -> None:
    start = subparsers.add_parser(
        "start",
        help="start Airflow in a time-boxed session (auto-stop scheduled first)",
        description="Schedule the AWS-side auto-stop, then start the EC2 instance and Airflow and wait for the Web UI. "
        "Repeating start during an active session never extends its deadline.",
    )
    start.add_argument(
        "--duration-minutes",
        type=int,
        default=None,
        help="shorter session for testing (cannot exceed the configured session_duration_minutes)",
    )
    start.add_argument("--timeout", type=int, default=1800, help="overall wait limit in seconds (default 1800)")
    start.add_argument("--lock-wait", type=int, default=60, help="seconds to wait for the lock (default 60)")
    start.set_defaults(func=cmd_start, mutates=True)

    stop = subparsers.add_parser(
        "stop",
        help="stop Airflow gracefully and the EC2 instance now (EBS kept); safe to repeat",
        description="Run the same stop procedure as the auto-stop, wait until every instance is stopped, "
        "then cancel the session's auto-stop schedule.",
    )
    stop.add_argument("--timeout", type=int, default=1800, help="overall wait limit in seconds (default 1800)")
    stop.add_argument("--lock-wait", type=int, default=120, help="seconds to wait for the lock (default 120)")
    stop.set_defaults(func=cmd_stop, mutates=True)

    status = subparsers.add_parser(
        "status", help="show the node, SSM ping, session deadline, schedule and lock (--health: Airflow too)"
    )
    status.add_argument("--health", action="store_true", help="also run airflow-lab-services status on the node")
    # mutates=True only so the CLI verifies the AWS account; status itself only reads.
    status.set_defaults(func=cmd_status, mutates=True)
