import re
import subprocess
import sys

import pytest

from etl_framework import sql_builder as sb
from helpers import ROOT, cfg

NAMES = ["ms_line_col", "ms_calendar_tenpo", "customer_ri", "pos_transaction"]


@pytest.mark.parametrize("name", NAMES)
def test_staging_insert_placeholders_match_columns(name):
    c = cfg(name)
    sql = sb.insert_staging(c)
    cols = re.search(r"\((.*?)\) VALUES", sql).group(1).count("`") // 2
    assert sql.count("%s") == cols == 6 + len(c.column_names)
    assert "ON DUPLICATE KEY UPDATE" in sql


@pytest.mark.parametrize("name", NAMES)
def test_publish_parameter_order(name):
    """_insert_select: batch_id, run_id, ts in the SELECT list, then batch_id in the WHERE."""
    c = cfg(name)
    sql = sb._insert_select(c, c.target.table)
    assert sql.count("%s") == 4
    head, _, tail = sql.partition(" FROM (")
    assert head.count("%s") == 3 and tail.count("%s") == 1


def test_upsert_is_out_of_order_safe_and_assigns_source_ts_last():
    sql = sb.upsert(cfg("ms_calendar_tenpo"))
    update = sql.split("ON DUPLICATE KEY UPDATE", 1)[1]
    targets = re.findall(r"(?:^ |, )`ms_calendar_tenpo`\.`(\w+)` = IF\(", update)
    assert targets[-1] == "source_ts" and len(targets) == update.count(" = IF(")
    assert update.count("VALUES(`source_ts`) >= `ms_calendar_tenpo`.`source_ts`") == len(targets)
    assert not {"dt_eigyo_ymd", "cd_tenpo", "cd_tenpo_eda"} & set(targets)   # PK never updated


def test_dedupe_keeps_latest_row():
    sql = sb.deduped_select(cfg("customer_ri"))
    assert "PARTITION BY `card_number`" in sql
    assert "ORDER BY s.`source_ts` DESC, s.`source_s3_key` DESC, s.`row_no` DESC" in sql


def test_chunk_predicate_uses_dedupe_key():
    c = cfg("customer_ri")
    sql = sb.upsert(c, sb.chunk_predicate(c))
    assert "CRC32(CONCAT_WS('|', s.`card_number`)) % %s = %s" in sql
    assert sql.count("%s") == 6


def test_partition_statements():
    c = cfg("pos_transaction")
    assert sb.partition_delete(c) == ("DELETE FROM `tr_journal_pos` WHERE `dt_kaiage_ymd` = %s AND `cd_tenpo` = %s")
    assert sb.partition_insert(c).count("%s") == 6


def test_no_value_is_formatted_into_sql():
    for name in NAMES:
        c = cfg(name)
        for sql in (sb.insert_staging(c), sb.upsert(c) if c.target.primary_key else "", sb.insert_snapshot(c)):
            assert "'" not in sql.replace("'/'", "").replace("'|'", "")


def test_full_refresh_swaps_atomically():
    stmts = sb.full_refresh_statements(cfg("ms_line_col"))
    assert "RENAME TABLE `ms_line_col` TO `ms_line_col__old`, `ms_line_col__new` TO `ms_line_col`" in stmts


def test_committed_generated_sql_is_up_to_date():
    r = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/render_sql.py"), "--check"],
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
