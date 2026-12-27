"""TiDB deployment commands and SSM port forwarding for SQL and dashboards.

Everything runs on the nodes through SSM Run Command; no SSH from the laptop.
TiUP lives on the control node (cfg["control_node"]) as user ubuntu. The SSH key
TiUP uses is generated on the control node; only its public half is copied to the
other nodes, and it never goes through Terraform, state or user data.

Interface contract: docs/contract.md. Operator notes: docs/operations-tidb.md.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import shlex
from pathlib import Path
from typing import Dict, List, Optional, Sequence

from . import common, credentials

REMOTE_DIR = Path(__file__).resolve().parents[1] / "remote"
SERVICES_SCRIPT_SRC = REMOTE_DIR / "tidb-lab-services.sh"
TIUP_SETUP_SRC = REMOTE_DIR / "tiup-setup.sh"

TIUP_USER = "ubuntu"
TIUP_HOME = f"/home/{TIUP_USER}"
TIUP = f"{TIUP_HOME}/.tiup/bin/tiup"
SSH_KEY = f"{TIUP_HOME}/.ssh/tidb_lab_ed25519"
LAB_DIR = f"{TIUP_HOME}/tidb-lab"
LOG_DIR = f"{LAB_DIR}/logs"
TOPOLOGY_PATH = f"{LAB_DIR}/topology.yaml"
SERVICES_ENV = "/etc/tidb-lab/services.env"

ROLE_ORDER = ("pd", "tikv", "tidb", "tiflash", "tiproxy")
ROLE_PORTS = {"pd": 2379, "tikv": 20160, "tidb": 4000, "tiflash": 9000, "tiproxy": 6000}

SSM_READY_TIMEOUT = 180
TAIL_LINES = 60

PUBKEY_RE = re.compile(r"^ssh-ed25519 [A-Za-z0-9+/]+={0,3}(?: [\w.@-]+)?$")
DEPLOYED_MARKER = "TIDB_LAB_DEPLOYED="


# --- remote command helpers --------------------------------------------------------

PRELUDE = f"""# shellcheck disable=SC2034,SC2329  # shared helpers; not every step uses them
set -euo pipefail
U() {{ sudo -u {TIUP_USER} -H "$@"; }}
TIUP={TIUP}
LAB={LAB_DIR}
LOGS={LOG_DIR}
lab_dirs() {{ install -d -o {TIUP_USER} -g {TIUP_USER} -m 0755 "$LAB" "$LOGS"; }}
# run_logged NAME CMD...: full output goes to a log file, the tail goes to SSM.
run_logged() {{
  local name=$1; shift
  local log
  lab_dirs
  log="$LOGS/$name-$(date -u +%Y%m%dT%H%M%SZ).log"
  local rc=0
  "$@" >"$log" 2>&1 || rc=$?
  chown {TIUP_USER}:{TIUP_USER} "$log"
  echo "--- last {TAIL_LINES} lines of $log (exit $rc) ---"
  tail -n {TAIL_LINES} "$log"
  return "$rc"
}}
"""

HEREDOC_END = "TIDB_LAB_SCRIPT_EOF"


def _b64(text: str) -> str:
    return base64.b64encode(text.encode()).decode()


def remote_commands(script: str) -> List[str]:
    """Wrap a bash script for AWS-RunShellScript (which runs commands with sh).

    The script is written to a temp file with a quoted heredoc and run by bash,
    so it stays readable in the SSM console and its stdin stays free.
    """
    body = PRELUDE + script
    if any(line.strip() == HEREDOC_END for line in body.splitlines()):
        raise common.LabError("remote script contains the heredoc terminator")
    return [
        'f=$(mktemp /tmp/tidb-lab.XXXXXX)',
        f"cat > \"$f\" <<'{HEREDOC_END}'",
        *body.splitlines(),
        HEREDOC_END,
        'bash "$f"; rc=$?; rm -f "$f"; exit $rc',
    ]


def run_remote(cfg: dict, node_key: str, script: str, timeout: int, step: str) -> common.SsmResult:
    instance_id = cfg["nodes"][node_key]["instance_id"]
    common.log(f"{step}: running on {node_key} ({instance_id}), timeout {timeout}s")
    return common.ssm_run(cfg, instance_id, remote_commands(script), timeout, comment=f"tidb-lab {step}")


def _require_ok(result: common.SsmResult, step: str, node_key: str, hint: str = "") -> common.SsmResult:
    if result.ok:
        return result
    detail = (result.stdout[-3000:] + "\n" + result.stderr[-3000:]).strip()
    message = f"{step} failed on {node_key} (status {result.status}, exit {result.exit_code})"
    if hint:
        message += f"; {hint}"
    if detail:
        message += f"\n{detail}"
    raise common.LabError(message)


def _echo(result: common.SsmResult) -> None:
    text = (result.stdout or "").rstrip()
    if text:
        print(text)


# --- config helpers -----------------------------------------------------------------


def tiup_cluster_name(cfg: dict) -> str:
    return cfg["tiup_cluster_name"]


def pd_hosts(cfg: dict) -> List[str]:
    return [cfg["nodes"][k]["private_ip"] for k in common.node_keys(cfg, "pd")]


def expected_max_replicas(cfg: dict) -> Optional[int]:
    match = re.search(r"replication\.max-replicas:\s*(\d+)", cfg.get("topology_yaml", ""))
    return int(match.group(1)) if match else None


def render_scale_out_yaml(cfg: dict, keys: Sequence[str]) -> str:
    """Scale-out topology for the given node keys, same conventions as the Terraform template."""
    by_role: Dict[str, List[str]] = {}
    for key in common.node_keys(cfg):
        if key in keys:
            node = cfg["nodes"][key]
            by_role.setdefault(node["role"], []).append(node["private_ip"])
    lines = [f"# TiUP scale-out for {', '.join(sorted(keys, key=common._node_sort_key))}"]
    for role in ROLE_ORDER:
        if role in by_role:
            lines.append("")
            lines.append(f"{role}_servers:")
            lines.extend(f"  - host: {ip}" for ip in by_role[role])
    return "\n".join(lines) + "\n"


# --- preconditions -------------------------------------------------------------------


def require_running(cfg: dict, keys: Optional[Sequence[str]] = None) -> None:
    keys = list(keys) if keys is not None else common.node_keys(cfg)
    ids = [cfg["nodes"][k]["instance_id"] for k in keys]
    states = common.instance_states(cfg, ids)
    stopped = [f"{k}={states[cfg['nodes'][k]['instance_id']]}" for k in keys
               if states[cfg["nodes"][k]["instance_id"]] != "running"]
    if stopped:
        raise common.LabError(
            "instances are not running (" + ", ".join(stopped) + "); run `python3 scripts/lab.py start` first",
            common.EXIT_PRECONDITION,
        )
    try:
        common.wait_ssm_online(cfg, ids, timeout=SSM_READY_TIMEOUT)
    except common.TimeoutError_ as exc:
        raise common.LabError(
            f"{exc}; run `python3 scripts/lab.py start` and wait until status shows SSM online",
            common.EXIT_PRECONDITION,
        ) from exc


# --- steps -------------------------------------------------------------------------


def ensure_ssh_key(cfg: dict) -> str:
    """Generate the TiUP SSH key on the control node if needed; return the public key."""
    script = f"""KEY={SSH_KEY}
