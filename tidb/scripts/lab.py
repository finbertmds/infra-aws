#!/usr/bin/env python3
"""Entry point: python3 scripts/lab.py <command> (run from the tidb/ directory)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from tidblab import cli  # noqa: E402

if __name__ == "__main__":
    sys.exit(cli.main(sys.argv[1:]))
