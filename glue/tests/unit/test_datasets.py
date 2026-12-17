"""Sample input -> expected output for the 4 sample datasets (Python Shell code path)."""
import zipfile
from pathlib import Path

import pytest

from etl_framework.validator import BatchStats, BatchValidator
from etl_framework.exceptions import DataQualityError
from etl_framework.zip_safe import safe_extract
from helpers import SAMPLES, TEST_HMAC_KEY, as_text, cfg, keep_last, process_file, read_expected


def _errors(expected_csv: Path):
    return [(int(r["row_no"]), r["column"] or None, r["code"]) for r in read_expected(expected_csv)]


def _rows(records, columns, sort_keys):
    rows = [{c: as_text(r.get(c)) for c in columns} for r in records]
    return sorted(rows, key=lambda r: tuple(r[k] for k in sort_keys))


# ------------------------------------------------------------------------- MS_LINE_COL
def test_ms_line_col_valid_snapshot():
    c = cfg("ms_line_col")
    out = process_file(c, SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217090000.tsv")
    assert out.errors == []
    expected = read_expected(SAMPLES / "ms_line_col/expected/MS_LINE_COL_20261217090000.target.csv")
    cols = list(expected[0].keys())
    assert _rows(keep_last(c, out.records), cols, ["cd_bumon", "cd_line"]) == \
        sorted(expected, key=lambda r: (r["cd_bumon"], r["cd_line"]))


def test_ms_line_col_invalid_file_is_rejected_entirely():
    c = cfg("ms_line_col")
    out = process_file(c, SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217100000.tsv")
    assert out.errors == _errors(SAMPLES / "ms_line_col/expected/MS_LINE_COL_20261217100000.errors.csv")
    stats = BatchStats(total_rows=6, valid_rows=len(out.records), error_rows=len(out.errors))
    with pytest.raises(DataQualityError, match="error rate"):
        BatchValidator(c).check_volume(stats)   # max_error_rate = 0 -> previous snapshot stays


# ------------------------------------------------------------------- MS_CALENDAR_TENPO
def test_ms_calendar_tenpo_cp932_upsert():
    c = cfg("ms_calendar_tenpo")
    out = process_file(c, SAMPLES / "ms_calendar_tenpo/input/MS_CALENDAR_TENPO_20261217090000.csv")
    assert out.errors == _errors(SAMPLES / "ms_calendar_tenpo/expected/MS_CALENDAR_TENPO_20261217090000.errors.csv")
    assert out.duplicates == 1
    expected = read_expected(SAMPLES / "ms_calendar_tenpo/expected/MS_CALENDAR_TENPO_20261217090000.target.csv")
    cols = list(expected[0].keys())
    keys = ["dt_eigyo_ymd", "cd_tenpo", "cd_tenpo_eda"]
    assert _rows(keep_last(c, out.records), cols, keys) == sorted(expected, key=lambda r: tuple(r[k] for k in keys))
    # 5 errors / 25 rows = 20 % == max_error_rate -> accepted
    BatchValidator(c).check_volume(BatchStats(25, 20, 5))


# ------------------------------------------------------------------------- CUSTOMER_RI
def _check_customer(path: Path):
    c = cfg("customer_ri")
    out = process_file(c, path, TEST_HMAC_KEY)
    assert out.errors == _errors(SAMPLES / "customer_ri/expected/CustomerRI_20261217090000.errors.csv")
    expected = read_expected(SAMPLES / "customer_ri/expected/CustomerRI_20261217090000.target.csv")
    cols = list(expected[0].keys())
    actual = _rows(keep_last(c, out.records), cols, ["card_number"])
    assert actual == sorted(expected, key=lambda r: r["card_number"])
    # PII never stored in clear text
    for r in actual:
        assert "@" not in r["email_hash"] and "@" not in r["mobile_email_hash"]
        assert r["birth_month"] == "" or r["birth_month"].endswith("-01")


def test_customer_ri_csv():
    _check_customer(SAMPLES / "customer_ri/input/CustomerRI_20261217090000.csv")


def test_customer_ri_zip(tmp_path):
    c = cfg("customer_ri")
    parts = safe_extract(str(SAMPLES / "customer_ri/input/CustomerRI_20261217100000.zip"), str(tmp_path), c.source.zip)
    assert len(parts) == 1
    _check_customer(Path(parts[0].path))


def test_customer_ri_without_hmac_key_rejects_rows():
    c = cfg("customer_ri")
    out = process_file(c, SAMPLES / "customer_ri/input/CustomerRI_20261217090000.csv", None)
    assert any(code == "HMAC_KEY_MISSING" for _, _, code in out.errors)


# --------------------------------------------------------------------- POS_TRANSACTION
def _aggregate(records):
    """Independent re-implementation of dm_sales_day for the test."""
    agg = {}
    for r in records:
        k = (as_text(r["dt_kaiage_ymd"]), r["cd_tenpo"], r["cd_bumon"])
        a = agg.setdefault(k, {"receipts": set(), "items": 0, "qty": 0, "amount": 0})
        a["receipts"].add((r["no_reji"], r["no_receipt"]))
        a["items"] += 1
        a["qty"] += r["ct_kaiage"]
        a["amount"] += r["kg_kaiage"]
    return sorted([[k[0], k[1], k[2], str(len(v["receipts"])), str(v["items"]), str(v["qty"]), str(v["amount"])]
                   for k, v in agg.items()])


def test_pos_transaction_valid_files_and_aggregate():
    c = cfg("pos_transaction")
    kept = []
    for name in ("SFFS0100_001_20261217010000.dat", "SFFS0100_002_20261217010500.dat"):
        out = process_file(c, SAMPLES / f"pos_transaction/input/{name}")
        assert out.errors == _errors(SAMPLES / f"pos_transaction/expected/{name}.errors.csv") == []
        kept += keep_last(c, out.records)
    assert len(kept) == 7            # 8 lines, 1 exact duplicate removed
    expected = [list(r.values()) for r in read_expected(SAMPLES / "pos_transaction/expected/dm_sales_day.csv")]
    assert _aggregate(kept) == sorted(expected)


def test_pos_transaction_business_rules():
    c = cfg("pos_transaction")
    out = process_file(c, SAMPLES / "pos_transaction/input/SFFS0100_001_20261217010000.dat")
    by_receipt = {(r["no_receipt"], r["cd_jan"]): r for _, r in out.records}
    assert by_receipt[("0002", "4901234567890")]["cd_bumon"] == "45"           # range rule
    assert by_receipt[("0002", "4901234567890")]["no_kaiin"] == "1234567890123456"
    assert by_receipt[("0001", "4901234567890")]["no_kaiin"] is None            # 9999... -> NULL
    assert by_receipt[("0003", "4901234567890")]["cd_syohin"] == "9876"         # class 10-30 rule
    assert by_receipt[("0001", "4901234567890")]["cd_syohin"] == "1234567"
    assert "cd_hinban7" not in by_receipt[("0001", "4901234567890")]            # helper removed


def test_pos_transaction_invalid_file():
    c = cfg("pos_transaction")
    name = "SFFS0100_003_20261217011000.dat"
    out = process_file(c, SAMPLES / f"pos_transaction/input/{name}")
    assert out.errors == _errors(SAMPLES / f"pos_transaction/expected/{name}.errors.csv")
    with pytest.raises(DataQualityError):
        BatchValidator(c).check_volume(BatchStats(6, len(out.records), len(out.errors)))
