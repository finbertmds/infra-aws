"""TiDB loader: stage rows, reconcile, publish according to the load mode.

Consistency model
-----------------
1. Rows are written to ``stg_<table>`` under the batch_id (idempotent upsert on
   ``(batch_id,row_key)``). Production tables are untouched while staging.
2. The staged count/sums are compared with the counts computed while reading the file.
3. Publish:

   ============ ============================================================
   SNAPSHOT     one transaction: insert into ``<table>_snapshot`` + move the
                ``etl_dataset_state.current_batch_id`` pointer (view = current)
   FULL_REFRESH build ``<table>__new`` then atomic ``RENAME TABLE`` swap
   UPSERT       ``INSERT .. SELECT .. ON DUPLICATE KEY UPDATE`` in hash chunks,
                guarded by ``source_ts`` (out-of-order safe, idempotent)
   APPEND       with ``replace_partition_by``: per partition DELETE+INSERT in
                one transaction (skipped when the table holds newer data);
                otherwise insert new keys only
   ============ ============================================================

4. Staging rows of the batch are deleted.

Every step can be re-executed for the same batch with the same result, which is what makes
Glue/Step Functions retries and manual reruns safe.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field
from datetime import datetime
from decimal import Decimal
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

from . import sql_builder as sb
from .config import DatasetConfig
from .exceptions import EtlError
from .logger import get_logger
from .schema_manager import q, staging_columns
from .tidb_client import TiDBClient
from .validator import BatchValidator

log = get_logger("etl.loader")


class _StaleSnapshot(Exception):
    """Internal signal to roll back a snapshot publish that lost the ordering race."""


@dataclass
class StagedRow:
    row_key: str
    row_no: int
    source_s3_key: str
    source_version_id: str
    source_ts: Optional[datetime]
    record: Dict[str, Any]


@dataclass
class PublishResult:
    loaded_rows: int = 0
    skipped_partitions: List[Tuple[Any, ...]] = field(default_factory=list)
    published_partitions: List[Tuple[Any, ...]] = field(default_factory=list)


def staging_values(cfg: DatasetConfig, batch_id: str, row: StagedRow) -> Tuple[Any, ...]:
    meta = (batch_id, row.row_key, row.row_no, row.source_s3_key, row.source_version_id, row.source_ts)
    return meta + tuple(row.record.get(c) for c in cfg.column_names)


class TiDBLoader:
    def __init__(self, db: TiDBClient, cfg: DatasetConfig):
        self.db = db
        self.cfg = cfg
        self._insert_sql = sb.insert_staging(cfg)

    # ------------------------------------------------------------------ staging
    def stage(self, batch_id: str, rows: Iterable[StagedRow], batch_size: Optional[int] = None) -> int:
        size = batch_size or self.cfg.runtime.db_batch_size
        buf: List[Tuple[Any, ...]] = []
        n = 0
        for row in rows:
            buf.append(staging_values(self.cfg, batch_id, row))
            if len(buf) >= size:
                self.db.executemany(self._insert_sql, buf)
                n += len(buf)
                buf = []
        if buf:
            self.db.executemany(self._insert_sql, buf)
            n += len(buf)
        return n

    def staged_stats(self, batch_id: str) -> Tuple[int, Dict[str, Any]]:
        row = self.db.query_one(sb.staging_stats(self.cfg), (batch_id,))
        count = int(row[0]) if row else 0
        sums = {c: (row[i + 1] if row else None) for i, c in enumerate(self.cfg.reconcile_sum_columns)}
        return count, sums

    def reconcile(self, batch_id: str, expected_count: int, expected_sums: Dict[str, Decimal]) -> None:
        count, sums = self.staged_stats(batch_id)
        BatchValidator.check_reconciliation(expected_count, count, expected_sums, sums)

    def cleanup_staging(self, batch_id: str) -> int:
        total = 0
        while True:
            n = self.db.execute(sb.delete_staging(self.cfg), (batch_id,))
            total += n or 0
            if not n:
                return total

    # ------------------------------------------------------------------ publish
    def publish(self, batch_id: str, run_id: str, processing_ts: datetime,
                source_ts: Optional[datetime], staged_count: int) -> PublishResult:
        mode = self.cfg.target.load_mode
        if mode == "SNAPSHOT":
            return self._publish_snapshot(batch_id, run_id, processing_ts, source_ts)
        if mode == "FULL_REFRESH":
            return self._publish_full_refresh(batch_id, run_id, processing_ts)
        if mode == "UPSERT":
            return self._publish_chunked(sb.upsert, batch_id, run_id, processing_ts, staged_count)
        if mode == "APPEND":
            if self.cfg.target.replace_partition_by:
                return self._publish_partitions(batch_id, run_id, processing_ts)
            return self._publish_chunked(sb.append_ignore_existing, batch_id, run_id, processing_ts, staged_count)
        raise EtlError(f"unsupported load mode {mode}")

    def _base_params(self, batch_id: str, run_id: str, ts: datetime) -> List[Any]:
        return [batch_id, run_id, ts, batch_id]

    def _publish_snapshot(self, batch_id, run_id, ts, source_ts) -> PublishResult:
        try:
            with self.db.transaction() as tx:
                # Move the pointer first, guarded: never replace a newer snapshot.
                moved = tx.execute(
                    "UPDATE `etl_dataset_state` SET `current_batch_id` = %s, `last_source_ts` = %s, "
                    "`updated_at` = CURRENT_TIMESTAMP(6) WHERE `dataset` = %s "
                    "AND (`last_source_ts` IS NULL OR `last_source_ts` <= %s)",
                    (batch_id, source_ts, self.cfg.dataset, source_ts))
                if not moved:
                    raise _StaleSnapshot()
                n = tx.execute(sb.insert_snapshot(self.cfg), self._base_params(batch_id, run_id, ts))
        except _StaleSnapshot:
            log.warning("snapshot older than the published one; not published")
            return PublishResult(loaded_rows=0, skipped_partitions=[("snapshot",)])
        return PublishResult(loaded_rows=n or 0, published_partitions=[("snapshot",)])

    def _publish_full_refresh(self, batch_id, run_id, ts) -> PublishResult:
        stmts = sb.full_refresh_statements(self.cfg)
        loaded = 0
        for i, sql in enumerate(stmts):
            params = self._base_params(batch_id, run_id, ts) if i == 3 else None
            n = self.db.execute(sql, params)
            if i == 3:
                loaded = n or 0
        return PublishResult(loaded_rows=loaded)

    def _publish_chunked(self, builder, batch_id, run_id, ts, staged_count) -> PublishResult:
        chunks = max(1, math.ceil(staged_count / max(1, self.cfg.target.chunk_rows)))
        loaded = 0
        if chunks == 1:
            loaded = self.db.execute(builder(self.cfg), self._base_params(batch_id, run_id, ts)) or 0
        else:
            sql = builder(self.cfg, sb.chunk_predicate(self.cfg))
            for i in range(chunks):
                params = self._base_params(batch_id, run_id, ts) + [chunks, i]
                loaded += self.db.execute(sql, params) or 0
                log.info("publish chunk done", ctx={"chunk": i + 1, "chunks": chunks})
        return PublishResult(loaded_rows=loaded)

    def _publish_partitions(self, batch_id, run_id, ts) -> PublishResult:
        result = PublishResult()
        parts = self.db.query(sb.partition_list(self.cfg), (batch_id,))
        n_keys = len(self.cfg.target.replace_partition_by)
        for part in parts:
            key, batch_ts = tuple(part[:n_keys]), part[n_keys]
            with self.db.transaction() as tx:
                newest = tx.query_one(sb.partition_newest_ts(self.cfg) + " FOR UPDATE", key)
                if newest and newest[0] is not None and batch_ts is not None and newest[0] > batch_ts:
                    # Out-of-order: the table already holds data from a newer file.
                    result.skipped_partitions.append(key)
                    continue
                tx.execute(sb.partition_delete(self.cfg), key)
                n = tx.execute(sb.partition_insert(self.cfg),
                               self._base_params(batch_id, run_id, ts) + list(key))
                result.loaded_rows += n or 0
                result.published_partitions.append(key)
        if result.skipped_partitions:
            log.warning("partitions skipped (newer data present)",
                        ctx={"skipped": len(result.skipped_partitions)})
        return result

    # ------------------------------------------------------------------ retention
    def purge_old_snapshots(self, keep: int) -> int:
        """Delete snapshot rows of batches older than the newest ``keep`` published ones."""
        if self.cfg.target.load_mode != "SNAPSHOT" or keep < 1:
            return 0
        rows = self.db.query(
            "SELECT `batch_id` FROM `etl_batch_history` WHERE `dataset` = %s AND `status` = 'SUCCESS' "
            "AND `published` = 1 ORDER BY `source_ts` DESC, `ended_at` DESC LIMIT %s",
            (self.cfg.dataset, keep))
        keep_ids = [r[0] for r in rows]
        if not keep_ids:
            return 0
        placeholders = ", ".join(["%s"] * len(keep_ids))
        total = 0
        while True:
            n = self.db.execute(
                f"DELETE FROM {q(self.cfg.target.snapshot_table)} WHERE `batch_id` NOT IN ({placeholders}) "
                f"AND `batch_id` <> COALESCE((SELECT `current_batch_id` FROM `etl_dataset_state` "
                f"WHERE `dataset` = %s), '') LIMIT 10000",
                keep_ids + [self.cfg.dataset])
            total += n or 0
            if not n:
                return total


def staging_column_names(cfg: DatasetConfig) -> Sequence[str]:
    return staging_columns(cfg)
