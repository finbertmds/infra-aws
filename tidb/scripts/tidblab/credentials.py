"""TiDB root password: set on the first deploy, kept in SSM Parameter Store.

The password is generated here and stored as a SecureString. Only its
mysql_native_password hash is sent to the control node, so the plaintext never
reaches Terraform state, Run Command history, process arguments or logs.

Interface contract: docs/contract.md. Operator notes: docs/operations-tidb.md.
"""

from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
import secrets
import shlex
import tempfile
from typing import Callable, Optional

from . import common

PASSWORD_BYTES = 24
STATE_MARKER = "TIDB_LAB_ROOT_PASSWORD="
SQL_READY_TIMEOUT = 120

# remote(script, timeout, step) runs bash on the control node, returns stdout and
# raises LabError when the script fails. Supplied by deploy.py.
Remote = Callable[[str, int, str], str]


def parameter_name(cfg: dict) -> str:
    return f"/tidb-lab/{cfg['name']}/root-password"


def native_hash(password: str) -> str:
    """mysql_native_password hash, as accepted by ALTER USER ... IDENTIFIED WITH ... AS."""
    inner = hashlib.sha1(password.encode()).digest()
    return "*" + hashlib.sha1(inner).hexdigest().upper()


# --- parameter store ------------------------------------------------------------------


def read_password(cfg: dict) -> Optional[str]:
    try:
        data = common.aws(cfg, "ssm", "get-parameter", "--name", parameter_name(cfg), "--with-decryption")
    except common.AwsCliError as exc:
        if exc.error_code == "ParameterNotFound":
            return None
        raise
    value = ((data or {}).get("Parameter") or {}).get("Value")
    if not value:
        raise common.LabError(f"SSM parameter {parameter_name(cfg)} has no value")
    return value


def store_password(cfg: dict, password: str, overwrite: bool = False) -> None:
    """Write the SecureString through a private temp file, not through argv."""
    request = {
        "Name": parameter_name(cfg),
        "Description": "TiDB root password (managed by tidb/scripts/lab.py)",
        "Type": "SecureString",
        "Value": password,
        "Overwrite": overwrite,
    }
    fd, path = tempfile.mkstemp(prefix="tidb-lab-", suffix=".json")  # mode 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(request, handle)
        common.aws(cfg, "ssm", "put-parameter", "--cli-input-json", f"file://{path}")
    finally:
        os.unlink(path)


# --- cluster --------------------------------------------------------------------------


def _sql_prelude(cfg: dict) -> str:
    host = cfg["nodes"][cfg["control_node"]]["private_ip"]
    return f"""empty_login() {{
  mysql --no-defaults --connect-timeout=5 -h {shlex.quote(host)} -P 4000 -u root --skip-password -N -e "$1" 2>&1
}}
"""


def _probe_script(cfg: dict) -> str:
    return _sql_prelude(cfg) + f"""if ! command -v mysql >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  run_logged apt-update apt-get -o DPkg::Lock::Timeout=300 update
  run_logged mysql-client apt-get -o DPkg::Lock::Timeout=300 install -y --no-install-recommends mysql-client-core-8.0
fi
deadline=$((SECONDS + {SQL_READY_TIMEOUT}))
while true; do
  if out=$(empty_login 'SELECT 1'); then
    echo "{STATE_MARKER}empty"
    exit 0
  fi
  case "$out" in
    *"ERROR 1045 "*)
      echo "{STATE_MARKER}set"
      exit 0
      ;;
  esac
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "cannot check the root login: $out" >&2
    exit 1
  fi
  sleep 3
done
"""


def _set_script(cfg: dict, password_hash: str) -> str:
    sql = f"ALTER USER 'root'@'%' IDENTIFIED WITH mysql_native_password AS '{password_hash}'"
    return _sql_prelude(cfg) + f"""if ! out=$(empty_login {shlex.quote(sql)}); then
  echo "ALTER USER failed: $out" >&2
  exit 1
fi
if out=$(empty_login 'SELECT 1'); then
  echo "root still accepts an empty password" >&2
  exit 1
fi
case "$out" in
  *"ERROR 1045 "*) echo "root password set" ;;
  *)
    echo "cannot verify the root login: $out" >&2
    exit 1
    ;;
esac
"""


def root_password_is_empty(cfg: dict, remote: Remote) -> bool:
    out = remote(_probe_script(cfg), 900, "root-password-check")
    states = [line[len(STATE_MARKER):] for line in out.splitlines() if line.startswith(STATE_MARKER)]
    if states not in (["empty"], ["set"]):
        raise common.LabError(f"unexpected root password check output:\n{out[-1000:]}")
    return states == ["empty"]


def ensure_root_password(cfg: dict, remote: Remote) -> None:
    """Give root a password if it has none. An existing password is never changed."""
    if not root_password_is_empty(cfg, remote):
        print("TiDB root already has a password; not changed.")
        if read_password(cfg) is None:
            print("It is not stored in SSM. Store it with: python3 scripts/lab.py root-password --import")
        return
    password = read_password(cfg)
    if password is None:
        # Stored first: a failure after this point never loses the password.
        password = secrets.token_urlsafe(PASSWORD_BYTES)
        store_password(cfg, password)
    remote(_set_script(cfg, native_hash(password)), 120, "root-password-set")
    print(f"TiDB root password set and stored in SSM parameter {parameter_name(cfg)}.")


# --- handler --------------------------------------------------------------------------


def _import_password(cfg: dict, overwrite: bool) -> int:
    name = parameter_name(cfg)
    if not overwrite and read_password(cfg) is not None:
        raise common.LabError(f"{name} already exists; add --overwrite to replace it", common.EXIT_PRECONDITION)
    password = getpass.getpass("Current TiDB root password: ")
    if not password:
        raise common.LabError("the password is empty; nothing was stored", common.EXIT_USAGE)
    if getpass.getpass("Repeat the password: ") != password:
        raise common.LabError("the passwords do not match; nothing was stored", common.EXIT_USAGE)
    store_password(cfg, password, overwrite=overwrite)
    common.log(f"stored in {name}. TiDB was not changed and the password was not verified; test it with:\n"
               "  python3 scripts/lab.py tunnel --exec --local-port 14000\n"
               "  mysql --comments -h 127.0.0.1 -P 14000 -u root -p")
    return common.EXIT_OK


def cmd_root_password(cfg: dict, args: argparse.Namespace) -> int:
    if args.do_import:
        return _import_password(cfg, args.overwrite)
    if args.overwrite:
        raise common.LabError("--overwrite needs --import", common.EXIT_USAGE)
    password = read_password(cfg)
    if password is None:
        raise common.LabError(
            f"{parameter_name(cfg)} does not exist. A new cluster gets it from `python3 scripts/lab.py deploy`; "
            "for a password you set yourself run `python3 scripts/lab.py root-password --import`",
            common.EXIT_PRECONDITION,
        )
    print(password)
    return common.EXIT_OK


def register(subparsers) -> None:
    p = subparsers.add_parser(
        "root-password",
        help="print the TiDB root password stored in SSM, or store one you set yourself",
        description="Print the stored TiDB root password (only the password goes to stdout).",
    )
    p.add_argument("--import", dest="do_import", action="store_true",
                   help="prompt for the current root password and store it; does not change TiDB")
    p.add_argument("--overwrite", action="store_true", help="with --import: replace the stored password")
    # mutates: verify the AWS account before touching the secret, also when reading it.
    p.set_defaults(func=cmd_root_password, mutates=True)
