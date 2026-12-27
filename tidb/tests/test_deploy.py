"""Tests for scripts/tidblab/deploy.py with a fake AWS CLI runner (no AWS calls)."""

from __future__ import annotations

import argparse
import contextlib
import copy
import io
import json
import os
import shlex
import shutil
import subprocess
import unittest
from unittest.mock import patch

from scripts.tidblab import common, deploy

TOPOLOGY = """global:
  user: "tidb"
server_configs:
  pd:
    replication.max-replicas: 1

pd_servers:
  - host: 10.42.1.11

tikv_servers:
  - host: 10.42.1.21

tidb_servers:
  - host: 10.42.1.31
"""

CONFIG = {
    "schema_version": 1,
    "account_id": "123456789012",
    "region": "ap-northeast-1",
    "name": "tidb-lab",
    "tidb_version": "v8.5.0",
    "tiup_cluster_name": "tidb-lab",
    "control_node": "tidb-1",
    "nodes": {
        "pd-1": {"role": "pd", "instance_id": "i-0000000000000pd01", "private_ip": "10.42.1.11", "instance_type": "t3.medium"},
        "tikv-1": {"role": "tikv", "instance_id": "i-000000000000tikv1", "private_ip": "10.42.1.21", "instance_type": "t3.xlarge"},
        "tidb-1": {"role": "tidb", "instance_id": "i-000000000000tidb1", "private_ip": "10.42.1.31", "instance_type": "t3.large"},
    },
    "topology_yaml": TOPOLOGY,
    "lifecycle": {},
}

PUBLIC_KEY = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeFakeFakeFakeFakeFakeFakeFakeFakeFake tidb-lab-tiup"


def script_of(params_json: str) -> str:
    """Extract the bash script from the commands built by deploy.remote_commands."""
    commands = json.loads(params_json)["commands"]
    start = next(i for i, c in enumerate(commands) if c.startswith("cat > "))
    end = commands.index(deploy.HEREDOC_END)
    return "\n".join(commands[start + 1:end])


