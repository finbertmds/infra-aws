"""Tests for scripts/airflowlab/lifecycle.py against an in-memory fake AWS CLI.

Adapted from the TiDB lab tests. Run from airflow/: python3 -m unittest discover -s tests -t .
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as _dt
import io
import json
import re
import subprocess
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

from scripts.airflowlab import common, lifecycle

TEMPLATE = Path(__file__).resolve().parents[1] / "terraform" / "templates" / "stop-automation.yaml.tftpl"
T0 = 1_800_000_000.0  # 2027-01-15T08:00:00Z

IDS = {"airflow-1": "i-0000000000airflow1"}


def make_cfg() -> dict:
    return {
        "schema_version": 1,
        "account_id": "123456789012",
        "region": "ap-southeast-2",
        "name": "airflow-lab",
        "airflow_version": "3.2.2",
        "airflow_image": "airflow-lab:3.2.2-0123456789ab",
        "control_node": "airflow-1",
        "nodes": {
            key: {"role": "airflow-compose", "instance_id": iid, "private_ip": f"10.45.1.{n}", "instance_type": "m6i.large"}
            for n, (key, iid) in enumerate(IDS.items(), start=10)
        },
        "ports": {"web": 8080},
        "dags_bucket": "airflow-lab-dags-123456789012-ap-southeast-2",
        "secrets_parameter_prefix": "/airflow-lab/airflow-lab/secrets",
        "lifecycle": {
            "session_duration_minutes": 240,
            "service_stop_timeout_seconds": 600,
            "stop_document_name": "airflow-lab-stop",
            "configure_document_name": "airflow-lab-configure",
            "schedule_group_name": "airflow-lab-sessions",
            "schedule_name_prefix": "airflow-lab-stop-",
            "scheduler_target_arn": "arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution",
            "scheduler_role_arn": "arn:aws:iam::123456789012:role/airflow-lab-session-scheduler",
            "automation_role_arn": "arn:aws:iam::123456789012:role/airflow-lab-stop-automation",
            "session_parameter_name": "/airflow-lab/airflow-lab/session",
            "lock_parameter_name": "/airflow-lab/airflow-lab/lock",
            "lock_ttl_seconds": 3600,
        },
    }


class Clock:
    def __init__(self, t: float = T0):
        self.t = t

    def now(self) -> float:
        return self.t

    def sleep(self, seconds: float) -> None:
        self.t += max(seconds, 0.001)


def _parse_opts(args):
    opts, key = {}, None
    for item in args:
        if item.startswith("--"):
            key = item[2:]
            opts[key] = []
        elif key is not None:
            opts[key].append(item)
    return opts


class FakeAws:
    """Dict-backed stand-in for the AWS CLI, installed as common.RUNNER."""

    TRANSITION = 30  # seconds for pending->running and stopping->stopped

    def __init__(self, clock: Clock):
        self.clock = clock
        self.instances = {iid: {"state": "stopped", "target": None, "at": 0.0} for iid in IDS.values()}
        self.params = {}
        self.schedules = {}
        self.executions = {}
        self.commands = {}
        self.calls = []
        self.fail = {}  # (service, op) -> error code
        self.ssm_online = True
        self.service_rc = 0
        self.automation_mode = "success"  # success | fail | hang
        self.stuck_stopping = False
        self.on_delete_schedule = []

    # -- plumbing --------------------------------------------------------------------
    def __call__(self, argv, timeout):
        assert argv[0] == "aws" and argv[-4:-2] == ["--region", "ap-southeast-2"], argv
        service, op, args = argv[1], argv[2], argv[3:-4]
        self.calls.append((service, op))
        if (service, op) in self.fail:
            return self._error(self.fail[(service, op)], op)
        handler = getattr(self, f"{service}_{op}".replace("-", "_"))
        try:
            result = handler(_parse_opts(args))
        except _AwsError as exc:
            return self._error(exc.code, op)
        return subprocess.CompletedProcess(argv, 0, json.dumps(result) if result is not None else "", "")

    @staticmethod
    def _error(code, op):
        return subprocess.CompletedProcess([], 254, "", f"An error occurred ({code}) when calling the {op} operation: fake")

    def ops(self):
        return [f"{s}:{o}" for s, o in self.calls]

    def index(self, op):
        return self.ops().index(op)

    def count(self, op):
        return self.ops().count(op)

    # -- EC2 -------------------------------------------------------------------------
    def resolve(self):
        for inst in self.instances.values():
            if inst["target"] and self.clock.now() >= inst["at"]:
                if inst["target"] == "stopped" and self.stuck_stopping:
                    continue
                inst["state"], inst["target"] = inst["target"], None
        return {iid: inst["state"] for iid, inst in self.instances.items()}

    def begin_stop(self, iid):
        inst = self.instances[iid]
        if inst["state"] in ("running", "pending"):
            inst.update(state="stopping", target="stopped", at=self.clock.now() + self.TRANSITION)

    def ec2_describe_instances(self, o):
        states = self.resolve()
        ids = o["instance-ids"]
        return {"Reservations": [{"Instances": [{"InstanceId": i, "State": {"Name": states[i]}} for i in ids]}]}

    def ec2_start_instances(self, o):
        self.resolve()
        for iid in o["instance-ids"]:
            inst = self.instances[iid]
            if inst["state"] not in ("stopped", "running", "pending"):
                raise _AwsError("IncorrectInstanceState")
            if inst["state"] == "stopped":
                inst.update(state="pending", target="running", at=self.clock.now() + self.TRANSITION)
        return {"StartingInstances": []}

    def ec2_stop_instances(self, o):
        self.resolve()
        for iid in o["instance-ids"]:
            self.begin_stop(iid)
        return {"StoppingInstances": []}

    # -- SSM parameters ----------------------------------------------------------------
    def ssm_put_parameter(self, o):
        name = o["name"][0]
        if name in self.params and "overwrite" not in o:
            raise _AwsError("ParameterAlreadyExists")
        self.params[name] = o["value"][0]
        return {"Version": 1}

    def ssm_get_parameter(self, o):
        name = o["name"][0]
        if name not in self.params:
            raise _AwsError("ParameterNotFound")
        return {"Parameter": {"Name": name, "Value": self.params[name]}}

    def ssm_delete_parameter(self, o):
        if self.params.pop(o["name"][0], None) is None:
            raise _AwsError("ParameterNotFound")
        return None

    # -- SSM run command / agents ----------------------------------------------------
    def ssm_describe_instance_information(self, o):
        ids = o["filters"][0].split("Values=", 1)[1].split(",")
        states = self.resolve()
        return {
            "InstanceInformationList": [
                {"InstanceId": i, "PingStatus": "Online" if self.ssm_online and states[i] == "running" else "ConnectionLost"}
                for i in ids
            ]
        }

    def ssm_send_command(self, o):
        cid = f"cmd-{len(self.commands) + 1}"
        self.commands[cid] = {"document": o["document-name"][0], "commands": json.loads(o["parameters"][0]).get("commands", [])}
        return {"Command": {"CommandId": cid}}

    def ssm_get_command_invocation(self, o):
        rc = self.service_rc
        return {"Status": "Success" if rc == 0 else "Failed", "ResponseCode": rc, "StandardOutputContent": "", "StandardErrorContent": ""}

    # -- SSM automation ----------------------------------------------------------------
    def ssm_start_automation_execution(self, o):
        params = json.loads(o["parameters"][0])
        eid = f"exec-{len(self.executions) + 1}"
        self.executions[eid] = {"session": params["SessionId"][0], "mode": self.automation_mode, "at": self.clock.now() + 60}
        if self.automation_mode == "success":
            self.resolve()
            for iid in self.instances:
                self.begin_stop(iid)
        return {"AutomationExecutionId": eid}

    def ssm_get_automation_execution(self, o):
        ex = self.executions[o["automation-execution-id"][0]]
        if ex["mode"] == "fail":
            status = "Failed"
        elif ex["mode"] == "hang" or self.clock.now() < ex["at"]:
            status = "InProgress"
        else:
            status = "Success"
        return {"AutomationExecution": {"AutomationExecutionStatus": status}}

    def ssm_describe_automation_executions(self, o):
        running = [
            {"AutomationExecutionId": eid, "DocumentName": "airflow-lab-stop"}
            for eid, ex in self.executions.items()
            if ex.get("external")
        ]
        return {"AutomationExecutionMetadataList": running}

    # -- Scheduler -------------------------------------------------------------------
    def scheduler_create_schedule(self, o):
        name = o["name"][0]
        if name in self.schedules:
            raise _AwsError("ConflictException")
        self.schedules[name] = {
            "Name": name,
            "GroupName": o["group-name"][0],
            "ScheduleExpression": o["schedule-expression"][0],
            "ScheduleExpressionTimezone": o["schedule-expression-timezone"][0],
            "FlexibleTimeWindow": json.loads(o["flexible-time-window"][0]),
            "ActionAfterCompletion": o["action-after-completion"][0],
            "State": o["state"][0],
            "Target": json.loads(o["target"][0]),
        }
        return {"ScheduleArn": f"arn:aws:scheduler:ap-southeast-2:123456789012:schedule/x/{name}"}

    def scheduler_get_schedule(self, o):
        name = o["name"][0]
        if name not in self.schedules:
            raise _AwsError("ResourceNotFoundException")
        return self.schedules[name]

    def scheduler_delete_schedule(self, o):
        for hook in self.on_delete_schedule:
            hook()
        if self.schedules.pop(o["name"][0], None) is None:
            raise _AwsError("ResourceNotFoundException")
        return None


class _AwsError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


class LifecycleTestCase(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        self.fake = FakeAws(self.clock)
        self.cfg = make_cfg()
        self.logs = []
        for target, value in (
            ("RUNNER", self.fake),
            ("now", self.clock.now),
            ("sleep", self.clock.sleep),
            ("log", self.logs.append),
        ):
            patcher = mock.patch.object(common, target, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def run_cmd(self, *argv) -> int:
        parser = argparse.ArgumentParser()
        lifecycle.register(parser.add_subparsers(dest="command"))
        args = parser.parse_args(list(argv))
        try:
            return args.func(self.cfg, args)
        except common.LabError as exc:
            self.logs.append(f"ERROR: {exc}")
            return exc.exit_code

    def session(self):
        raw = self.fake.params.get("/airflow-lab/airflow-lab/session")
        return json.loads(raw) if raw else None

    def states(self):
        return set(self.fake.resolve().values())

    def assert_unlocked(self):
        self.assertNotIn("/airflow-lab/airflow-lab/lock", self.fake.params)


class StartTests(LifecycleTestCase):
    def test_start_schedules_before_starting_ec2(self):
        self.assertEqual(self.run_cmd("start"), 0, self.logs)
        f = self.fake
        self.assertLess(f.index("scheduler:create-schedule"), f.index("ec2:start-instances"))
        self.assertLess(f.index("scheduler:get-schedule"), f.index("ec2:start-instances"))
        session_put = [i for i, op in enumerate(f.ops()) if op == "ssm:put-parameter"][1]  # [0] is the lock
        self.assertLess(session_put, f.index("ec2:start-instances"))
        self.assertEqual(self.states(), {"running"})
        session = self.session()
        self.assertEqual(session["state"], "active")
        self.assertEqual(session["deadline"], "2027-01-15T12:00:00Z")
        sched = f.schedules[session["schedule_name"]]
        self.assertEqual(sched["ScheduleExpression"], "at(2027-01-15T12:00:00)")
        self.assertEqual(sched["ScheduleExpressionTimezone"], "UTC")
        self.assertEqual(sched["ActionAfterCompletion"], "DELETE")
        self.assertEqual(sched["FlexibleTimeWindow"], {"Mode": "OFF"})
        self.assertEqual(sched["GroupName"], "airflow-lab-sessions")
        self.assertEqual(sched["Target"]["Arn"], "arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution")
        self.assertEqual(sched["Target"]["RoleArn"], self.cfg["lifecycle"]["scheduler_role_arn"])
        self.assertEqual(
            json.loads(sched["Target"]["Input"]),
            {"DocumentName": "airflow-lab-stop", "Parameters": {"SessionId": [session["session_id"]]}},
        )
        self.assertIn(common.SERVICES_SCRIPT + " start --timeout", f.commands["cmd-1"]["commands"][0])
        self.assertEqual(f.commands["cmd-1"]["document"], "AWS-RunShellScript")
        self.assert_unlocked()

    def test_schedule_failure_never_starts_ec2(self):
        self.fake.fail[("scheduler", "create-schedule")] = "AccessDeniedException"
        self.assertNotEqual(self.run_cmd("start"), 0)
        self.assertNotIn("ec2:start-instances", self.fake.ops())
        self.assertIsNone(self.session())
        self.assertEqual(self.states(), {"stopped"})
        self.assert_unlocked()

    def test_unconfirmed_schedule_never_starts_ec2(self):
        self.fake.fail[("scheduler", "get-schedule")] = "ThrottlingException"
        self.assertNotEqual(self.run_cmd("start"), 0)
        self.assertNotIn("ec2:start-instances", self.fake.ops())
        self.assert_unlocked()

    def test_repeated_start_does_not_extend_session(self):
        self.assertEqual(self.run_cmd("start"), 0)
        first = self.session()
        self.clock.t += 3600
        self.assertEqual(self.run_cmd("start", "--duration-minutes", "200"), 0)
        self.assertEqual(self.session(), first)
        self.assertEqual(self.fake.count("scheduler:create-schedule"), 1)
        self.assertEqual(list(self.fake.schedules), [first["schedule_name"]])

    def test_repeated_start_recreates_missing_schedule_with_same_deadline(self):
        self.assertEqual(self.run_cmd("start"), 0)
        first = self.session()
        self.fake.schedules.clear()
        self.clock.t += 600
        self.assertEqual(self.run_cmd("start"), 0)
        self.assertEqual(self.session(), first)
        self.assertEqual(self.fake.schedules[first["schedule_name"]]["ScheduleExpression"], "at(2027-01-15T12:00:00)")

    def test_start_close_to_deadline_is_refused(self):
        self.assertEqual(self.run_cmd("start"), 0)
        self.clock.t += 240 * 60 - 60
        self.assertEqual(self.run_cmd("start"), 3)
        self.assertEqual(self.fake.count("scheduler:create-schedule"), 1)

    def test_new_session_after_deadline(self):
        self.assertEqual(self.run_cmd("start"), 0)
        first = self.session()
        self.clock.t += 5 * 3600
        for iid in self.fake.instances:  # the auto-stop ran
            self.fake.begin_stop(iid)
        self.fake.schedules.clear()
        self.clock.t += 60
        self.assertEqual(self.run_cmd("start"), 0)
        second = self.session()
        self.assertNotEqual(second["session_id"], first["session_id"])
        started = lifecycle.parse_time(second["started_at"])
        self.assertGreater(started, lifecycle.parse_time(first["deadline"]))
        self.assertEqual(lifecycle.parse_time(second["deadline"]), started + 240 * 60)

    def test_start_failure_after_scheduling_keeps_schedule(self):
        self.fake.ssm_online = False
        self.assertEqual(self.run_cmd("start", "--timeout", "300"), 4)
        session = self.session()
        self.assertEqual(session["state"], "active")
        self.assertIn(session["schedule_name"], self.fake.schedules)
        self.assertTrue(any("stays at" in line for line in self.logs))
        self.assert_unlocked()

    def test_service_failure_keeps_schedule(self):
        self.fake.service_rc = 1
        self.assertEqual(self.run_cmd("start"), 1)
        self.assertIn(self.session()["schedule_name"], self.fake.schedules)

    def test_missing_airflow_install_is_a_start_error_and_keeps_schedule(self):
        self.fake.service_rc = 3
        self.assertEqual(self.run_cmd("start"), 1)
        self.assertTrue(any("configure" in line for line in self.logs))
        self.assertIn(self.session()["schedule_name"], self.fake.schedules)

    def test_health_timeout_on_node_is_a_start_error(self):
        self.fake.service_rc = 4
        self.assertEqual(self.run_cmd("start"), 1)
        self.assertTrue(any("stays at" in line for line in self.logs))

    def test_duration_can_only_shorten(self):
        self.assertEqual(self.run_cmd("start", "--duration-minutes", "241"), 2)
        self.assertEqual(self.run_cmd("start", "--duration-minutes", "1"), 2)
        self.assertNotIn("scheduler:create-schedule", self.fake.ops())
        self.assertEqual(self.run_cmd("start", "--duration-minutes", "20"), 0)
        self.assertEqual(self.session()["deadline"], "2027-01-15T08:20:00Z")

    def test_start_refused_while_stop_automation_runs(self):
        self.fake.executions["exec-x"] = {"external": True, "mode": "hang", "session": "old", "at": 0}
        self.assertEqual(self.run_cmd("start"), 3)
        self.assertNotIn("scheduler:create-schedule", self.fake.ops())
        self.assert_unlocked()

    def test_start_waits_for_stopping_instances(self):
        for inst in self.fake.instances.values():
            inst.update(state="running")
        for iid in self.fake.instances:
            self.fake.begin_stop(iid)
        self.assertEqual(self.run_cmd("start"), 0, self.logs)
        self.assertEqual(self.states(), {"running"})


class StopTests(LifecycleTestCase):
    def start(self):
        self.assertEqual(self.run_cmd("start"), 0, self.logs)
        self.fake.calls.clear()
        return self.session()

    def test_stop_runs_automation_and_deletes_schedule_after_all_stopped(self):
        session = self.start()
        seen = []
        self.fake.on_delete_schedule.append(lambda: seen.append(set(self.fake.resolve().values())))
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertEqual(seen, [{"stopped"}])
        execution = self.fake.executions["exec-1"]
        self.assertEqual(execution["session"], session["session_id"])
        self.assertNotIn("ec2:stop-instances", self.fake.ops())
        self.assertEqual(self.fake.schedules, {})
        self.assertEqual(self.session()["state"], "ended")
        self.assert_unlocked()

    def test_stop_falls_back_when_automation_fails(self):
        self.start()
        self.fake.automation_mode = "fail"
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertIn("ec2:stop-instances", self.fake.ops())
        self.assertEqual(self.states(), {"stopped"})
        self.assertEqual(self.fake.schedules, {})

    def test_stop_falls_back_when_automation_hangs(self):
        self.start()
        self.fake.automation_mode = "hang"
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertIn("ec2:stop-instances", self.fake.ops())
        self.assertEqual(self.states(), {"stopped"})

    def test_stop_falls_back_when_automation_cannot_start(self):
        self.start()
        self.fake.fail[("ssm", "start-automation-execution")] = "AccessDeniedException"
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertIn("ec2:stop-instances", self.fake.ops())

    def test_stop_timeout_keeps_schedule_and_exits_4(self):
        session = self.start()
        self.fake.stuck_stopping = True
        self.assertEqual(self.run_cmd("stop", "--timeout", "600"), 4)
        self.assertIn(session["schedule_name"], self.fake.schedules)
        self.assertNotIn("scheduler:delete-schedule", self.fake.ops())
        self.assertEqual(self.session()["state"], "active")
        self.assert_unlocked()

    def test_stop_is_idempotent(self):
        self.start()
        self.assertEqual(self.run_cmd("stop"), 0)
        ended = self.session()
        self.fake.calls.clear()
        self.assertEqual(self.run_cmd("stop"), 0)
        self.assertEqual(self.session(), ended)
        for op in ("ec2:stop-instances", "ssm:start-automation-execution", "scheduler:delete-schedule"):
            self.assertNotIn(op, self.fake.ops())

    def test_stop_with_no_session_and_stopped_cluster(self):
        self.assertEqual(self.run_cmd("stop"), 0)
        self.assertIsNone(self.session())
        self.assertNotIn("ssm:start-automation-execution", self.fake.ops())
        self.assertTrue(any("already stopped" in line for line in self.logs))
        self.assert_unlocked()

    def test_stop_without_session_uses_manual_marker(self):
        for inst in self.fake.instances.values():
            inst.update(state="running")
        self.assertEqual(self.run_cmd("stop"), 0)
        self.assertEqual(self.fake.executions["exec-1"]["session"], "manual")

    def test_manual_stop_racing_auto_stop(self):
        session = self.start()
        self.clock.t = lifecycle.parse_time(session["deadline"]) + 5
        # The schedule fired: Scheduler deleted it and the automation is stopping EC2.
        del self.fake.schedules[session["schedule_name"]]
        for iid in self.fake.instances:
            self.fake.begin_stop(iid)
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertEqual(self.states(), {"stopped"})
        self.assertEqual(self.session()["state"], "ended")

    def test_schedule_deleted_concurrently_during_stop(self):
        session = self.start()
        self.fake.on_delete_schedule.append(lambda: self.fake.schedules.pop(session["schedule_name"], None))
        self.assertEqual(self.run_cmd("stop"), 0, self.logs)
        self.assertEqual(self.session()["state"], "ended")


class LockTests(LifecycleTestCase):
    def hold_lock(self, age_seconds):
        acquired = _dt.datetime.fromtimestamp(T0 - age_seconds, tz=_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        value = {"owner": "alice", "host": "other", "pid": 1, "command": "start", "token": "x", "acquired_at": acquired}
        self.fake.params["/airflow-lab/airflow-lab/lock"] = json.dumps(value)

    def test_lock_held_blocks_start_and_stop(self):
        self.hold_lock(60)
        self.assertEqual(self.run_cmd("start", "--lock-wait", "30"), 3)
        self.assertNotIn("scheduler:create-schedule", self.fake.ops())
        self.assertNotIn("ec2:start-instances", self.fake.ops())
        self.assertEqual(self.run_cmd("stop", "--lock-wait", "0"), 3)
        self.assertIn("/airflow-lab/airflow-lab/lock", self.fake.params)  # not ours: untouched

    def test_lock_released_while_waiting(self):
        self.hold_lock(60)
        original = self.clock.sleep

        def sleep_then_release(seconds):
            original(seconds)
            self.fake.params.pop("/airflow-lab/airflow-lab/lock", None)

        with mock.patch.object(common, "sleep", sleep_then_release):
            self.assertEqual(self.run_cmd("stop"), 0)

    def test_stale_lock_is_broken(self):
        self.hold_lock(2 * 3600)
        self.assertEqual(self.run_cmd("start"), 0, self.logs)
        self.assertTrue(any("stale lock" in line for line in self.logs))
        self.assert_unlocked()

    def test_unreadable_lock_is_stale(self):
        self.fake.params["/airflow-lab/airflow-lab/lock"] = "garbage"
        self.assertEqual(self.run_cmd("stop"), 0)
        self.assert_unlocked()


class StatusTests(LifecycleTestCase):
    def test_status_shows_nodes_session_and_lock(self):
        self.assertEqual(self.run_cmd("start"), 0)
        self.clock.t += 3600
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(self.run_cmd("status"), 0)
        text = out.getvalue()
        for needle in ("airflow-1", IDS["airflow-1"], "m6i.large", "running", "10.45.1.10", "3.2.2", "online", "2h59m left", "ENABLED", "lock: free"):
            self.assertIn(needle, text)
        mutating = {"ec2:start-instances", "ec2:stop-instances", "scheduler:create-schedule", "scheduler:delete-schedule"}
        self.assertEqual(self.fake.count("scheduler:create-schedule"), 1)
        self.assertTrue(mutating.isdisjoint(self.fake.ops()[self.fake.index("ec2:start-instances") + 1 :]))

    def test_status_health_runs_services_status_on_node(self):
        self.assertEqual(self.run_cmd("start"), 0)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(self.run_cmd("status", "--health"), 0)
        last = self.fake.commands[max(self.fake.commands, key=lambda c: int(c.split("-")[1]))]
        self.assertEqual(last["commands"], [common.SERVICES_SCRIPT + " status"])

    def test_status_health_skips_stopped_node(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(self.run_cmd("status", "--health"), 0)
        self.assertIn("no health check", out.getvalue())
        self.assertNotIn("ssm:send-command", self.fake.ops())

    def test_status_registers_as_account_checked(self):
        parser = argparse.ArgumentParser()
        lifecycle.register(parser.add_subparsers(dest="command"))
        for name in ("start", "stop", "status"):
            self.assertTrue(parser.parse_args([name]).mutates)


class StopDocumentScriptTests(unittest.TestCase):
    """Exercise the stale-session check embedded in the Automation template."""

    @classmethod
    def setUpClass(cls):
        text = TEMPLATE.read_text()
        block = re.search(r"Script: \|-\n(.*?)\n    outputs:", text, re.S).group(1)
        cls.source = "\n".join(line[8:] for line in block.splitlines())

    def decide(self, sid, parameter):
        class Client:
            def get_parameter(self, Name):
                if parameter is None:
                    raise RuntimeError("ParameterNotFound")
                return {"Parameter": {"Value": parameter}}

        fake_boto3 = types.SimpleNamespace(client=lambda name: Client())
        namespace = {}
        with mock.patch.dict(sys.modules, {"boto3": fake_boto3}):
            exec(compile(self.source, "stop-automation-script", "exec"), namespace)
        return namespace["handler"]({"SessionId": sid, "ParameterName": "/airflow-lab/airflow-lab/session"}, None)

    @staticmethod
    def session(sid, state="active", hours=1):
        deadline = _dt.datetime.now(_dt.timezone.utc) + _dt.timedelta(hours=hours)
        return json.dumps({"session_id": sid, "state": state, "deadline": deadline.strftime("%Y-%m-%dT%H:%M:%SZ")})

    def test_template_has_no_terraform_interpolation_in_script(self):
        self.assertNotIn("${", self.source)
        self.assertNotIn("%{", self.source)

    def test_manual_always_stops(self):
        self.assertTrue(self.decide("manual", self.session("new"))["proceed"])

    def test_current_session_always_stops(self):
        self.assertTrue(self.decide("s1", self.session("s1"))["proceed"])
        self.assertTrue(self.decide("s1", self.session("s1", state="ended"))["proceed"])

    def test_missing_or_bad_parameter_fails_safe(self):
        self.assertTrue(self.decide("s1", None)["proceed"])
        self.assertTrue(self.decide("s1", "not json")["proceed"])
        self.assertTrue(self.decide("s1", json.dumps({"session_id": "s2", "state": "active"}))["proceed"])

    def test_old_schedule_does_not_stop_new_active_session(self):
        result = self.decide("old", self.session("new"))
        self.assertFalse(result["proceed"])
        self.assertIn("stale", result["reason"])

    def test_old_schedule_stops_when_other_session_is_over(self):
        self.assertTrue(self.decide("old", self.session("new", hours=-1))["proceed"])
        self.assertTrue(self.decide("old", self.session("new", state="ended"))["proceed"])


if __name__ == "__main__":
    unittest.main()
