"""Executor-side functions of the Spark runtime, run as plain Python (no pyspark needed)."""
import json
from contextlib import contextmanager

import pytest

from etl_framework.spark.partition import ERR, OK, process_partition, write_partition
from helpers import SAMPLES, TEST_HMAC_KEY, cfg, process_file


def lines_of(path, file_idx=0):
    with open(path, "rb") as f:
        for n, raw in enumerate(f.read().split(b"\n"), 1):
            if raw or n == 1:
                yield file_idx, n, raw   # same shape as sc.textFile(use_unicode=False).zipWithIndex()


@pytest.mark.parametrize("name, path, key", [
    ("customer_ri", SAMPLES / "customer_ri/input/CustomerRI_20261217090000.csv", TEST_HMAC_KEY),
    ("pos_transaction", SAMPLES / "pos_transaction/input/SFFS0100_003_20261217011000.dat", None),
    ("ms_calendar_tenpo", SAMPLES / "ms_calendar_tenpo/input/MS_CALENDAR_TENPO_20261217090000.csv", None),
])
def test_spark_partition_matches_python_shell(name, path, key):
    c = cfg(name)
    files = {0: (path.name, f"raw/{name}/{path.name}", "v1", "2026-12-17T09:00:00")}
    out = list(process_partition(lines_of(path), json.dumps(c.raw), files, key))
    ok = [r for t, r in out if t == OK]
    err_rows = sorted({(e[1], e[3]) for t, e in out if t == ERR})

    # Physical line numbers include the header for files with a header.
    offset = 1 if c.source.header else 0
    py = process_file(c, path, key)
    assert [r for r, _, _ in py.errors] == [ln - offset for ln, _ in err_rows]
    assert len(ok) == len(py.records)
    first_py = py.records[0][1]
    assert list(ok[0][5:]) == [first_py.get(n) for n in c.column_names]


def test_spark_bad_encoding_line_is_a_row_error():
    c = cfg("ms_calendar_tenpo")
    files = {0: ("f", "raw/ms_calendar_tenpo/f.csv", "v1", None)}
    out = list(process_partition([(0, 1, b"\xff\xff,\x80")], json.dumps(c.raw), files, None))
    assert out[0][0] == ERR and out[0][1][3] in ("ENCODING", "COLUMN_COUNT")


class FakeCursor:
    def __init__(self, store):
        self.store = store

    def executemany(self, sql, rows):
        for r in rows:
            self.store[(r[0], r[1])] = r      # emulates ON DUPLICATE KEY on (batch_id, row_key)

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


class FakeConn:
    def __init__(self, store):
        self.store = store
        self.closed = False

    def cursor(self):
        return FakeCursor(self.store)

    def close(self):
        self.closed = True


def test_write_partition_is_idempotent_on_task_retry():
    c = cfg("ms_line_col")
    store = {}
    rows = [(f"rk{i}", i, "k", "v", "2026-12-17T09:00:00") + tuple("x" for _ in c.column_names) for i in range(5)]
    conns = []

    def connect():
        conns.append(FakeConn(store))
        return conns[-1]

    for _attempt in range(2):        # the same Spark task executed twice
        assert list(write_partition(iter(rows), json.dumps(c.raw), "b1", connect, 2)) == [5]
    assert len(store) == 5
    assert all(cn.closed for cn in conns)