class FakeAws:
    """Stands in for common.RUNNER and answers the AWS CLI calls deploy.py makes."""

    def __init__(self, cfg, state="running", online=True, deployed=False, display_json=None,
                 max_replicas=1, root_empty=True, root_parameter=None):
        self.cfg = cfg
        self.state = state
        self.online = online
        self.deployed = deployed
        self.display_json = display_json
        self.max_replicas = max_replicas
        self.root_empty = root_empty
        self.root_parameter = root_parameter
        self.events = []
        self.calls = []
        self.sent = []  # (instance_id, script)
        self.invocations = {}

    def __call__(self, argv, timeout):
        self.calls.append(argv)
        self.assert_region(argv)
        op = tuple(argv[1:3])
        if op == ("ec2", "describe-instances"):
            ids = argv[argv.index("--instance-ids") + 1: argv.index("--region")]
            body = {"Reservations": [{"Instances": [
                {"InstanceId": i, "State": {"Name": self.state}} for i in ids]}]}
        elif op == ("ssm", "describe-instance-information"):
            ids = argv[argv.index("--filters") + 1].split("Values=")[1].split(",")
            body = {"InstanceInformationList": [
                {"InstanceId": i, "PingStatus": "Online" if self.online else "ConnectionLost"} for i in ids]}
        elif op == ("ssm", "send-command"):
            instance = argv[argv.index("--instance-ids") + 1]
            script = script_of(argv[argv.index("--parameters") + 1])
            command_id = f"cmd-{len(self.sent)}"
            self.sent.append((instance, script))
            self.invocations[command_id] = self.respond(instance, script)
            body = {"Command": {"CommandId": command_id}}
        elif op == ("ssm", "get-parameter"):
            if self.root_parameter is None:
                return subprocess.CompletedProcess(
                    argv, 254, "", "An error occurred (ParameterNotFound) when calling the GetParameter operation:")
            body = {"Parameter": {"Value": self.root_parameter}}
        elif op == ("ssm", "put-parameter"):
            path = argv[argv.index("--cli-input-json") + 1][len("file://"):]
            self.put_path, self.put_mode = path, os.stat(path).st_mode & 0o777
            with open(path, encoding="utf-8") as handle:
                self.put_request = json.load(handle)
            if self.root_parameter is not None and not self.put_request["Overwrite"]:
                return subprocess.CompletedProcess(
                    argv, 254, "", "An error occurred (ParameterAlreadyExists) when calling the PutParameter operation:")
            self.root_parameter = self.put_request["Value"]
            self.events.append("store")
            body = {"Version": 1}
        elif op == ("ssm", "get-command-invocation"):
            command_id = argv[argv.index("--command-id") + 1]
            code, out = self.invocations[command_id]
            body = {"Status": "Success" if code == 0 else "Failed", "ResponseCode": code,
                    "StandardOutputContent": out, "StandardErrorContent": ""}
        else:
            raise AssertionError(f"unexpected AWS call: {argv}")
        return subprocess.CompletedProcess(argv, 0, json.dumps(body), "")

    def assert_region(self, argv):
        assert argv[argv.index("--region") + 1] == self.cfg["region"], argv

    def respond(self, instance, script):
        if "ssh-keygen" in script:
            return 0, PUBLIC_KEY + "\n"
        if "ALTER USER" in script:
            self.events.append("alter")
            self.root_empty = False
            return 0, "root password set\n"
        if "TIDB_LAB_ROOT_PASSWORD=" in script:
            return 0, f"TIDB_LAB_ROOT_PASSWORD={'empty' if self.root_empty else 'set'}\n"
        if "cluster display" in script:
            if not self.deployed:
                return 0, "TIDB_LAB_DEPLOYED=no\n"
            body = json.dumps(self.display_json) if self.display_json and "--format json" in script \
                else "10.42.1.11:2379  pd  10.42.1.11  2379/2380  linux/x86_64  Up\n"
            return 0, "TIDB_LAB_DEPLOYED=yes\n" + body + "\n"
        if "cluster deploy" in script:
            self.deployed = True
            return 0, "Cluster `tidb-lab` deployed successfully\n"
        if "config show replication" in script:
            return 0, json.dumps({"max-replicas": self.max_replicas, "location-labels": ""})
        if " store" in script:
            return 0, json.dumps({"count": 1, "stores": []})
        return 0, "ok\n"

    def scripts_for(self, instance_id):
        return [s for i, s in self.sent if i == instance_id]

    def all_scripts(self):
        return [s for _, s in self.sent]


