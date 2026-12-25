"""Regression tests for bootstrap on fresh and partially configured nodes."""

import hashlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from tests.render_bootstrap import render


@unittest.skipUnless(shutil.which("bash") and shutil.which("sha256sum"), "bash and sha256sum required")
class BootstrapChecksumTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.paths = [Path(self.tmp.name) / name for name in ("env", "unit", "run")]

    def checksum(self):
        script = render("first-boot")
        function = script.split("configuration_checksum() {", 1)[1].split("\n}\n", 1)[0]
        result = subprocess.run(
            [shutil.which("bash"), "-c",
             'set -euo pipefail\nconfiguration_checksum() {' + function +
             '\n}\nbefore=$(configuration_checksum "$@")\nprintf "%s" "$before"',
             "bootstrap-test", *map(str, self.paths)],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.split()[0]

    def test_fresh_node_has_no_configuration_files(self):
        self.assertEqual(self.checksum(), hashlib.sha256(b"").hexdigest())

    def test_partial_configuration_can_be_repaired(self):
        self.paths[1].write_bytes(b"unit")
        self.assertEqual(self.checksum(), hashlib.sha256(b"unit").hexdigest())

    def test_configuration_changes_are_detected(self):
        for path, data in zip(self.paths, (b"env", b"unit", b"run")):
            path.write_bytes(data)
        before = self.checksum()
        self.assertEqual(before, hashlib.sha256(b"envunitrun").hexdigest())
        self.assertEqual(self.checksum(), before)
        self.paths[0].write_bytes(b"changed")
        self.assertNotEqual(self.checksum(), before)