U install -d -m 0700 {TIUP_HOME}/.ssh
if [ ! -f "$KEY" ]; then
  U ssh-keygen -q -t ed25519 -N '' -C tidb-lab-tiup -f "$KEY"
fi
U cat "$KEY.pub"
"""
    node = cfg["control_node"]
    result = _require_ok(run_remote(cfg, node, script, 120, "ssh-key"), "SSH key generation", node)
    keys = [line.strip() for line in result.stdout.splitlines() if PUBKEY_RE.match(line.strip())]
    if not keys:
        raise common.LabError(f"no ed25519 public key in the output of {node}:\n{result.stdout[-1000:]}")
    return keys[-1]


def authorize_key(cfg: dict, keys: Sequence[str], public_key: str) -> None:
    """Append the public key to ubuntu's authorized_keys on each node (idempotent)."""
    if not PUBKEY_RE.match(public_key):
        raise common.LabError("refusing to distribute something that is not an ed25519 public key")
    script = f"""PUB={shlex.quote(public_key)}
AUTH={TIUP_HOME}/.ssh/authorized_keys
U install -d -m 0700 {TIUP_HOME}/.ssh
U touch "$AUTH"
chmod 0600 "$AUTH"
if grep -qxF "$PUB" "$AUTH"; then
  echo "key already authorized"
else
  printf '%s\\n' "$PUB" | U tee -a "$AUTH" >/dev/null
  echo "key authorized"
fi
"""
    for key in keys:
        _require_ok(run_remote(cfg, key, script, 120, f"authorize-key {key}"), "SSH public key distribution", key)


