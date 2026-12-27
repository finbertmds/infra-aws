#!/usr/bin/env python3
"""Prepare the DEV TiDB lab for the Glue jobs, through a local tunnel.

1. creates the database and runs sql/management/001_*, sql/ddl, sql/staging, sql/grants;
2. creates (or re-keys) the user etl_loader with a generated password;
3. writes the TiDB secret, and the HMAC key secret when it is still empty.

Safe to run again: tables are kept, the etl_loader password is rotated together with the
secret, an existing HMAC key is never replaced (old hashes would no longer match).
No password is printed. DEV only: the user is created without REQUIRE SSL.

    .venv/bin/python scripts/init_tidb_dev.py --port 14000 \\
        --tidb-secret-id <tidb_secret_arn> --hmac-secret-id <hmac_secret_arn>

The TiDB root password is read from TIDB_ROOT_PASSWORD, else asked for (empty = none).
"""
import argparse
import getpass
import json
import os
import re
import secrets
from pathlib import Path

import pymysql

SQL = Path(__file__).resolve().parent.parent / "sql"


def statements(path):
    text = re.sub(r"^\s*--.*$", "", path.read_text(encoding="utf-8"), flags=re.M)
    # Split on ';' only outside quotes: COMMENT strings may contain semicolons.
    return [s.strip() for s in re.findall(r"(?:'(?:[^'\\]|\\.|'')*'|[^';])+", text) if s.strip()]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", default="127.0.0.1", help="local end of the tunnel")
    p.add_argument("--port", type=int, required=True, help="local port of the tunnel")
    p.add_argument("--root-user", default="root")
    p.add_argument("--database", default="dataint")
    p.add_argument("--region", default="ap-northeast-1")
    p.add_argument("--glue-host", default="tidb.data-platform.internal", help="host the Glue jobs use")
    p.add_argument("--glue-port", type=int, default=4000)
    p.add_argument("--tidb-secret-id", required=True)
    p.add_argument("--hmac-secret-id", help="needed by customer_ri")
    a = p.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9_]{0,63}", a.database):
        p.error("--database must match [a-z][a-z0-9_]*")

    import boto3
    sm = boto3.client("secretsmanager", region_name=a.region)
    # Fail on missing credentials or a wrong id before anything changes in TiDB.
    sm.describe_secret(SecretId=a.tidb_secret_id)
    hmac_empty = bool(a.hmac_secret_id) and not sm.describe_secret(SecretId=a.hmac_secret_id).get("VersionIdsToStages")

    root_password = os.environ.get("TIDB_ROOT_PASSWORD")
    if root_password is None:
        root_password = getpass.getpass(f"TiDB password of {a.root_user} (Enter if none): ")
    conn = pymysql.connect(host=a.host, port=a.port, user=a.root_user, password=root_password,
                           charset="utf8mb4", autocommit=True, connect_timeout=10)
    password = secrets.token_urlsafe(32)
    with conn, conn.cursor() as cur:
        cur.execute(f"CREATE DATABASE IF NOT EXISTS `{a.database}`")
        cur.execute(f"USE `{a.database}`")
        files = [SQL / "management/001_etl_management.sql", *sorted((SQL / "ddl").glob("*.sql")),
                 *sorted((SQL / "staging").glob("*.sql")), *sorted((SQL / "grants").glob("*.sql"))]
        for f in files:
            for stmt in statements(f):
                cur.execute(stmt.replace("<db>", a.database))
            print(f"ok  {f.relative_to(SQL.parent)}")
        cur.execute("CREATE USER IF NOT EXISTS 'etl_loader'@'%%' IDENTIFIED BY %s", (password,))
        cur.execute("ALTER USER 'etl_loader'@'%%' IDENTIFIED BY %s", (password,))
        cur.execute("GRANT 'etl_loader_role' TO 'etl_loader'@'%'")
        cur.execute("SET DEFAULT ROLE ALL TO 'etl_loader'@'%'")
        print("ok  user etl_loader")

    sm.put_secret_value(SecretId=a.tidb_secret_id, SecretString=json.dumps({
        "host": a.glue_host, "port": a.glue_port, "username": "etl_loader",
        "password": password, "dbname": a.database}))
    print(f"ok  TiDB secret -> {a.glue_host}:{a.glue_port}/{a.database}")
    if hmac_empty:
        sm.put_secret_value(SecretId=a.hmac_secret_id,
                            SecretString=json.dumps({"hmac_key": secrets.token_urlsafe(32)}))
        print("ok  HMAC key generated")
    elif a.hmac_secret_id:
        print("--  HMAC key already set, kept")


if __name__ == "__main__":
    main()
