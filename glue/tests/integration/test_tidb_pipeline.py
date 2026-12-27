"""Integration tests against a real *local* TiDB (docker/docker-compose.yml).

Skipped unless TIDB_HOST is set. Never point these at a shared or production database:
the test creates and drops its own schema (TIDB_DATABASE, default etl_it).

    docker compose -f docker/docker-compose.yml up -d tidb
    $env:TIDB_HOST="127.0.0.1"; $env:TIDB_TLS="false"; pytest -m integration
"""
import os
import re
from datetime import date
from pathlib import Path

import pytest

from etl_framework.custom import load_plugin
from etl_framework.exceptions import DataQualityError
from etl_framework.glue_context import JobArgs
from etl_framework.pipeline import IngestPipeline, RunContext
from etl_framework.python_stager import python_stager
from etl_framework.tidb_client import TiDBClient, connect_pymysql
from helpers import ROOT, SAMPLES, TEST_HMAC_KEY, FakeS3, cfg

pytestmark = [pytest.mark.integration,
              pytest.mark.skipif(not os.environ.get("TIDB_HOST"), reason="TIDB_HOST not set (local TiDB only)")]

DB_NAME = os.environ.get("TIDB_DATABASE", "etl_it")
BUCKET = "it-data"


def _secret(db=None):
    return {"host": os.environ["TIDB_HOST"], "port": os.environ.get("TIDB_PORT", "4000"),
            "username": os.environ.get("TIDB_USER", "root"), "password": os.environ.get("TIDB_PASSWORD", ""),
            "dbname": db}


def _statements(path: Path):
    text = re.sub(r"^\s*--.*$", "", path.read_text(encoding="utf-8"), flags=re.M)
    # Split on ';' only outside quotes: column COMMENT strings may contain semicolons.
    parts = re.findall(r"(?:'(?:[^'\\]|\\.|'')*'|[^';])+", text)
    return [s.strip() for s in parts if s.strip()]


@pytest.fixture(scope="module")
def db():
    tls = os.environ.get("TIDB_TLS", "false").lower() == "true"
    admin = TiDBClient(lambda: connect_pymysql(_secret(), tls=tls))
    if not re.fullmatch(r"etl_it\w*|etl_local\w*", DB_NAME):
        pytest.fail("refusing to run against a database not named etl_it* / etl_local*")
    admin.execute(f"DROP DATABASE IF EXISTS `{DB_NAME}`")
    admin.execute(f"CREATE DATABASE `{DB_NAME}`")
    admin.close()
    client = TiDBClient(lambda: connect_pymysql(_secret(DB_NAME), tls=tls))
    for folder in ("management", "ddl", "staging"):
        for f in sorted((ROOT / "sql" / folder).glob("*.sql")):
            if f.name.startswith("9"):
                continue
            for stmt in _statements(f):
                client.execute(stmt)
    yield client
    client.close()


def _run(db, tmp_path, dataset, key, path, version="v1", **extra):
    s3 = FakeS3(tmp_path)
    s3.add(BUCKET, key, path, version)
    argv = ["--DATASET", dataset, "--CONFIG_URI", "local", "--DATA_BUCKET", BUCKET, "--S3_KEY", key,
            "--S3_VERSION_ID", version, "--JOB_RUN_ID", f"it-{tmp_path.name}"]
    for k, v in extra.items():
        argv += [f"--{k.upper()}", v]
    c = cfg(dataset)
    ctx = RunContext(cfg=c, args=JobArgs.from_argv(argv), s3=s3, db=db, hmac_key=TEST_HMAC_KEY,
                     plugin=load_plugin(c.custom))
    return IngestPipeline(ctx, python_stager).run()


def test_snapshot_publish_duplicate_and_failure(db, tmp_path):
    ok = SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217090000.tsv"
    s = _run(db, tmp_path / "a", "ms_line_col", "raw/ms_line_col/MS_LINE_COL_20261217090000.tsv", ok)
    assert s.status == "SUCCESS"
    assert db.query_one("SELECT COUNT(*) FROM ms_line_col")[0] == 4
    assert db.query_one("SELECT nm_line FROM ms_line_col WHERE cd_line = '000001'")[0] == "青果"

    again = _run(db, tmp_path / "b", "ms_line_col", "raw/ms_line_col/MS_LINE_COL_20261217090000.tsv", ok)
    assert again.status == "SKIPPED"

    bad = SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217100000.tsv"
    with pytest.raises(DataQualityError):
        _run(db, tmp_path / "c", "ms_line_col", "raw/ms_line_col/MS_LINE_COL_20261217100000.tsv", bad)
    assert db.query_one("SELECT COUNT(*) FROM ms_line_col")[0] == 4          # previous snapshot kept
    assert db.query_one("SELECT COUNT(*) FROM stg_ms_line_col")[0] == 0
    assert db.query_one("SELECT COUNT(*) FROM etl_error_detail")[0] >= 5


def test_calendar_upsert_out_of_order(db, tmp_path):
    path = SAMPLES / "ms_calendar_tenpo/input/MS_CALENDAR_TENPO_20261217090000.csv"
    s = _run(db, tmp_path / "a", "ms_calendar_tenpo", "raw/ms_calendar_tenpo/MS_CALENDAR_TENPO_20261217090000.csv", path)
    assert (s.status, s.valid_rows, s.error_rows) == ("SUCCESS", 20, 5)
    row = db.query_one("SELECT nm_tenki_pm, cd_tenpo_eda FROM ms_calendar_tenpo WHERE dt_eigyo_ymd=%s AND cd_tenpo=%s",
                       (date(2026, 12, 1), "01234"))
    assert row == ("雨", "01")
    # an OLDER file with different content must not overwrite newer rows
    s2 = _run(db, tmp_path / "b", "ms_calendar_tenpo", "raw/ms_calendar_tenpo/MS_CALENDAR_TENPO_20261201000000.csv", path,
              version="v-old")
    assert s2.status == "SUCCESS"
    assert db.query_one("SELECT COUNT(*) FROM ms_calendar_tenpo WHERE source_ts < '2026-12-17'")[0] == 0


def test_customer_upsert_with_hashes(db, tmp_path):
    path = SAMPLES / "customer_ri/input/CustomerRI_20261217090000.csv"
    s = _run(db, tmp_path, "customer_ri", "raw/customer_ri/CustomerRI_20261217090000.csv", path)
    assert s.status == "SUCCESS" and s.error_rows == 5
    assert db.query_one("SELECT point_balance FROM customer_ri WHERE card_number='9000000000000001'")[0] == 999
    assert db.query_one("SELECT COUNT(*) FROM customer_ri WHERE email_hash LIKE '%@%'")[0] == 0
    assert db.query_one("SELECT COUNT(*) FROM customer_ri WHERE phone_hash IS NOT NULL")[0] > 0