def install_tiup(cfg: dict) -> None:
    setup = TIUP_SETUP_SRC.read_text()
    script = f"""SETUP=$(mktemp /tmp/tiup-setup.XXXXXX.sh)
printf '%s' '{_b64(setup)}' | base64 -d > "$SETUP"
chmod 0755 "$SETUP"
rc=0
run_logged tiup-setup U bash "$SETUP" {shlex.quote(cfg["tidb_version"])} || rc=$?
rm -f "$SETUP"
exit "$rc"
"""
    node = cfg["control_node"]
    _echo(_require_ok(run_remote(cfg, node, script, 900, "tiup-setup"), "TiUP installation", node,
                      "the control node needs outbound HTTPS to tiup-mirrors.pingcap.com"))


def write_control_files(cfg: dict) -> None:
    """Write topology.yaml and install the services script and its config."""
    services = SERVICES_SCRIPT_SRC.read_text()
    env = f"CLUSTER_NAME={tiup_cluster_name(cfg)}\nTIUP_USER={TIUP_USER}\n"
    script = f"""lab_dirs
printf '%s' '{_b64(cfg["topology_yaml"])}' | base64 -d | U tee {TOPOLOGY_PATH} >/dev/null
install -d -m 0755 /etc/tidb-lab
printf '%s' '{_b64(env)}' | base64 -d > {SERVICES_ENV}
chmod 0644 {SERVICES_ENV}
tmp=$(mktemp)
printf '%s' '{_b64(services)}' | base64 -d > "$tmp"
install -m 0755 -o root -g root "$tmp" {common.SERVICES_SCRIPT}
rm -f "$tmp"
echo "wrote {TOPOLOGY_PATH}, {SERVICES_ENV}, {common.SERVICES_SCRIPT}"
"""
    node = cfg["control_node"]
    _echo(_require_ok(run_remote(cfg, node, script, 120, "write-files"), "writing control files", node))


def display(cfg: dict, fmt_json: bool = False) -> Optional[str]:
    """Return `tiup cluster display` output, or None when the cluster is not deployed."""
    name = shlex.quote(tiup_cluster_name(cfg))
    fmt = " --format json" if fmt_json else ""
    script = f"""if [ -x "$TIUP" ] && out=$(U "$TIUP" cluster display {name}{fmt} 2>&1); then
  echo "{DEPLOYED_MARKER}yes"
  printf '%s\\n' "$out"
else
  echo "{DEPLOYED_MARKER}no"
fi
"""
    node = cfg["control_node"]
    result = _require_ok(run_remote(cfg, node, script, 300, "display"), "tiup cluster display", node)
    lines = result.stdout.splitlines()
    marker = next((line for line in lines if line.startswith(DEPLOYED_MARKER)), None)
    if marker is None:
        raise common.LabError(f"unexpected display output from {node}:\n{result.stdout[-1000:]}")
    if marker != f"{DEPLOYED_MARKER}yes":
        return None
    return "\n".join(line for line in lines if not line.startswith(DEPLOYED_MARKER))


def present_hosts(display_output: str) -> Dict[str, str]:
    """Map host IP -> role for the instances listed by `tiup cluster display`."""
    hosts: Dict[str, str] = {}
    start = display_output.find("{")
    if start >= 0:
        try:
            data = json.loads(display_output[start:])
            for inst in data.get("instances", []):
                if inst.get("host"):
                    hosts[inst["host"]] = inst.get("role", "")
            return hosts
        except ValueError:
            pass
    for match in re.finditer(r"^(\d+\.\d+\.\d+\.\d+):\d+\s+(\S+)", display_output, re.M):
        hosts.setdefault(match.group(1), match.group(2))
    return hosts


