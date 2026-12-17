"""Dremio-specific operations: configure, tunnel, health and logs.

The session lifecycle (start/stop/status) lives in lifecycle.py, reused from the
TiDB lab. Nothing here reads, prints or stores Dremio credentials.
"""

from __future__ import annotations

import argparse
import json
import subprocess
from typing import List

from . import common, lifecycle

PORT_NAMES = ("web", "jdbc", "flight")
DEFAULT_PORTS = {"web": 9047, "jdbc": 31010, "flight": 32010}
CONFIGURE_TIMEOUT = 1800


def _ports(cfg: dict) -> dict:
    ports = dict(DEFAULT_PORTS)
    ports.update(cfg.get("ports") or {})
    return ports


def require_running(cfg: dict) -> str:
    """Return the node's instance ID, or raise if it is not running with SSM online."""
    iid = common.control_instance_id(cfg)
    state = common.instance_states(cfg, [iid]).get(iid)
    if state != "running":
        raise common.LabError(
            f"the Dremio node {iid} is {state}; run `python3 scripts/lab.py start` first",
            common.EXIT_PRECONDITION,
        )
    if not common.ssm_online(cfg, [iid]).get(iid):
        raise common.LabError(f"SSM agent on {iid} is not online yet; retry in a minute", common.EXIT_PRECONDITION)
    return iid


def _print_result(result: common.SsmResult) -> None:
    for text in (result.stdout, result.stderr):
        if text and text.strip():
            print(text.rstrip())


# --- configure ---------------------------------------------------------------------


def cmd_configure(cfg: dict, args: argparse.Namespace) -> int:
    """Run the Terraform-managed configure document (idempotent bootstrap)."""
    document = cfg["lifecycle"]["configure_document_name"]
    with lifecycle.Lock(cfg, "configure", args.lock_wait):
        iid = require_running(cfg)
        common.log(f"running SSM document {document} on {iid} (restarts Dremio only if its configuration changed)")
        result = common.ssm_run(
            cfg, iid, [], CONFIGURE_TIMEOUT, comment="dremio-lab configure", document_name=document
        )
    _print_result(result)
    if result.ok:
        common.log("configuration applied")
        return common.EXIT_OK
    common.log(f"ERROR: configure failed ({result.status}, exit {result.exit_code})")
    return common.EXIT_ERROR


# --- health / logs -----------------------------------------------------------------


def cmd_health(cfg: dict, args: argparse.Namespace) -> int:
    iid = require_running(cfg)
    result = common.ssm_run(cfg, iid, [f"{common.SERVICES_SCRIPT} status"], 60, comment="dremio-lab health")
    _print_result(result)
    probe = common.ssm_run(cfg, iid, [f"{common.SERVICES_SCRIPT} health"], 60, comment="dremio-lab health")
    return common.EXIT_OK if probe.ok else common.EXIT_ERROR


def logs_command(lines: int, bootstrap: bool) -> str:
    if bootstrap:
        return (
            f"journalctl -t dremio-lab-bootstrap -n {lines} --no-pager; "
            f"echo '--- /var/log/cloud-init-output.log ---'; tail -n {lines} /var/log/cloud-init-output.log"
        )
    return f"journalctl -u dremio.service -n {lines} --no-pager"


def cmd_logs(cfg: dict, args: argparse.Namespace) -> int:
    if not 1 <= args.lines <= 2000:
        raise common.LabError("--lines must be between 1 and 2000", common.EXIT_USAGE)
    iid = require_running(cfg)
    result = common.ssm_run(cfg, iid, [logs_command(args.lines, args.bootstrap)], 120, comment="dremio-lab logs")
    _print_result(result)
    return common.EXIT_OK if result.ok else common.EXIT_ERROR


# --- tunnel ------------------------------------------------------------------------


def tunnel_argv(cfg: dict, iid: str, remote_port: int, local_port: int) -> List[str]:
    params = json.dumps({"portNumber": [str(remote_port)], "localPortNumber": [str(local_port)]})
    return [
        "aws",
        "ssm",
        "start-session",
        "--region",
        cfg["region"],
        "--target",
        iid,
        "--document-name",
        "AWS-StartPortForwardingSession",
        "--parameters",
        params,
    ]


def cmd_tunnel(cfg: dict, args: argparse.Namespace) -> int:
    ports = _ports(cfg)
    remote = ports[args.port]
    local = args.local_port or remote
    if not 1 <= local <= 65535:
        raise common.LabError("--local-port must be 1-65535", common.EXIT_USAGE)
    iid = require_running(cfg)
    argv = tunnel_argv(cfg, iid, remote, local)
    hint = {
        "web": f"open http://localhost:{local} in a browser",
        "jdbc": f"JDBC URL jdbc:dremio:direct=localhost:{local}",
        "flight": f"Arrow Flight endpoint localhost:{local}",
    }[args.port]
    common.log(f"forwarding localhost:{local} -> {iid}:{remote} ({args.port}); {hint}. Ctrl+C to close.")
    if args.print_only:
        print(" ".join(argv[:-1] + ["'" + argv[-1] + "'"]))
        return common.EXIT_OK
    try:
        return subprocess.call(argv)
    except FileNotFoundError as exc:
        raise common.LabError("aws CLI not found; install AWS CLI v2 and the Session Manager plugin") from exc


# --- registration ------------------------------------------------------------------


def register(subparsers) -> None:
    configure = subparsers.add_parser(
        "configure",
        help="apply Terraform changes (image, memory, stop timeout) to the running node",
        description="Run the Terraform-managed SSM document <name>-configure on the node. It reruns the "
        "idempotent bootstrap and restarts Dremio only when its configuration changed.",
    )
    configure.add_argument("--lock-wait", type=int, default=60, help="seconds to wait for the lock (default 60)")
    configure.set_defaults(func=cmd_configure, mutates=True)

    health = subparsers.add_parser("health", help="Dremio unit/container/Web UI status on the running node")
    health.set_defaults(func=cmd_health, mutates=True)

    logs = subparsers.add_parser("logs", help="show recent Dremio (or bootstrap) logs from the node")
    logs.add_argument("--lines", type=int, default=200, help="number of lines (default 200, max 2000)")
    logs.add_argument("--bootstrap", action="store_true", help="show the bootstrap / cloud-init log instead")
    logs.set_defaults(func=cmd_logs, mutates=True)

    tunnel = subparsers.add_parser(
        "tunnel",
        help="SSM port forwarding from localhost to Dremio (web 9047 by default)",
        description="Open an SSM port-forwarding session. Needs AWS CLI v2 and the Session Manager plugin.",
    )
    tunnel.add_argument("--port", choices=PORT_NAMES, default="web", help="web (9047), jdbc (31010) or flight (32010)")
    tunnel.add_argument("--local-port", type=int, default=None, help="local port (default: same as remote)")
    tunnel.add_argument("--print-only", action="store_true", help="print the aws command instead of running it")
    tunnel.set_defaults(func=cmd_tunnel, mutates=True)
