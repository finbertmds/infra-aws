"""Command-line dispatch. Subcommands are registered by credentials.py, deploy.py, lifecycle.py and purge.py."""

from __future__ import annotations

import argparse
import sys
from typing import List, Optional

from . import common, credentials, deploy, lifecycle, purge


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="lab.py",
        description="Operate the TiDB lab on AWS: start/stop/status sessions, deploy and scale TiDB.",
    )
    parser.add_argument(
        "--config",
        help="lab_config JSON file (default: $TIDB_LAB_CONFIG or `terraform output -json lab_config`)",
    )
    sub = parser.add_subparsers(dest="command", metavar="<command>")
    sub.required = True
    lifecycle.register(sub)
    deploy.register(sub)
    credentials.register(sub)
    purge.register(sub)
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        # purge-parameters runs after destroy, when lab_config no longer exists.
        loader = getattr(args, "load_config", None)
        cfg = loader(args) if loader else common.load_config(args.config)
        if getattr(args, "mutates", False):
            common.verify_account(cfg)
        return int(args.func(cfg, args) or 0)
    except common.LabError as exc:
        common.log(f"ERROR: {exc}")
        return exc.exit_code
    except KeyboardInterrupt:
        common.log("interrupted; an active session keeps its scheduled auto-stop")
        return 130


if __name__ == "__main__":
    sys.exit(main())