def tiup_check_and_deploy(cfg: dict) -> None:
    name = shlex.quote(tiup_cluster_name(cfg))
    version = shlex.quote(cfg["tidb_version"])
    script = f"""# Warnings from the environment check are expected on small lab instances.
run_logged tiup-check U "$TIUP" cluster check {TOPOLOGY_PATH} --apply --user {TIUP_USER} -i {SSH_KEY} \\
  || echo "WARNING: tiup cluster check reported problems; continuing (see the log above)"
run_logged tiup-deploy U "$TIUP" cluster deploy {name} {version} {TOPOLOGY_PATH} --user {TIUP_USER} -i {SSH_KEY} --yes
"""
    node = cfg["control_node"]
    _echo(_require_ok(run_remote(cfg, node, script, 2400, "tiup-deploy"), "tiup cluster deploy", node,
                      f"see {LOG_DIR} on {node}"))


def start_core(cfg: dict) -> None:
    """Start everything SQL needs except TiProxy, which may be reachable from the Internet."""
    name = shlex.quote(tiup_cluster_name(cfg))
    script = f"""run_logged tiup-start-core U "$TIUP" cluster start {name} -R pd,tikv,tiflash,tidb
"""
    node = cfg["control_node"]
    _echo(_require_ok(run_remote(cfg, node, script, 1800, "start-core"), "starting PD, TiKV and TiDB", node,
                      f"see {LOG_DIR}"))


def set_root_password(cfg: dict) -> None:
    node = cfg["control_node"]

    def remote(script: str, timeout: int, step: str) -> str:
        return _require_ok(run_remote(cfg, node, script, timeout, step), step, node).stdout

    credentials.ensure_root_password(cfg, remote)


def services(cfg: dict, action: str, timeout: int = 1800) -> common.SsmResult:
    script = f"""run_logged services-{action} {common.SERVICES_SCRIPT} {action}
"""
    return run_remote(cfg, cfg["control_node"], script, timeout, f"services-{action}")


def pd_query(cfg: dict, args: str) -> common.SsmResult:
    pd = pd_hosts(cfg)[0]
    version = shlex.quote(cfg["tidb_version"])
    script = f"""U "$TIUP" ctl:{version} pd -u http://{pd}:2379 {args}
"""
    return run_remote(cfg, cfg["control_node"], script, 600, f"pd-ctl {args.split()[0]}")


def replication_max_replicas(cfg: dict) -> int:
    result = _require_ok(pd_query(cfg, "config show replication"), "pd-ctl config show replication", cfg["control_node"])
    match = re.search(r'"max-replicas"\s*:\s*(\d+)', result.stdout)
    if not match:
        raise common.LabError(f"cannot read max-replicas from pd-ctl output:\n{result.stdout[-1000:]}")
    return int(match.group(1))


def store_count(cfg: dict) -> Optional[int]:
    result = pd_query(cfg, "store")
    if not result.ok:
        common.log(f"WARNING: pd-ctl store failed (exit {result.exit_code})")
        return None
    match = re.search(r'"count"\s*:\s*(\d+)', result.stdout)
    return int(match.group(1)) if match else None


def verify_replicas(cfg: dict) -> int:
    actual = replication_max_replicas(cfg)
    expected = expected_max_replicas(cfg)
    print(f"PD replication.max-replicas: {actual} (topology: {expected})")
    if expected is not None and actual != expected:
        pd = pd_hosts(cfg)[0]
        common.log(
            f"ERROR: PD max-replicas is {actual} but the topology says {expected}. Apply it with:\n"
            f"  sudo -u {TIUP_USER} -H {TIUP} ctl:{cfg['tidb_version']} pd -u http://{pd}:2379 "
            f"config set max-replicas {expected}\n"
            "(run on the control node through SSM; see docs/operations-tidb.md)"
        )
        return common.EXIT_ERROR
    return common.EXIT_OK


# --- handlers ----------------------------------------------------------------------


