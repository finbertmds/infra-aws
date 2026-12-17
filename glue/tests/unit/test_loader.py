from datetime import date, datetime

from etl_framework.loader import TiDBLoader
from helpers import FakeDB, cfg

TS = datetime(2026, 12, 17, 9)


def test_partition_replace_skips_partitions_with_newer_data():
    db = FakeDB()
    db.on(r"^SELECT `dt_kaiage_ymd`, `cd_tenpo`, MAX", [(date(2026, 12, 16), "001", TS), (date(2026, 12, 16), "002", TS)])
    db.on(r"^SELECT MAX\(`source_ts`\) FROM `tr_journal_pos`",
          lambda sql, p: [(datetime(2026, 12, 18),)] if p[1] == "002" else [(None,)])
    db.on(r"^INSERT INTO `tr_journal_pos`", 5)
    r = TiDBLoader(db, cfg("pos_transaction")).publish("b1", "r1", TS, TS, 10)
    assert r.published_partitions == [(date(2026, 12, 16), "001")]
    assert r.skipped_partitions == [(date(2026, 12, 16), "002")]
    assert r.loaded_rows == 5
    deletes = db.statements(r"^DELETE FROM `tr_journal_pos`")
    assert [p for _, p in deletes] == [(date(2026, 12, 16), "001")]
    assert db.commits == 2 and db.rollbacks == 0   # one short transaction per partition


def test_upsert_is_chunked_by_hash():
    db = FakeDB()
    c = cfg("customer_ri")          # chunk_rows = 50000
    TiDBLoader(db, c).publish("b1", "r1", TS, TS, 120_000)
    upserts = db.statements(r"^INSERT INTO `customer_ri`")
    assert len(upserts) == 3
    assert [p[-2:] for _, p in upserts] == [[3, 0], [3, 1], [3, 2]]


def test_stage_batches_rows():
    from etl_framework.loader import StagedRow
    db = FakeDB()
    c = cfg("ms_line_col")
    rows = [StagedRow(f"k{i}", i, "key", "v", TS, {"cd_line": "000001"}) for i in range(2500)]
    assert TiDBLoader(db, c).stage("b1", rows, batch_size=1000) == 2500
    assert [p for _, p in db.statements(r"^INSERT INTO `stg_ms_line_col`")] == ["1000 rows", "1000 rows", "500 rows"]


def test_cleanup_loops_until_empty():
    db = FakeDB()
    calls = iter([10000, 10000, 3, 0])
    db.on(r"^DELETE FROM `stg_", lambda sql, p: next(calls))
    assert TiDBLoader(db, cfg("customer_ri")).cleanup_staging("b1") == 20003