class DeployTestBase(unittest.TestCase):
    def setUp(self):
        self.cfg = copy.deepcopy(CONFIG)
        self._saved = (common.RUNNER, common.sleep, common.now)
        self.clock = [1_000_000.0]

        def fake_now():
            self.clock[0] += 1
            return self.clock[0]

        common.sleep = lambda seconds: self.clock.__setitem__(0, self.clock[0] + seconds)
        common.now = fake_now
        self.addCleanup(self.restore)

    def restore(self):
        common.RUNNER, common.sleep, common.now = self._saved

    def install(self, fake):
        common.RUNNER = fake
        return fake

    def run_quiet(self, func, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            rc = func(*args)
        return rc, out.getvalue()

    def parse(self, *argv):
        parser = argparse.ArgumentParser()
        sub = parser.add_subparsers(dest="command")
        deploy.register(sub)
        return parser.parse_args(list(argv))


class RegisterTest(DeployTestBase):
    def test_subcommands_and_mutates(self):
        expected = {"deploy": True, "scale-out": True, "check": True, "topology": False, "tunnel": False,
                    "tunnel-dashboard": False, "tunnel-grafana": False}
        for name, mutates in expected.items():
            argv = [name, "--nodes", "tikv-2"] if name == "scale-out" else [name]
            args = self.parse(*argv)
            self.assertEqual(args.mutates, mutates, name)
            self.assertTrue(callable(args.func))


class DeployTest(DeployTestBase):
    def test_refuses_when_instances_stopped(self):
        fake = self.install(FakeAws(self.cfg, state="stopped"))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)
        self.assertIn("start", str(ctx.exception))
        self.assertEqual(fake.sent, [])

    def test_refuses_when_ssm_offline(self):
        fake = self.install(FakeAws(self.cfg, online=False))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)
        self.assertEqual(fake.sent, [])

    def test_full_deploy(self):
        fake = self.install(FakeAws(self.cfg))
        rc, out = self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertEqual(rc, 0)
        control = self.cfg["nodes"]["tidb-1"]["instance_id"]
        joined = "\n".join(fake.scripts_for(control))
        self.assertIn("cluster check /home/ubuntu/tidb-lab/topology.yaml --apply", joined)
        self.assertIn("cluster deploy tidb-lab v8.5.0 /home/ubuntu/tidb-lab/topology.yaml --user ubuntu "
                      "-i /home/ubuntu/.ssh/tidb_lab_ed25519 --yes", joined)
        self.assertIn(f"{common.SERVICES_SCRIPT} start", joined)
        self.assertIn("ctl:v8.5.0 pd -u http://10.42.1.11:2379 config show replication", joined)
        # Order: check before deploy, deploy before start.
        self.assertLess(joined.index("cluster check"), joined.index("cluster deploy"))
        self.assertLess(joined.index("cluster deploy"), joined.index(f"{common.SERVICES_SCRIPT} start"))
        self.assertIn("PD replication.max-replicas: 1 (topology: 1)", out)

    def test_root_password_is_set_before_tiproxy_starts(self):
        fake = self.install(FakeAws(self.cfg))
        self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        scripts = fake.all_scripts()

        def index(text):
            return next(i for i, s in enumerate(scripts) if text in s)

        self.assertLess(index("cluster deploy"), index("-R pd,tikv,tiflash,tidb"))
        self.assertLess(index("-R pd,tikv,tiflash,tidb"), index("ALTER USER"))
        self.assertLess(index("ALTER USER"), index(f"{common.SERVICES_SCRIPT} start"))

    def test_password_failure_keeps_tiproxy_down(self):
        class Broken(FakeAws):
            def respond(self, instance, script):
                if "ALTER USER" in script:
                    return 1, ""
                return super().respond(instance, script)

        fake = self.install(Broken(self.cfg))
        with self.assertRaises(common.LabError):
            self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertFalse(any(f"{common.SERVICES_SCRIPT} start" in s for s in fake.all_scripts()))

    def test_key_distribution_sends_public_key_only(self):
        fake = self.install(FakeAws(self.cfg))
        self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        control = self.cfg["nodes"]["tidb-1"]["instance_id"]
        for script in fake.all_scripts():
            self.assertNotIn("PRIVATE KEY", script)
        for key, node in self.cfg["nodes"].items():
            scripts = fake.scripts_for(node["instance_id"])
            self.assertTrue(any(PUBLIC_KEY in s and "authorized_keys" in s for s in scripts), key)
            if node["instance_id"] == control:
                continue
            for script in scripts:
                self.assertNotIn(deploy.SSH_KEY + "\n", script)
                self.assertNotIn(f'cat "{deploy.SSH_KEY}"', script)
                self.assertNotIn("ssh-keygen", script)
                self.assertNotRegex(script, r"tidb_lab_ed25519(?!\.pub)")

    def test_skips_deploy_when_already_deployed(self):
        fake = self.install(FakeAws(self.cfg, deployed=True))
        rc, out = self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertEqual(rc, 0)
        self.assertIn("already deployed", out)
        self.assertFalse(any("cluster deploy" in s for s in fake.all_scripts()))
        self.assertTrue(any(f"{common.SERVICES_SCRIPT} start" in s for s in fake.all_scripts()))

    def test_replica_mismatch_fails(self):
        self.install(FakeAws(self.cfg, deployed=True, max_replicas=3))
        rc, _ = self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        self.assertEqual(rc, common.EXIT_ERROR)

    def test_files_are_embedded(self):
        fake = self.install(FakeAws(self.cfg))
        self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        joined = "\n".join(fake.all_scripts())
        self.assertIn(deploy._b64(self.cfg["topology_yaml"]), joined)
        self.assertIn(deploy._b64(deploy.SERVICES_SCRIPT_SRC.read_text()), joined)
        self.assertIn(deploy._b64(deploy.TIUP_SETUP_SRC.read_text()), joined)
        self.assertIn(deploy._b64("CLUSTER_NAME=tidb-lab\nTIUP_USER=ubuntu\n"), joined)

    @unittest.skipUnless(shutil.which("bash"), "bash is required")
    def test_remote_scripts_parse(self):
        fake = self.install(FakeAws(self.cfg))
        self.run_quiet(deploy.cmd_deploy, self.cfg, self.parse("deploy"))
        for script in fake.all_scripts():
            proc = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
            self.assertEqual(proc.returncode, 0, proc.stderr + script)