def cmd_deploy(cfg: dict, args: argparse.Namespace) -> int:
    require_running(cfg)
    all_keys = common.node_keys(cfg)

    common.log("step 1/10: SSH key on the control node")
    public_key = ensure_ssh_key(cfg)
    print(f"TiUP public key: {public_key}")

    common.log("step 2/10: authorize the public key on every node")
    authorize_key(cfg, all_keys, public_key)

    common.log("step 3/10: install TiUP")
    install_tiup(cfg)

    common.log("step 4-5/10: write topology and install tidb-lab-services")
    write_control_files(cfg)

    common.log("step 6/10: tiup cluster check + deploy")
    if display(cfg) is not None:
        print(f"Cluster {tiup_cluster_name(cfg)} is already deployed; skipping tiup cluster deploy. "
              "Use scale-out to add nodes.")
    else:
        tiup_check_and_deploy(cfg)

    common.log("step 7/10: start PD, TiKV, TiFlash and TiDB")
    start_core(cfg)

    common.log("step 8/10: root password (before TiProxy accepts clients)")
    set_root_password(cfg)

    common.log("step 9/10: start all services")
    result = services(cfg, "start")
    _echo(result)
    _require_ok(result, "tidb-lab-services start", cfg["control_node"], f"see {LOG_DIR}")

    common.log("step 10/10: verify")
    out = display(cfg)
    if out is None:
        raise common.LabError("cluster is not visible to tiup cluster display after deploy")
    print(out)
    rc = verify_replicas(cfg)
    if rc == 0:
        print("Deploy finished. SQL access: python3 scripts/lab.py tunnel")
        print("Root password: python3 scripts/lab.py root-password")
    return rc


def cmd_scale_out(cfg: dict, args: argparse.Namespace) -> int:
    keys = [k.strip() for k in args.nodes.split(",") if k.strip()]
    if not keys:
        raise common.LabError("--nodes is empty", common.EXIT_USAGE)
    unknown = [k for k in keys if k not in cfg["nodes"]]
    if unknown:
        raise common.LabError(
            f"unknown node(s): {', '.join(unknown)}; raise the role count in Terraform and apply first "
            f"(known: {', '.join(common.node_keys(cfg))})",
            common.EXIT_USAGE,
        )
    if cfg["control_node"] in keys:
        raise common.LabError(f"{cfg['control_node']} is the control node; it is part of the initial deploy",
                              common.EXIT_USAGE)

    require_running(cfg)
    out = display(cfg, fmt_json=True)
    if out is None:
        raise common.LabError("cluster is not deployed; run `python3 scripts/lab.py deploy` first",
                              common.EXIT_PRECONDITION)
    present = present_hosts(out)
    already = [k for k in keys if cfg["nodes"][k]["private_ip"] in present]
    if already:
        raise common.LabError(f"already in the cluster: {', '.join(already)}", common.EXIT_USAGE)

    public_key = ensure_ssh_key(cfg)
    authorize_key(cfg, keys, public_key)

    yaml_text = render_scale_out_yaml(cfg, keys)
    print(yaml_text)
    name = shlex.quote(tiup_cluster_name(cfg))
    path = f"{LAB_DIR}/scale-out-$(date -u +%Y%m%dT%H%M%SZ).yaml"
    script = f"""lab_dirs
SO="{path}"
printf '%s' '{_b64(yaml_text)}' | base64 -d | U tee "$SO" >/dev/null
run_logged tiup-check-scale-out U "$TIUP" cluster check {name} "$SO" --cluster --apply --user {TIUP_USER} -i {SSH_KEY} \\
  || echo "WARNING: tiup cluster check reported problems; continuing"
run_logged tiup-scale-out U "$TIUP" cluster scale-out {name} "$SO" --user {TIUP_USER} -i {SSH_KEY} --yes
"""
    node = cfg["control_node"]
    _echo(_require_ok(run_remote(cfg, node, script, 2400, "tiup-scale-out"), "tiup cluster scale-out", node,
                      f"see {LOG_DIR} on {node}"))

    tikv_after = {ip for ip, role in present.items() if role == "tikv"}
    tikv_after |= {cfg["nodes"][k]["private_ip"] for k in keys if cfg["nodes"][k]["role"] == "tikv"}
    print(f"Scale-out finished. TiKV instances now: {len(tikv_after)}.")
    if len(tikv_after) >= 3:
        print(
            "Reminder: with 3 or more TiKV, set pd_max_replicas = 3 in Terraform and apply, then raise PD\n"
            "max-replicas with pd-ctl and wait until every region has 3 peers (docs/operations-tidb.md).\n"
            "Verify with: python3 scripts/lab.py check"
        )
    return 0


