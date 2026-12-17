"""Row processing = parse + transform + validate one record.

``RowProcessor.process`` is the single source of truth for cell-level rules and is used by
both runtimes. Batch-level rules (duplicate keys, error rate, empty file, reconciliation)
are in :class:`BatchValidator`.
"""
from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple

from .config import ColumnConfig, DatasetConfig
from .exceptions import DataQualityError, InputContractError
from .transformer import POST_PARSE_OPS, ValueError_, apply_post_op, apply_string_op, convert


@dataclass(frozen=True)
class RowError:
    row_no: int
    column: Optional[str]
    code: str
    message: str
    source_file: str = ""


@dataclass
class ProcessResult:
    record: Optional[Dict[str, Any]]
    errors: List[RowError]


CustomRowHook = Callable[[Dict[str, Any], int, Optional[bytes]], List[Tuple[Optional[str], str, str]]]


class RowProcessor:
    """Turns a list of raw string fields into a typed record (or row errors)."""

    def __init__(
        self,
        config: DatasetConfig,
        hmac_key: Optional[bytes] = None,
        custom_hook: Optional[CustomRowHook] = None,
    ):
        self.config = config
        self.hmac_key = hmac_key
        self.custom_hook = custom_hook
        self._null_values = set(config.source.null_values)
        self._patterns = {c.name: re.compile(c.pattern) for c in config.columns if c.pattern}
        self._expected = config.source.expected_columns

    # -------------------------------------------------------------- extraction
    def _raw_value(self, col: ColumnConfig, fields: Sequence[str]) -> Optional[str]:
        if col.index is not None:
            return fields[col.index] if col.index < len(fields) else None
        if col.start is not None:
            line = fields[0] if fields else ""
            return line[col.start - 1: col.start - 1 + col.width]
        return None

    def _clean(self, col: ColumnConfig, raw: Optional[str]) -> Optional[str]:
        value = raw
        if value is not None and value in self._null_values:
            value = None
        for op in col.transforms:
            if op["op"] in POST_PARSE_OPS:
                continue
            value = apply_string_op(value, op, self.hmac_key)
        # Values that became empty through transforms (e.g. trim) are treated as NULL.
        if value is not None and value in self._null_values:
            value = None
        if value is None and col.default is not None:
            value = str(col.default)
        return value

    # -------------------------------------------------------------- main entry
    def process(self, row_no: int, fields: Sequence[str], source_file: str = "") -> ProcessResult:
        errors: List[RowError] = []

        if self.config.source.format == "delimited" and self._expected is not None and len(fields) != self._expected:
            return ProcessResult(None, [RowError(
                row_no, None, "COLUMN_COUNT",
                f"expected {self._expected} columns, got {len(fields)}", source_file)])
        if self.config.source.format == "fixed_width":
            rl = self.config.source.record_length
            if len(fields[0] if fields else "") != rl:
                return ProcessResult(None, [RowError(
                    row_no, None, "RECORD_LENGTH",
                    f"expected {rl} characters, got {len(fields[0] if fields else '')}", source_file)])

        record: Dict[str, Any] = {}
        for col in self.config.columns:
            if col.is_derived:
                record[col.name] = None
                continue
            try:
                value = self._clean(col, self._raw_value(col, fields))
                if value is None:
                    if col.required:
                        raise ValueError_("REQUIRED", "value is required")
                    record[col.name] = None
                    continue
                if col.type == "string":
                    if col.length is not None and len(value) > col.length:
                        raise ValueError_("TOO_LONG", f"length {len(value)} > {col.length}")
                    pat = self._patterns.get(col.name)
                    if pat and not pat.fullmatch(value):
                        raise ValueError_("PATTERN_MISMATCH", f"does not match {col.pattern}")
                elif col.name in self._patterns and not self._patterns[col.name].fullmatch(value):
                    raise ValueError_("PATTERN_MISMATCH", f"does not match {col.pattern}")
                typed = convert(value, col)
                for op in col.transforms:
                    if op["op"] in POST_PARSE_OPS:
                        typed = apply_post_op(typed, op)
                record[col.name] = typed
            except ValueError_ as exc:
                errors.append(RowError(row_no, col.name, exc.code, exc.message, source_file))

        if not errors and self.custom_hook is not None:
            for column, code, message in self.custom_hook(record, row_no, self.hmac_key):
                errors.append(RowError(row_no, column, code, message, source_file))

        if not errors:
            for col in self.config.columns:
                if col.is_derived and col.required and record.get(col.name) is None:
                    errors.append(RowError(row_no, col.name, "REQUIRED", "derived value missing", source_file))

        return ProcessResult(None if errors else record, errors)


