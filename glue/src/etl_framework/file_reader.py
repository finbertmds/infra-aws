"""Streaming file readers (pure Python).

Readers yield ``(row_no, fields)`` where ``row_no`` is the 1-based data record number
(header excluded) and ``fields`` is a list of strings. Fixed width records are yielded as a
single-element list containing the whole line; columns are cut by ``RowProcessor``.

Memory is O(1 record): the S3 body is consumed as a stream.
"""
from __future__ import annotations

import codecs
import csv
import io
from typing import BinaryIO, Iterator, List, Tuple

from .config import SourceConfig
from .exceptions import InputContractError

Record = Tuple[int, List[str]]


def python_encoding(name: str) -> str:
    """Map config encodings to Python codecs. UTF-8 always tolerates a BOM."""
    name = name.lower()
    if name in ("utf-8", "utf8", "utf-8-sig"):
        return "utf-8-sig"
    if name in ("cp932", "ms932", "windows-31j"):
        return "cp932"
    if name in ("shift_jis", "sjis"):
        return "shift_jis"
    codecs.lookup(name)
    return name


def _delimited(stream: BinaryIO, src: SourceConfig) -> Iterator[Record]:
    text = io.TextIOWrapper(stream, encoding=python_encoding(src.encoding), errors="strict", newline="")
    reader = csv.reader(text, delimiter=src.delimiter, quotechar=src.quotechar or None,
                        quoting=csv.QUOTE_MINIMAL if src.quotechar else csv.QUOTE_NONE, strict=True)
    row_no = 0
    try:
        for physical_no, fields in enumerate(reader, 1):
            if physical_no == 1 and src.header:
                continue
            if not fields or (len(fields) == 1 and fields[0] == ""):
                continue  # blank line (typically a trailing newline)
            row_no += 1
            yield row_no, fields
    except UnicodeDecodeError as exc:
        raise InputContractError(
            f"file is not valid {src.encoding} near data row {row_no + 1}: {exc.reason}",
            details={"row_no": row_no + 1}) from None
    except csv.Error as exc:
        raise InputContractError(f"malformed CSV near data row {row_no + 1}: {exc}",
                                 details={"row_no": row_no + 1}) from None


def _fixed_width(stream: BinaryIO, src: SourceConfig) -> Iterator[Record]:
    """Each line is decoded separately so one bad line becomes a row error, not a file error."""
    enc = python_encoding(src.encoding)
    row_no = 0
    for physical_no, raw in enumerate(stream, 1):
        if physical_no == 1 and src.header:
            continue
        line = raw.rstrip(b"\r\n")
        if not line.strip():
            continue
        row_no += 1
        try:
            yield row_no, [line.decode(enc)]
        except UnicodeDecodeError:
            # Deliver an impossible-length record so RowProcessor reports RECORD_LENGTH;
            # the reader never raises for a single bad line.
            yield row_no, ["�"]


def _parquet(stream: BinaryIO, src: SourceConfig) -> Iterator[Record]:
    try:
        import pyarrow.parquet as pq  # provided by Glue analytics libraries / Spark runtime
    except ImportError as exc:  # pragma: no cover - environment dependent
        raise InputContractError("parquet support needs pyarrow") from exc
    data = io.BytesIO(stream.read())  # parquet needs random access
    table = pq.read_table(data)
    row_no = 0
    for batch in table.to_batches(max_chunksize=10_000):
        for row in batch.to_pylist():
            row_no += 1
            yield row_no, ["" if v is None else str(v) for v in row.values()]


def iter_records(stream: BinaryIO, src: SourceConfig) -> Iterator[Record]:
    if src.format == "delimited":
        return _delimited(stream, src)
    if src.format == "fixed_width":
        return _fixed_width(stream, src)
    if src.format == "parquet":
        return _parquet(stream, src)
    raise InputContractError(f"unsupported format {src.format}")
