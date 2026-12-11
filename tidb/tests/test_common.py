import json
import os
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.tidblab import common

CFG = {
    "schema_version": 1,
    "account_id": "123456789012",
    "region": "ap-southeast-2",
    "name": "tidb-lab",
    "tidb_version": "v8.5.0",
    "tiup_cluster_name": "tidb-lab",
    "control_node": "tidb-1",
    "nodes": {
        "tikv-1": {"role": "tikv", "instance_id": "i-kv1", "private_ip": "10.42.1.11", "instance_type": "t3.xlarge"},
        "tikv-10": {"role": "tikv", "instance_id": "i-kv10", "private_ip": "10.42.1.20", "instance_type": "t3.xlarge"},
        "tikv-2": {"role": "tikv", "instance_id": "i-kv2", "private_ip": "10.42.1.12", "instance_type": "t3.xlarge"},
        "pd-1": {"role": "pd", "instance_id": "i-pd1", "private_ip": "10.42.1.10", "instance_type": "t3.medium"},
        "tidb-1": {"role": "tidb", "instance_id": "i-db1", "private_ip": "10.42.1.13", "instance_type": "t3.large"},
    },
    "topology_yaml": "global: {}\n",
    "lifecycle": {},
}


def done(stdout="", returncode=0, stderr=""):
    return subprocess.CompletedProcess([], returncode, stdout, stderr)


class FakeClock:
    def __init__(self):
        self.t = 1_000_000.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


class Base(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()
        self.calls = []
        for name, value in [("now", self.clock.now), ("sleep", self.clock.sleep)]:
            p = patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)

    def use(self, responder):
        def runner(argv, timeout):
            self.calls.append(argv)
            return responder(argv)

        p = patch.object(common, "RUNNER", runner)
        p.start()
        self.addCleanup(p.stop)


class ConfigTests(Base):
    def test_load_from_file_and_env(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump(CFG, fh)
        self.addCleanup(os.unlink, fh.name)
        self.assertEqual(common.load_config(fh.name)["name"], "tidb-lab")
        with patch.dict(os.environ, {"TIDB_LAB_CONFIG": fh.name}):
            self.assertEqual(common.load_config()["region"], "ap-southeast-2")

    def test_terraform_output_fallback(self):
        self.use(lambda argv: done(json.dumps(CFG)))
        with patch.dict(os.environ, {}, clear=True):
            cfg = common.load_config()
        self.assertEqual(cfg["control_node"], "tidb-1")
        self.assertEqual(self.calls[0][0], "terraform")
        self.assertIn("lab_config", self.calls[0])

    def test_terraform_output_missing_is_precondition(self):
        self.use(lambda argv: done("", 1, "No outputs found"))
        with patch.dict(os.environ, {}, clear=True):
            with self.assertRaises(common.LabError) as ctx:
                common.load_config()
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)

    def test_invalid_configs(self):
        for mutate in [
            lambda c: c.pop("nodes"),
            lambda c: c.update(schema_version=2),
            lambda c: c.update(account_id="12"),
            lambda c: c.update(control_node="tidb-9"),
            lambda c: c["nodes"]["pd-1"].update(instance_id=""),
        ]:
            cfg = json.loads(json.dumps(CFG))
            mutate(cfg)
            with self.assertRaises(common.LabError):
                common.validate_config(cfg)


class NodeTests(unittest.TestCase):
    def test_numeric_ordering_and_roles(self):
        self.assertEqual(common.node_keys(CFG, "tikv"), ["tikv-1", "tikv-2", "tikv-10"])
        self.assertEqual(common.instance_ids(CFG, ["pd", "tidb"]), ["i-pd1", "i-db1"])
        self.assertEqual(common.control_instance_id(CFG), "i-db1")