def key_of(record: Dict[str, Any], keys: Iterable[str]) -> Tuple[Any, ...]:
    return tuple(record.get(k) for k in keys)


def row_key(source_key: str, source_version: str, row_no: int) -> str:
    """Deterministic staging key: identical on Spark task retry and on job rerun."""
    return hashlib.sha256(f"{source_key}\x1f{source_version}\x1f{row_no}".encode("utf-8")).hexdigest()


@dataclass
class BatchStats:
    total_rows: int = 0
    valid_rows: int = 0
    error_rows: int = 0
    duplicate_rows: int = 0
    sums: Dict[str, Decimal] = field(default_factory=dict)

    def add_sums(self, record: Dict[str, Any], columns: Iterable[str]) -> None:
        for c in columns:
            v = record.get(c)
            if v is not None:
                self.sums[c] = self.sums.get(c, Decimal(0)) + Decimal(v)

    @property
    def error_rate(self) -> float:
        return self.error_rows / self.total_rows if self.total_rows else 0.0


class BatchValidator:
    """File/batch-level checks."""

    def __init__(self, config: DatasetConfig):
        self.config = config

    def check_volume(self, stats: BatchStats) -> None:
        v = self.config.validation
        if stats.total_rows == 0 and v.reject_empty_file:
            raise InputContractError("input contains no data rows")
        if stats.valid_rows < v.min_rows and v.reject_empty_file:
            raise DataQualityError(
                f"only {stats.valid_rows} valid rows (min_rows={v.min_rows})",
                details={"valid_rows": stats.valid_rows})
        if stats.error_rate > v.max_error_rate:
            raise DataQualityError(
                f"error rate {stats.error_rate:.4%} exceeds max_error_rate {v.max_error_rate:.4%}",
                details={"error_rows": stats.error_rows, "total_rows": stats.total_rows})

    @staticmethod
    def check_reconciliation(expected_count: int, actual_count: int,
                             expected_sums: Dict[str, Decimal], actual_sums: Dict[str, Any]) -> None:
        if expected_count != actual_count:
            raise DataQualityError(
                f"staged row count {actual_count} != expected {expected_count}",
                details={"expected": expected_count, "actual": actual_count})
        for col, exp in expected_sums.items():
            act = Decimal(actual_sums.get(col) or 0)
            if act != exp:
                raise DataQualityError(
                    f"staged SUM({col}) {act} != expected {exp}",
                    details={"column": col, "expected": str(exp), "actual": str(act)})


class Deduplicator:
    """Duplicate-key detection for the Python Shell runtime (master-sized data).

    Rows are *not* dropped here: every valid row is staged and the publish SQL keeps
    one row per key with ``ROW_NUMBER()`` (same as Spark). This class only

    - counts duplicates (``on_duplicate = keep``), or
    - turns later duplicates into row errors (``on_duplicate = error``).

    Memory: one tuple per distinct key. Large datasets must use the Spark runtime.
    """

    def __init__(self, config: DatasetConfig):
        self.keys = config.dedupe.keys or config.target.primary_key
        self.on_duplicate = config.dedupe.on_duplicate
        self._seen: Dict[Tuple[Any, ...], int] = {}

    def offer(self, record: Dict[str, Any], row_no: int, source_file: str = "") -> Tuple[bool, Optional[RowError]]:
        """Return ``(is_duplicate, error)``. ``error`` is set only in ``error`` mode."""
        if not self.keys:
            return False, None
        k = key_of(record, self.keys)
        prev = self._seen.get(k)
        if prev is None:
            self._seen[k] = row_no
            return False, None
        if self.on_duplicate == "error":
            return True, RowError(row_no, ",".join(self.keys), "DUPLICATE_KEY",
                                  f"duplicate of row {prev}", source_file)
        return True, None
