"""Test doubles and helpers (no AWS, no database)."""
from __future__ import annotations

import csv
import os
import re
import shutil
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

from etl_framework.config import DatasetConfig, load_config_file
from etl_framework.custom import load_plugin
from etl_framework.file_reader import iter_records
from etl_framework.s3_client import ObjectInfo
from etl_framework.validator import Deduplicator, RowProcessor

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = ROOT / "sample_data"
TEST_HMAC_KEY = b"local-test-hmac-key-not-a-secret"


def cfg(name: str) -> DatasetConfig:
    return load_config_file(ROOT / f"src/config/datasets/{name}.json")


def read_expected(path: Path) -> List[Dict[str, str]]:
    with path.open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def as_text(v: Any) -> str:
    if v is None:
        return ""
    if isinstance(v, datetime):
        return v.strftime("%Y-%m-%d %H:%M:%S")
    return str(v)


@dataclass
class Processed:
    records: List[Tuple[int, Dict[str, Any]]] = field(default_factory=list)
    errors: List[Tuple[int, Optional[str], str]] = field(default_factory=list)
    duplicates: int = 0


def process_file(c: DatasetConfig, path: Path, hmac_key: Optional[bytes] = None) -> Processed:
    """Python Shell code path without S3/DB: reader -> RowProcessor -> Deduplicator."""
    plugin = load_plugin(c.custom)
    proc = RowProcessor(c, hmac_key, getattr(plugin, "row_hook", None))
    dedupe = Deduplicator(c)
    out = Processed()
    with path.open("rb") as f:
        for row_no, fields in iter_records(f, c.source):
            r = proc.process(row_no, fields, path.name)
            if r.record is None:
                # one line per error row: first error (rows in samples have exactly one)
                out.errors.append((row_no, r.errors[0].column, r.errors[0].code))
                continue
            dup, err = dedupe.offer(r.record, row_no)
            if err:
                out.errors.append((row_no, err.column, err.code))
                continue
            out.duplicates += int(dup)
            out.records.append((row_no, r.record))
    return out


def keep_last(c: DatasetConfig, records: Sequence[Tuple[int, Dict[str, Any]]]) -> List[Dict[str, Any]]:
    """What the publish SQL (ROW_NUMBER ... DESC, rn = 1) keeps for one file."""
    keys = c.dedupe.keys or c.target.primary_key
    latest: Dict[Tuple, Tuple[int, Dict[str, Any]]] = {}
    for row_no, rec in records:
        k = tuple(rec.get(x) for x in keys) if keys else (row_no,)
        if k not in latest or row_no > latest[k][0]:
            latest[k] = (row_no, rec)
    return [rec for _, rec in latest.values()]


# ----------------------------------------------------------------------------- fakes

class FakeS3:
    """Local-directory S3 double. Objects: {(bucket, key): (path, version_id)}."""

    def __init__(self, tmp_dir: Path):
        self.objects: Dict[Tuple[str, str], Tuple[Path, str]] = {}
        self.tmp = tmp_dir
        self.puts: Dict[str, str] = {}
        self.copies: List[Tuple[str, str]] = []
        self.client = self

    def add(self, bucket: str, key: str, path: Path, version: str = "v1") -> None:
        self.objects[(bucket, key)] = (path, version)

    def head(self, bucket, key, version_id=None) -> ObjectInfo:
        path, vid = self.objects[(bucket, key)]
        if version_id and version_id != vid:
            raise KeyError("NoSuchVersion")
        return ObjectInfo(bucket, key, vid, "etag", path.stat().st_size,
                          datetime(2026, 12, 17, 0, 0, tzinfo=timezone.utc))

    def download(self, info: ObjectInfo, sub_dir: str) -> str:
        d = self.tmp / sub_dir
        d.mkdir(parents=True, exist_ok=True)
        target = d / Path(info.key).name
        shutil.copy(self.objects[(info.bucket, info.key)][0], target)
        return str(target)

    def list_keys(self, bucket, prefix):
        return sorted(k for (b, k) in self.objects if b == bucket and k.startswith(prefix))

    def put_text(self, bucket, key, body, content_type="application/json"):
        self.puts[key] = body

    def put_json(self, bucket, key, data):
        import json
        self.puts[key] = json.dumps(data, default=str)

    def put_jsonl(self, bucket, key, rows):
        self.puts[key] = "\n".join(str(r) for r in rows)

    def copy_version(self, info, dest_bucket, dest_key):
        self.copies.append((info.key, dest_key))

    def read_text(self, bucket, key):
        return self.objects[(bucket, key)][0].read_text(encoding="utf-8")

    def delete_prefix(self, bucket, prefix):
        return 0

    def upload_file(self, path, bucket, key):
        self.objects[(bucket, key)] = (Path(path), "v1")


class FakeDB:
    """Records SQL. Behaviour is scripted with ``on(pattern, result)``; staging rows are kept."""

    def __init__(self):
        self.log: List[Tuple[str, Any]] = []
        self.staged: Dict[str, List[tuple]] = {}
        self.rules: List[Tuple[re.Pattern, Callable[[str, Any], Any]]] = []
        self.in_tx = 0
        self.commits = 0
        self.rollbacks = 0

    def on(self, pattern: str, result: Any) -> None:
        fn = result if callable(result) else (lambda sql, params, r=result: r)
        self.rules.insert(0, (re.compile(pattern, re.S), fn))

    def _match(self, sql, params, default):
        for pat, fn in self.rules:
            if pat.search(sql):
                return fn(sql, params)
        return default

    def statements(self, pattern: str) -> List[Tuple[str, Any]]:
        p = re.compile(pattern, re.S)
        return [(s, a) for s, a in self.log if p.search(s)]

    # TiDBClient interface -------------------------------------------------------
    def execute(self, sql, params=None):
        self.log.append((sql, params))
        if sql.startswith("DELETE FROM `stg_"):
            n = len(self.staged.pop(params[0], []))
            return self._match(sql, params, n)
        return self._match(sql, params, 1)

    def query(self, sql, params=None):
        self.log.append((sql, params))
        if sql.startswith("SELECT COUNT(*)") and "`stg_" in sql:
            rows = self.staged.get(params[0], [])
            sums = tuple(sum((r[c] or 0) for r in rows) if rows else None
                         for c in re.findall(r"SUM\(`(\w+)`\)", sql))
            return self._match(sql, params, [(len(rows),) + sums])
        return self._match(sql, params, [])

    def query_one(self, sql, params=None):
        rows = self.query(sql, params)
        return rows[0] if rows else None

    def executemany(self, sql, rows):
        self.log.append((sql, f"{len(rows)} rows"))
        if sql.startswith("INSERT INTO `stg_"):
            cols = re.findall(r"`(\w+)`", re.search(r"\((.*?)\) VALUES", sql).group(1))
            for r in rows:
                self.staged.setdefault(r[0], []).append(dict(zip(cols, r)))
        return len(rows)

    @contextmanager
    def transaction(self):
        self.in_tx += 1
        try:
            yield self
            self.commits += 1
        except BaseException:
            self.rollbacks += 1
            raise
        finally:
            self.in_tx -= 1

    def close(self):
        pass
