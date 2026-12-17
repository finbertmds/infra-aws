import hashlib
import hmac
from datetime import date, datetime
from decimal import Decimal

import pytest

from etl_framework.config import ColumnConfig
from etl_framework.transformer import ValueError_, apply_post_op, apply_string_op, convert

KEY = b"k"


@pytest.mark.parametrize("value, op, expected", [
    ("  a ", {"op": "trim"}, "a"),
    ("  a ", {"op": "ltrim"}, "a "),
    ("  a ", {"op": "rtrim"}, "  a"),
    ("ab", {"op": "upper"}, "AB"),
    ("7", {"op": "lpad", "length": 6, "char": "0"}, "000007"),
    ("1234567", {"op": "lpad", "length": 6, "char": "0"}, "1234567"),   # never truncates
    ("12", {"op": "rpad", "length": 4}, "12  "),
    ("abcdef", {"op": "substring", "start": 2, "length": 3}, "bcd"),
    ("X", {"op": "null_if", "values": ["X"]}, None),
    ("1", {"op": "map", "mapping": {"1": "M"}, "else": "U"}, "M"),
    ("9", {"op": "map", "mapping": {"1": "M"}, "else": "U"}, "U"),
    ("12-34", {"op": "regex_replace", "pattern": "-", "replacement": ""}, "1234"),
    (None, {"op": "lpad", "length": 3}, None),
])
def test_string_ops(value, op, expected):
    assert apply_string_op(value, op, None) == expected


def test_hmac_is_normalised_and_keyed():
    expected = hmac.new(KEY, b"a@example.com", hashlib.sha256).hexdigest()
    assert apply_string_op(" A@Example.com ", {"op": "hmac_sha256"}, KEY) == expected
    assert apply_string_op("   ", {"op": "hmac_sha256"}, KEY) is None


def test_hmac_without_key_fails():
    with pytest.raises(ValueError_) as e:
        apply_string_op("x", {"op": "hmac_sha256"}, None)
    assert e.value.code == "HMAC_KEY_MISSING"


def test_date_trunc_month():
    assert apply_post_op(date(1990, 5, 17), {"op": "date_trunc_month"}) == date(1990, 5, 1)


@pytest.mark.parametrize("col, value, expected", [
    (ColumnConfig("a", type="int"), " -12 ", -12),
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "123.45", Decimal("123.45")),
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "1.5", Decimal("1.5")),
    (ColumnConfig("a", type="date", format="%Y%m%d"), "20261217", date(2026, 12, 17)),
    (ColumnConfig("a", type="timestamp", format="%Y-%m-%d %H:%M:%S"), "2026-12-17 01:02:03",
     datetime(2026, 12, 17, 1, 2, 3)),
    (ColumnConfig("a"), "日本語", "日本語"),
])
def test_convert_valid(col, value, expected):
    assert convert(value, col) == expected


@pytest.mark.parametrize("col, value, code", [
    (ColumnConfig("a", type="int"), "1.0", "INVALID_INTEGER"),
    (ColumnConfig("a", type="int"), "１２", "INVALID_INTEGER"),       # full-width digits rejected
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "abc", "INVALID_NUMBER"),
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "1.234", "TOO_MANY_DECIMALS"),
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "1234.5", "NUMBER_OUT_OF_RANGE"),
    (ColumnConfig("a", type="decimal", precision=5, scale=2), "NaN", "INVALID_NUMBER"),
    (ColumnConfig("a", type="date", format="%Y%m%d"), "20260230", "INVALID_DATE"),
    (ColumnConfig("a", type="date", format="%Y%m%d"), "2026-12-17", "INVALID_DATE"),
])
def test_convert_invalid(col, value, code):
    with pytest.raises(ValueError_) as e:
        convert(value, col)
    assert e.value.code == code