class ScaleOutTest(DeployTestBase):
    def setUp(self):
        super().setUp()
        for i in (2, 3):
            self.cfg["nodes"][f"tikv-{i}"] = {
                "role": "tikv", "instance_id": f"i-00000000000tikv{i}", "private_ip": f"10.42.1.2{i}",
                "instance_type": "t3.xlarge"}
        self.display = {"cluster_meta": {"cluster_name": "tidb-lab"}, "instances": [
            {"id": "10.42.1.11:2379", "role": "pd", "host": "10.42.1.11"},
            {"id": "10.42.1.21:20160", "role": "tikv", "host": "10.42.1.21"},
            {"id": "10.42.1.31:4000", "role": "tidb", "host": "10.42.1.31"},
        ]}

    def test_rejects_unknown_node(self):
        fake = self.install(FakeAws(self.cfg, deployed=True, display_json=self.display))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_scale_out, self.cfg, self.parse("scale-out", "--nodes", "tikv-9"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_USAGE)
        self.assertEqual(fake.calls, [])

    def test_rejects_node_already_in_cluster(self):
        fake = self.install(FakeAws(self.cfg, deployed=True, display_json=self.display))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_scale_out, self.cfg, self.parse("scale-out", "--nodes", "tikv-2,tikv-1"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_USAGE)
        self.assertIn("tikv-1", str(ctx.exception))
        self.assertFalse(any("scale-out" in s for s in fake.all_scripts()))

    def test_requires_deployed_cluster(self):
        self.install(FakeAws(self.cfg, deployed=False))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_scale_out, self.cfg, self.parse("scale-out", "--nodes", "tikv-2"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)

    def test_scale_out_two_tikv(self):
        fake = self.install(FakeAws(self.cfg, deployed=True, display_json=self.display))
        rc, out = self.run_quiet(deploy.cmd_scale_out, self.cfg, self.parse("scale-out", "--nodes", "tikv-3,tikv-2"))
        self.assertEqual(rc, 0)
        expected_yaml = "tikv_servers:\n  - host: 10.42.1.22\n  - host: 10.42.1.23\n"
        self.assertIn(expected_yaml, out)
        self.assertNotIn("10.42.1.21", deploy.render_scale_out_yaml(self.cfg, ["tikv-2", "tikv-3"]))
        control = self.cfg["nodes"]["tidb-1"]["instance_id"]
        joined = "\n".join(fake.scripts_for(control))
        self.assertIn(deploy._b64(deploy.render_scale_out_yaml(self.cfg, ["tikv-2", "tikv-3"])), joined)
        self.assertIn('cluster scale-out tidb-lab "$SO" --user ubuntu -i /home/ubuntu/.ssh/tidb_lab_ed25519 --yes',
                      joined)
        for key in ("tikv-2", "tikv-3"):
            scripts = fake.scripts_for(self.cfg["nodes"][key]["instance_id"])
            self.assertTrue(any(PUBLIC_KEY in s for s in scripts))
            self.assertFalse(any("ssh-keygen" in s for s in scripts))
        self.assertIn("pd_max_replicas = 3", out)

    def test_render_yaml_groups_by_role(self):
        self.cfg["nodes"]["tiflash-1"] = {"role": "tiflash", "instance_id": "i-0000000000flash1",
                                          "private_ip": "10.42.1.41", "instance_type": "r5.xlarge"}
        text = deploy.render_scale_out_yaml(self.cfg, ["tiflash-1", "tikv-2"])
        self.assertLess(text.index("tikv_servers:"), text.index("tiflash_servers:"))
        self.assertIn("tiflash_servers:\n  - host: 10.42.1.41\n", text)