def cmd_check(cfg: dict, args: argparse.Namespace) -> int:
    require_running(cfg, [cfg["control_node"]])
    result = run_remote(
        cfg, cfg["control_node"],
        f"if [ ! -x {common.SERVICES_SCRIPT} ]; then echo 'tidb-lab-services is not installed'; exit 3; fi\n"
        f"{common.SERVICES_SCRIPT} status\n",
        600, "check",
    )
    _echo(result)
    if result.exit_code == 3:
        common.log("cluster is not deployed; run `python3 scripts/lab.py deploy`")
        return common.EXIT_PRECONDITION
    _require_ok(result, "tidb-lab-services status", cfg["control_node"])
    rc = verify_replicas(cfg)
    count = store_count(cfg)
    if count is not None:
        tikv = len(common.node_keys(cfg, "tikv"))
        print(f"PD store count: {count} (TiKV nodes in Terraform: {tikv}; TiFlash also registers as a store)")
    return rc


def cmd_topology(cfg: dict, args: argparse.Namespace) -> int:
    print(cfg["topology_yaml"], end="" if cfg["topology_yaml"].endswith("\n") else "\n")
    return 0


def tunnel_argv(cfg: dict, local_port: int, *, remote_port: int = 4000, instance_id: Optional[str] = None) -> List[str]:
    params = json.dumps({"portNumber": [str(remote_port)], "localPortNumber": [str(local_port)]}, separators=(",", ":"))
    return [
        "aws", "ssm", "start-session",
        "--target", instance_id if instance_id is not None else common.control_instance_id(cfg),
        "--document-name", "AWS-StartPortForwardingSession",
        "--parameters", params,
        "--region", cfg["region"],
    ]


def cmd_tunnel(cfg: dict, args: argparse.Namespace) -> int:
    instance_id = None
    if args.command == "tunnel-dashboard":
        pd_keys = common.node_keys(cfg, "pd")
        if not pd_keys:
            raise common.LabError("no PD nodes in lab_config; apply the lab Terraform configuration first")
        node = args.pd_node or pd_keys[0]
        if node not in pd_keys:
            raise common.LabError(f"unknown PD node {node!r}; choose one of: {', '.join(pd_keys)}", common.EXIT_USAGE)
        instance_id = cfg["nodes"][node]["instance_id"]

    argv = tunnel_argv(cfg, args.local_port, remote_port=args.remote_port, instance_id=instance_id)
    url = f"http://127.0.0.1:{args.local_port}{args.path}" if args.path is not None else None
    if args.exec:
        common.log("starting SSM port forwarding; press Ctrl+C to close it")
        if url:
            common.log(f"open {url} once the tunnel is ready")
        os.execvp(argv[0], argv)
    print(f"# Port forwarding to {args.service} (needs the Session Manager plugin for AWS CLI):")
    print(" ".join(shlex.quote(a) for a in argv))
    if url:
        print(f"# Open {url} once the tunnel is ready.")
    else:
        print("# In another terminal:")
        print(f"mysql --comments -h 127.0.0.1 -P {args.local_port} -u root -p")
    return 0


def register(subparsers) -> None:
    p = subparsers.add_parser("deploy", help="install TiUP on the control node and deploy/start the cluster")
    p.set_defaults(func=cmd_deploy, mutates=True)

    p = subparsers.add_parser("scale-out", help="add Terraform-created nodes to the TiUP cluster")
    p.add_argument("--nodes", required=True, help="comma-separated node keys, e.g. tikv-2,tikv-3")
    p.set_defaults(func=cmd_scale_out, mutates=True)

    p = subparsers.add_parser("check", help="show cluster status, PD replication and store count")
    p.set_defaults(func=cmd_check, mutates=True)

    p = subparsers.add_parser("topology", help="print the TiUP topology rendered by Terraform")
    p.set_defaults(func=cmd_topology, mutates=False)

    for command, service, port, path in (
        ("tunnel", "TiDB", 4000, None),
        ("tunnel-dashboard", "TiDB Dashboard", 2379, "/dashboard/"),
        ("tunnel-grafana", "Grafana", 3000, "/"),
    ):
        p = subparsers.add_parser(command, help=f"print (or run with --exec) the SSM tunnel for {service}")
        p.add_argument("--local-port", type=int, default=port, help=f"local port (default {port})")
        p.add_argument("--exec", action="store_true", help="run the port forwarding session now")
        p.set_defaults(func=cmd_tunnel, mutates=False, service=service, remote_port=port, path=path)
        if command == "tunnel-dashboard":
            p.add_argument("--pd-node", help="PD node hosting the Dashboard (default: first configured PD)")
