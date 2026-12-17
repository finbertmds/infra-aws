"""Per-partition functions executed on Spark executors.

They have no pyspark import so they can be unit tested as plain Python generators.
The same ``RowProcessor`` as the Python Shell runtime is used, which guarantees identical
validation and transformation results in both runtimes.
"""
from __future__ import annotations

import csv
import json
from decimal import Decimal
from typing import Any, Dict, Iterable, Iterator, List, Optional, Sequence, Tuple

from ..config import DatasetConfig, parse_config
from ..file_reader import python_encoding
from ..validator import RowProcessor, key_of, row_key

# One input line as produced by the driver:
#   (file_idx, line_no (1-based physical), raw bytes)
Line = Tuple[int, int, bytes]
# File descriptor broadcast to executors:
#   file_idx -> (label used in errors/row_key, s3 key, version id, source_ts iso)
FileMeta = Dict[int, Tuple[str, str, str, Optional[str]]]

OK, ERR = "ok", "err"


def _decode(raw: bytes, encoding: str, first_line: bool) -> str:
    text = raw.decode(python_encoding(encoding))
    if first_line and text.startswith("﻿"):
        text = text[1:]
    return text.rstrip("\r")


def process_partition(lines: Iterable[Line], cfg_json: str, files: FileMeta,
                      hmac_key: Optional[bytes]) -> Iterator[Tuple[str, Any]]:
    """Yield ``("ok", staged_tuple_without_batch_id)`` or ``("err", error_tuple)``.

    staged tuple = (row_key, row_no, s3_key, version_id, source_ts_iso, *business values)
    error tuple  = (label, row_no, column, code, message)
    """
    cfg: DatasetConfig = parse_config(json.loads(cfg_json))
    hook = None
    if cfg.custom:
        from ..custom import load_plugin
        hook = getattr(load_plugin(cfg.custom), "row_hook", None)
    processor = RowProcessor(cfg, hmac_key, hook)
    src = cfg.source
    names = cfg.column_names

    for file_idx, line_no, raw in lines:
        label, s3_key, version_id, source_ts = files[file_idx]
        if line_no == 1 and src.header:
            continue
        try:
            text = _decode(raw, src.encoding, line_no == 1)
        except UnicodeDecodeError:
            yield ERR, (label, line_no, None, "ENCODING", f"not valid {src.encoding}")
            continue
        if not text.strip():
            continue
        if src.format == "delimited":
            try:
                fields = next(csv.reader([text], delimiter=src.delimiter, quotechar=src.quotechar or None,
                                         quoting=csv.QUOTE_MINIMAL if src.quotechar else csv.QUOTE_NONE,
                                         strict=True))
            except (csv.Error, StopIteration) as exc:
                yield ERR, (label, line_no, None, "MALFORMED_CSV", str(exc)[:200])
                continue
        else:
            fields = [text]
        result = processor.process(line_no, fields, label)
        if result.record is None:
            for e in result.errors:
                yield ERR, (e.source_file, e.row_no, e.column, e.code, e.message)
            continue
        rk = row_key(label, version_id, line_no)
        yield OK, (rk, line_no, s3_key, version_id, source_ts) + tuple(result.record.get(n) for n in names)


def dedupe_key(cfg: DatasetConfig, staged: Sequence[Any]) -> Tuple[Any, ...]:
    names = cfg.column_names
    record = dict(zip(names, staged[5:]))
    return key_of(record, cfg.dedupe.keys or cfg.target.primary_key)


def sum_columns(cfg: DatasetConfig, staged: Sequence[Any]) -> Tuple[Decimal, ...]:
    names = cfg.column_names
    out: List[Decimal] = []
    for c in cfg.reconcile_sum_columns:
        v = staged[5 + names.index(c)]
        out.append(Decimal(v) if v is not None else Decimal(0))
    return tuple(out)


def write_partition(rows: Iterable[Sequence[Any]], cfg_json: str, batch_id: str,
                    connect, batch_size: int) -> Iterator[int]:
    """Insert one Spark partition into the staging table.

    One connection per partition (= bounded by the coalesce factor). The INSERT is an
    idempotent upsert on (batch_id, row_key), so a retried Spark task does not duplicate rows.
    ``connect`` is a zero-argument callable returning a DB-API connection.
    """
    from datetime import datetime

    from .. import sql_builder as sb

    cfg = parse_config(json.loads(cfg_json))
    sql = sb.insert_staging(cfg)
    conn = connect()
    written = 0
    try:
        buf: List[tuple] = []
        with conn.cursor() as cur:
            for r in rows:
                ts = datetime.fromisoformat(r[4]) if r[4] else None
                buf.append((batch_id, r[0], r[1], r[2], r[3], ts) + tuple(r[5:]))
                if len(buf) >= batch_size:
                    cur.executemany(sql, buf)
                    written += len(buf)
                    buf = []
            if buf:
                cur.executemany(sql, buf)
                written += len(buf)
    finally:
        conn.close()
    yield written