class AwsTests(Base):
    def test_region_and_output_flags(self):
        self.use(lambda argv: done('{"Account": "123456789012", "Arn": "arn:x"}'))
        self.assertEqual(common.verify_account(CFG), "arn:x")
        argv = self.calls[0]
        self.assertEqual(argv[:3], ["aws", "sts", "get-caller-identity"])
        self.assertIn("ap-southeast-2", argv)
        self.assertEqual(argv[-2:], ["--output", "json"])

    def test_wrong_account(self):
        self.use(lambda argv: done('{"Account": "999999999999"}'))
        with self.assertRaises(common.LabError) as ctx:
            common.verify_account(CFG)
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)

    def test_error_code_parsed(self):
        err = "An error occurred (ParameterAlreadyExists) when calling the PutParameter operation: exists"
        self.use(lambda argv: done("", 254, err))
        with self.assertRaises(common.AwsCliError) as ctx:
            common.aws(CFG, "ssm", "put-parameter")
        self.assertEqual(ctx.exception.error_code, "ParameterAlreadyExists")

    def test_subprocess_timeout_becomes_lab_timeout(self):
        def boom(argv):
            raise subprocess.TimeoutExpired(argv, 1)

        self.use(boom)
        with self.assertRaises(common.LabError) as ctx:
            common.aws(CFG, "ec2", "describe-instances")
        self.assertEqual(ctx.exception.exit_code, common.EXIT_TIMEOUT)


class WaitTests(Base):
    def test_wait_instance_state_until_stopped(self):
        states = iter(["stopping", "stopping", "stopped"])

        def respond(argv):
            state = next(states)
            return done(json.dumps({"Reservations": [{"Instances": [
                {"InstanceId": "i-pd1", "State": {"Name": state}}]}]}))

        self.use(respond)
        common.wait_instance_state(CFG, ["i-pd1"], "stopped", timeout=60, interval=5)
        self.assertEqual(len(self.calls), 3)

    def test_wait_instance_state_timeout(self):
        self.use(lambda argv: done(json.dumps({"Reservations": [{"Instances": [
            {"InstanceId": "i-pd1", "State": {"Name": "stopping"}}]}]})))
        with self.assertRaises(common.TimeoutError_):
            common.wait_instance_state(CFG, ["i-pd1"], "stopped", timeout=30, interval=10)

    def test_missing_instance_is_error(self):
        self.use(lambda argv: done('{"Reservations": []}'))
        with self.assertRaises(common.LabError):
            common.instance_states(CFG, ["i-pd1"])

    def test_ssm_online(self):
        self.use(lambda argv: done(json.dumps({"InstanceInformationList": [
            {"InstanceId": "i-pd1", "PingStatus": "Online"},
            {"InstanceId": "i-kv1", "PingStatus": "ConnectionLost"}]})))
        self.assertEqual(common.ssm_online(CFG, ["i-pd1", "i-kv1", "i-db1"]),
                         {"i-pd1": True, "i-kv1": False, "i-db1": False})


class SsmRunTests(Base):
    def test_polls_until_terminal(self):
        replies = iter([
            done('{"Command": {"CommandId": "c-1"}}'),
            done("", 254, "An error occurred (InvocationDoesNotExist) when calling GetCommandInvocation"),
            done('{"Status": "InProgress"}'),
            done('{"Status": "Failed", "ResponseCode": 3, "StandardOutputContent": "o", "StandardErrorContent": "e"}'),
        ])
        self.use(lambda argv: next(replies))
        res = common.ssm_run(CFG, "i-db1", ["echo hi"], 60, comment="x" * 200)
        self.assertEqual((res.status, res.exit_code, res.ok), ("Failed", 3, False))
        send = self.calls[0]
        params = json.loads(send[send.index("--parameters") + 1])
        self.assertEqual(params, {"commands": ["echo hi"], "executionTimeout": ["60"]})
        self.assertEqual(len(send[send.index("--comment") + 1]), 100)

    def test_timeout(self):
        replies = [done('{"Command": {"CommandId": "c-1"}}')]
        self.use(lambda argv: replies.pop(0) if replies else done('{"Status": "InProgress"}'))
        with self.assertRaises(common.TimeoutError_):
            common.ssm_run(CFG, "i-db1", ["sleep 1"], 30)


if __name__ == "__main__":
    unittest.main()
