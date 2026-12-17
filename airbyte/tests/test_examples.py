"""Consistency checks between documentation, example tfvars and the code.

Run from airbyte/: python3 -m unittest discover -s tests -t .
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

from scripts.airbytelab import cli

ROOT = Path(__file__).resolve().parents[1]
TF = ROOT / "terraform"
ASSIGNMENT = re.compile(r"^\s*#?\s*([a-z_][a-z0-9_]*)\s*=", re.M)
LAB_COMMAND = re.compile(r"scripts/lab\.py ([a-z-]+)((?: --?[a-z-]+(?: [^ `\n]+)?)*)")


def declared_variables() -> set:
    names = set()
    for path in TF.glob("*.tf"):
        names.update(re.findall(r'^variable "([a-z0-9_]+)"', path.read_text(encoding="utf-8"), re.M))
    return names


class ExampleTfvarsTests(unittest.TestCase):
    def test_example_files_only_use_declared_variables(self):
        declared = declared_variables()
        files = [TF / "lab.auto.tfvars.example", *sorted((TF / "examples").glob("*.tfvars.example"))]
        self.assertGreaterEqual(len(files), 4)
        for path in files:
            text = path.read_text(encoding="utf-8")
            top_level = [
                m.group(1)
                for m in ASSIGNMENT.finditer(text)
                if not m.group(0).startswith((" ", "\t")) and m.group(1) not in ("Owner",)
            ]
            unknown = sorted(set(top_level) - declared)
            self.assertEqual(unknown, [], f"{path.name} uses undeclared variables")

    def test_examples_never_open_dremio_to_the_internet(self):
        for path in (TF / "examples").glob("*.tfvars.example"):
            self.assertNotIn("0.0.0.0/0", path.read_text(encoding="utf-8"), path.name)


class DocumentedCommandsTests(unittest.TestCase):
    def test_every_documented_lab_command_parses(self):
        parser = cli.build_parser()
        docs = [ROOT / "README.md", *sorted((ROOT / "docs").glob("*.md"))]
        seen = 0
        for doc in docs:
            for match in LAB_COMMAND.finditer(doc.read_text(encoding="utf-8")):
                argv = [match.group(1), *match.group(2).split()]
                argv = [a for a in argv if not a.startswith("<")]
                if any(a.isupper() or a == "N" for a in argv):
                    continue  # placeholders such as --duration-minutes N
                try:
                    parser.parse_args(argv)
                except SystemExit:
                    self.fail(f"{doc.name}: `lab.py {' '.join(argv)}` does not parse")
                seen += 1
        self.assertGreater(seen, 10)

    def test_readme_mentions_every_command(self):
        text = (ROOT / "README.md").read_text(encoding="utf-8")
        for command in ("start", "stop", "status", "configure", "tunnel", "logs", "health"):
            self.assertIn(f"scripts/lab.py {command}", text)


if __name__ == "__main__":
    unittest.main()
