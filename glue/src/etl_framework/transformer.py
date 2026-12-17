"""Column value transformations and type conversion.

All functions are pure and work on ``str | None`` input so they behave identically in
Glue Python Shell and inside Spark ``mapPartitions``.
"""
from __future__ import annotations

import hashlib
import hmac
import re
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from typing import Any, Callable, Dict, Optional

from .config import ColumnConfig

# Operations applied after type conversion (they need a typed value).
POST_PARSE_OPS = {"date_trunc_month"}


class ValueError_(Exception):
    """Raised for a single invalid cell. Carries a stable error code."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


def _lpad(v: str, length: int, char: str) -> str:
    return v.rjust(length, char) if len(v) < length else v


def _rpad(v: str, length: int, char: str) -> str:
    return v.ljust(length, char) if len(v) < length else v


def apply_string_op(value: Optional[str], op: Dict[str, Any], hmac_key: Optional[bytes]) -> Optional[str]:
    """Apply one string-level transform. ``None`` stays ``None`` except for ``map``."""
    name = op["op"]
    if name == "map":
        mapping = op["mapping"]
        if value in mapping:
            return mapping[value]
        return op.get("else", value) if "else" in op else value
    if value is None:
        return None
    if name == "trim":
        return value.strip()
    if name == "ltrim":
        return value.lstrip()
    if name == "rtrim":
        return value.rstrip()
    if name == "upper":
        return value.upper()
    if name == "lower":
        return value.lower()
    if name == "lpad":
        return _lpad(value, op["length"], op.get("char", "0"))
    if name == "rpad":
        return _rpad(value, op["length"], op.get("char", " "))
    if name == "substring":  # 1-based start, like SQL SUBSTRING
        start = op["start"] - 1
        length = op.get("length")
        return value[start:] if length is None else value[start:start + length]
    if name == "null_if":
        return None if value in op.get("values", []) else value
    if name == "regex_replace":
        return re.sub(op["pattern"], op.get("replacement", ""), value)
    if name == "hmac_sha256":
        if not hmac_key:
            raise ValueError_("HMAC_KEY_MISSING", "hmac_sha256 needs an HMAC key (HMAC_SECRET_ID)")
        normalized = value.strip().lower() if op.get("normalize", True) else value
        if normalized == "":
            return None
        return hmac.new(hmac_key, normalized.encode("utf-8"), hashlib.sha256).hexdigest()
    raise ValueError_("UNKNOWN_OP", f"unknown transform '{name}'")


def apply_post_op(value: Any, op: Dict[str, Any]) -> Any:
    if value is None:
        return None
    if op["op"] == "date_trunc_month" and isinstance(value, (date, datetime)):
        return value.replace(day=1)
    return value


def convert(value: Optional[str], col: ColumnConfig) -> Any:
    """Convert a cleaned string into the column type. Raises ``ValueError_`` when invalid."""
    if value is None:
        return None
    t = col.type
    if t == "string":
        return value
    if t == "int":
        v = value.strip()
        if not re.fullmatch(r"[+-]?[0-9]+", v):  # ASCII only: full-width digits are rejected
            raise ValueError_("INVALID_INTEGER", "not an integer")
        return int(v)
    if t == "decimal":
        try:
            d = Decimal(value.strip())
        except InvalidOperation:
            raise ValueError_("INVALID_NUMBER", "not a decimal number") from None
        if not d.is_finite():
            raise ValueError_("INVALID_NUMBER", "not a finite number")
        exp = d.as_tuple().exponent
        if col.scale is not None and -exp > col.scale and d != d.quantize(Decimal(1).scaleb(-col.scale)):
            raise ValueError_("TOO_MANY_DECIMALS", f"more than {col.scale} decimal places")
        whole = abs(int(d))
        integer_digits = len(str(whole)) if whole else 0
        if col.precision is not None and integer_digits > col.precision - (col.scale or 0):
            raise ValueError_("NUMBER_OUT_OF_RANGE", f"exceeds DECIMAL({col.precision},{col.scale})")
        return d
    if t == "date":
        try:
            return datetime.strptime(value.strip(), col.format).date()
        except ValueError:
            raise ValueError_("INVALID_DATE", f"does not match {col.format}") from None
    if t == "timestamp":
        try:
            return datetime.strptime(value.strip(), col.format)
        except ValueError:
            raise ValueError_("INVALID_TIMESTAMP", f"does not match {col.format}") from None
    raise ValueError_("UNKNOWN_TYPE", t)


def make_hmac_key(secret_value: Optional[str]) -> Optional[bytes]:
    return secret_value.encode("utf-8") if secret_value else None


Transform = Callable[[Optional[str]], Optional[str]]
