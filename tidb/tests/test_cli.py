import argparse
import contextlib
import io
import unittest
from unittest.mock import patch

from scripts.tidblab import cli, common
from tests.test_common import CFG

EXPECTED = {"start", "stop", "status", "deploy", "scale-out", "check", "topology", "tunnel",
            "tunnel-dashboard", "tunnel-grafana"}


def subcommands(parser):
    for action in parser._actions:
        if isinstance(action, argparse._SubParsersAction):
            return action.choices
    return {}


class CliTests(unittest.TestCase):
    def setUp(self):
        p = patch.object(common, "load_config", return_value=CFG)
        p.start()
        self.addCleanup(p.stop)

    def test_all_contract_commands_registered(self):
        choices = subcommands(cli.build_parser())
        self.assertTrue(EXPECTED.issubset(choices), EXPECTED - set(choices))
        for name in EXPECTED:
            defaults = choices[name]._defaults
            self.assertTrue(callable(defaults.get("func")), name)
            self.assertIn("mutates", defaults, name)

    def test_mutating_commands_verify_account_first(self):
        for name in ("start", "stop", "deploy"):
            order = []
            with patch.object(common, "verify_account", side_effect=lambda c: order.append("verify")):
                parser = cli.build_parser()
                choices = subcommands(parser)
                choices[name].set_defaults(func=lambda c, a: order.append("run") or 0)
                with patch.object(cli, "build_parser", return_value=parser):
                    self.assertEqual(cli.main([name]), 0)
            self.assertEqual(order, ["verify", "run"], name)

    def test_topology_needs_no_aws(self):
        with patch.object(common, "RUNNER", side_effect=AssertionError("no AWS call expected")):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(cli.main(["topology"]), 0)
        self.assertIn("global", out.getvalue())

    def test_lab_error_maps_to_exit_code(self):
        err = common.LabError("account mismatch", common.EXIT_PRECONDITION)
        with patch.object(common, "verify_account", side_effect=err), \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(cli.main(["stop"]), common.EXIT_PRECONDITION)


if __name__ == "__main__":
    unittest.main()