class CheckTest(DeployTestBase):
    def test_check_not_deployed_exits_3(self):
        fake = self.install(FakeAws(self.cfg))
        fake.respond = lambda instance, script: (3, "tidb-lab-services is not installed\n")
        rc, _ = self.run_quiet(deploy.cmd_check, self.cfg, self.parse("check"))
        self.assertEqual(rc, common.EXIT_PRECONDITION)

    def test_check_reports_replication_and_stores(self):
        self.install(FakeAws(self.cfg, deployed=True))
        rc, out = self.run_quiet(deploy.cmd_check, self.cfg, self.parse("check"))
        self.assertEqual(rc, 0)
        self.assertIn("PD replication.max-replicas: 1", out)
        self.assertIn("PD store count: 1", out)

    def test_check_refuses_when_stopped(self):
        self.install(FakeAws(self.cfg, state="stopped"))
        with self.assertRaises(common.LabError) as ctx:
            self.run_quiet(deploy.cmd_check, self.cfg, self.parse("check"))
        self.assertEqual(ctx.exception.exit_code, common.EXIT_PRECONDITION)


class OfflineCommandsTest(DeployTestBase):
    def setUp(self):
        super().setUp()

        def forbidden(argv, timeout):
            raise AssertionError(f"unexpected external call: {argv}")

        common.RUNNER = forbidden

    def test_topology_prints_without_aws(self):
        rc, out = self.run_quiet(deploy.cmd_topology, self.cfg, self.parse("topology"))
        self.assertEqual(rc, 0)
        self.assertEqual(out, TOPOLOGY)

    def test_tunnel_prints_command(self):
        rc, out = self.run_quiet(deploy.cmd_tunnel, self.cfg, self.parse("tunnel"))
        self.assertEqual(rc, 0)
        self.assertIn("aws ssm start-session --target i-000000000000tidb1 "
                      "--document-name AWS-StartPortForwardingSession", out)
        self.assertIn('\'{"portNumber":["4000"],"localPortNumber":["4000"]}\'', out)
        self.assertIn("--region ap-northeast-1", out)
        self.assertIn("mysql", out)

    def test_tunnel_local_port(self):
        argv = deploy.tunnel_argv(self.cfg, 14000)
        self.assertEqual(json.loads(argv[argv.index("--parameters") + 1]),
                         {"portNumber": ["4000"], "localPortNumber": ["14000"]})

    def test_web_tunnels_print_targets_and_browser_urls(self):
        for command, node, port, path in (
            ("tunnel-dashboard", "pd-1", "2379", "/dashboard/"),
            ("tunnel-grafana", "tidb-1", "3000", "/"),
        ):
            with self.subTest(command=command):
                rc, out = self.run_quiet(deploy.cmd_tunnel, self.cfg, self.parse(command))
                self.assertEqual(rc, 0)
                argv = shlex.split(out.splitlines()[1])
                self.assertEqual(argv[argv.index("--target") + 1], self.cfg["nodes"][node]["instance_id"])
                self.assertEqual(json.loads(argv[argv.index("--parameters") + 1]),
                                 {"portNumber": [port], "localPortNumber": [port]})
                self.assertIn(f"http://127.0.0.1:{port}{path}", out)

    def test_dashboard_exec_can_use_another_pd_and_local_port(self):
        self.cfg["nodes"]["pd-2"] = dict(self.cfg["nodes"]["pd-1"], instance_id="i-pd2")
        args = self.parse("tunnel-dashboard", "--pd-node", "pd-2", "--local-port", "12379", "--exec")
        with patch.object(deploy.os, "execvp") as execute:
            self.run_quiet(deploy.cmd_tunnel, self.cfg, args)
        execute.assert_called_once_with("aws", deploy.tunnel_argv(self.cfg, 12379,
                                                                 remote_port=2379, instance_id="i-pd2"))

    def test_dashboard_rejects_non_pd_target(self):
        args = self.parse("tunnel-dashboard", "--pd-node", "tidb-1")
        with self.assertRaisesRegex(common.LabError, "unknown PD node"):
            deploy.cmd_tunnel(self.cfg, args)

    def test_present_hosts_parses_table(self):
        table = ("ID                Role  Host        Ports\n"
                 "10.42.1.11:2379   pd    10.42.1.11  2379/2380\n"
                 "10.42.1.21:20160  tikv  10.42.1.21  20160/20180\n")
        self.assertEqual(deploy.present_hosts(table), {"10.42.1.11": "pd", "10.42.1.21": "tikv"})

    def test_expected_max_replicas(self):
        self.assertEqual(deploy.expected_max_replicas(self.cfg), 1)


if __name__ == "__main__":
    unittest.main()
