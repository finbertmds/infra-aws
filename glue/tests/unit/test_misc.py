import hashlib
import hmac
import io
import json
import logging
from datetime import date

import pytest

from etl_framework.custom import load_plugin
from etl_framework.custom.customer_ri import row_hook as customer_hook
from etl_framework.custom.pos_transaction import derive_bumon, derive_syohin
from etl_framework.exceptions import ConfigError
from etl_framework.glue_context import JobArgs, parse_argv
from etl_framework.logger import JsonFormatter, get_logger, redact
from etl_framework.tidb_client import TiDBClient
from etl_framework.exceptions import DatabaseError


@pytest.mark.parametrize("code, default, expected", [
    ("0058195", "58", "45"), ("0058231", "58", "45"), ("0058232", "58", "58"),
    ("0058264", "58", "45"), ("0058650", "58", "45"), ("0058800", "58", "48"),
    ("0058955", "58", "48"), ("0058956", "58", "58"), (None, "12", "12"),
])
def test_bumon_ranges(code, default, expected):
    assert derive_bumon(code, default) == expected


@pytest.mark.parametrize("cls, expected", [("10", "ABCD"), ("30", "ABCD"), ("31", "1234567"), ("09", "1234567")])
def test_syohin_rule(cls, expected):
    assert derive_syohin(cls, "ABCD", "1234567") == expected


def test_customer_phone_hash():
    key = b"k"
    rec = {"phone_area": "03", "phone_city": "1234", "phone_local": "5678", "phone_hash": None}
    assert customer_hook(rec, 1, key) == []
    assert rec == {"phone_hash": hmac.new(key, b"0312345678", hashlib.sha256).hexdigest()}
    rec = {"phone_area": "03", "phone_city": "1", "phone_local": "2"}
    assert customer_hook(rec, 1, key)[0][1] == "INVALID_PHONE"


def test_unknown_plugin():
    with pytest.raises(ConfigError):
        load_plugin("does_not_exist")


def test_parse_argv_glue_style():
    a = parse_argv(["script.py", "--DATASET", "x", "--job-run-id", "jr_1", "--FLAG", "--K=V"])
    assert a == {"DATASET": "x", "JOB_RUN_ID": "jr_1", "FLAG": "true", "K": "V"}


def test_job_args_defaults_and_validation():
    a = JobArgs.from_argv(["--DATASET", "d", "--CONFIG_URI", "s3://b/c/", "--DATA_BUCKET", "b",
                           "--S3_KEY", "raw/d/x", "--RUN_DATE", "2026-12-17", "--S3_VERSION_ID", "none"])
    assert (a.trigger, a.run_date, a.s3_version_id, a.force_rerun, a.tls) == ("event", date(2026, 12, 17), None, False, True)
    with pytest.raises(ConfigError):
        JobArgs.from_argv(["--DATASET", "d"])
    with pytest.raises(ConfigError):
        JobArgs.from_argv(["--DATASET", "d", "--CONFIG_URI", "x", "--DATA_BUCKET", "b", "--RUN_DATE", "17/12/2026"])


def test_logger_is_json_and_redacts_secrets():
    stream = io.StringIO()
    logger = logging.getLogger("etl.test.redact")
    h = logging.StreamHandler(stream)
    h.setFormatter(JsonFormatter())
    logger.addHandler(h)
    logger.setLevel(logging.INFO)
    from etl_framework.logger import ContextLogger
    ContextLogger(logger, {"dataset": "d"}).info("hello", ctx={"password": "p", "nested": {"secret_key": "s"}})
    line = json.loads(stream.getvalue())
    assert line["msg"] == "hello" and line["dataset"] == "d"
    assert line["password"] == "***" and line["nested"]["secret_key"] == "***"
    assert redact({"db_password": "x", "rows": 3}) == {"db_password": "***", "rows": 3}


def test_db_connect_retries_transient_errors_only():
    import pymysql
    attempts = []

    def connect():
        attempts.append(1)
        raise pymysql.err.OperationalError(2003, "can't connect")

    client = TiDBClient(connect, retries=2, sleep=lambda s: None)
    with pytest.raises(DatabaseError):
        _ = client.conn
    assert len(attempts) == 3

    attempts.clear()

    def denied():
        attempts.append(1)
        raise pymysql.err.OperationalError(1045, "access denied")

    with pytest.raises(DatabaseError):
        _ = TiDBClient(denied, retries=3, sleep=lambda s: None).conn
    assert len(attempts) == 1


def test_tls_is_on_by_default(monkeypatch):
    import pymysql
    seen = {}
    monkeypatch.setattr(pymysql, "connect", lambda **kw: seen.update(kw))
    from etl_framework.tidb_client import connect_pymysql
    connect_pymysql({"host": "h", "username": "u", "password": "p"})
    assert seen["ssl_verify_cert"] and seen["ssl_verify_identity"] and "ssl" not in seen
