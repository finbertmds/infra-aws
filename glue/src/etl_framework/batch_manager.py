"""Import history, dataset lease lock and batch status (tables in ``sql/management``).

Status life cycle (etl_batch_history.status)::

    RUNNING -> SUCCESS | FAILED | SKIPPED

(``PENDING`` is used by etl_file_history for files discovered but not yet loaded.)
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Dict, Iterable, List, Optional, Sequence

from .exceptions import LockNotAcquiredError
from .tidb_client import TiDBClient
from .validator import RowError

PENDING, RUNNING, SUCCESS, FAILED, SKIPPED = "PENDING", "RUNNING", "SUCCESS", "FAILED", "SKIPPED"


@dataclass(frozen=True)
class SourceFile:
    bucket: str
    key: str
    version_id: str
    etag: str = ""
    size: int = 0
    source_ts: Optional[datetime] = None


@dataclass(frozen=True)
class FileState:
    status: str
    batch_id: Optional[str]
    attempt_count: int


class BatchManager:
    def __init__(self, db: TiDBClient, dataset: str):
        self.db = db
        self.dataset = dataset

    # -------------------------------------------------------------- dataset lock
    def ensure_dataset(self) -> None:
        self.db.execute(
            "INSERT INTO `etl_dataset_state` (`dataset`) VALUES (%s) "
            "ON DUPLICATE KEY UPDATE `dataset` = `dataset`", (self.dataset,))

    def acquire_lock(self, owner: str, ttl_minutes: int) -> None:
        """Lease lock: survives crashed jobs (expires) and needs no long transaction."""
        self.ensure_dataset()
        n = self.db.execute(
            "UPDATE `etl_dataset_state` SET `lock_owner` = %s, "
            "`lock_expires_at` = DATE_ADD(CURRENT_TIMESTAMP(6), INTERVAL %s MINUTE) "
            "WHERE `dataset` = %s AND (`lock_owner` IS NULL OR `lock_owner` = %s "
            "OR `lock_expires_at` < CURRENT_TIMESTAMP(6))",
            (owner, int(ttl_minutes), self.dataset, owner))
        if not n:
            row = self.db.query_one(
                "SELECT `lock_owner`, `lock_expires_at` FROM `etl_dataset_state` WHERE `dataset` = %s",
                (self.dataset,))
            raise LockNotAcquiredError(
                f"dataset {self.dataset} is locked", details={"owner": row[0] if row else None,
                                                              "expires_at": str(row[1]) if row else None})

    def release_lock(self, owner: str) -> None:
        self.db.execute(
            "UPDATE `etl_dataset_state` SET `lock_owner` = NULL, `lock_expires_at` = NULL "
            "WHERE `dataset` = %s AND `lock_owner` = %s", (self.dataset, owner))

    def state(self) -> Dict[str, Any]:
        row = self.db.query_one(
            "SELECT `current_batch_id`, `last_source_ts` FROM `etl_dataset_state` WHERE `dataset` = %s",
            (self.dataset,))
        return {"current_batch_id": row[0], "last_source_ts": row[1]} if row else {
            "current_batch_id": None, "last_source_ts": None}

    # -------------------------------------------------------------- files
    def register_file(self, f: SourceFile) -> FileState:
        """Insert the file version once; later deliveries only bump attempt_count."""
        self.db.execute(
            "INSERT INTO `etl_file_history` (`dataset`, `bucket`, `s3_key`, `version_id`, `etag`, "
            "`size_bytes`, `source_ts`, `status`) VALUES (%s, %s, %s, %s, %s, %s, %s, 'PENDING') "
            "ON DUPLICATE KEY UPDATE `attempt_count` = `attempt_count` + 1, "
            "`last_seen_at` = CURRENT_TIMESTAMP(6)",
            (self.dataset, f.bucket, f.key, f.version_id, f.etag, f.size, f.source_ts))
        row = self.db.query_one(
            "SELECT `status`, `batch_id`, `attempt_count` FROM `etl_file_history` "
            "WHERE `dataset` = %s AND `bucket` = %s AND `s3_key` = %s AND `version_id` = %s",
            (self.dataset, f.bucket, f.key, f.version_id))
        return FileState(row[0], row[1], int(row[2]))

    def processed_versions(self, bucket: str, keys: Sequence[str]) -> Dict[str, str]:
        """Map s3_key -> version_id for files of this dataset already loaded successfully."""
        if not keys:
            return {}
        out: Dict[str, str] = {}
        for i in range(0, len(keys), 500):
            part = list(keys[i:i + 500])
            ph = ", ".join(["%s"] * len(part))
            for key, version in self.db.query(
                    f"SELECT `s3_key`, `version_id` FROM `etl_file_history` WHERE `dataset` = %s "
                    f"AND `bucket` = %s AND `status` IN ('SUCCESS', 'SKIPPED') AND `s3_key` IN ({ph})",
                    [self.dataset, bucket] + part):
                out[key] = version
        return out

    def set_file_status(self, f: SourceFile, status: str, batch_id: Optional[str]) -> None:
        self.db.execute(
            "UPDATE `etl_file_history` SET `status` = %s, `batch_id` = %s, "
            "`processed_at` = CURRENT_TIMESTAMP(6) "
            "WHERE `dataset` = %s AND `bucket` = %s AND `s3_key` = %s AND `version_id` = %s",
            (status, batch_id, self.dataset, f.bucket, f.key, f.version_id))

    # -------------------------------------------------------------- batches
    def start_batch(self, batch_id: str, *, run_id: str, job_name: str, job_run_id: str,
                    execution_id: str, trigger: str, source_ts: Optional[datetime],
                    files: Iterable[SourceFile], force_rerun: bool) -> None:
        files = list(files)
        self.db.execute(
            "INSERT INTO `etl_batch_history` (`batch_id`, `dataset`, `run_id`, `job_name`, `job_run_id`, "
            "`execution_id`, `trigger_type`, `status`, `source_ts`, `file_count`, `source_bucket`, "
            "`source_key`, `source_version_id`, `force_rerun`) "
            "VALUES (%s, %s, %s, %s, %s, %s, %s, 'RUNNING', %s, %s, %s, %s, %s, %s)",
            (batch_id, self.dataset, run_id, job_name, job_run_id, execution_id, trigger, source_ts,
             len(files), files[0].bucket if files else None,
             files[0].key if len(files) == 1 else None,
             files[0].version_id if len(files) == 1 else None, 1 if force_rerun else 0))
        for f in files:
            self.set_file_status(f, RUNNING, batch_id)

    def finish_batch(self, batch_id: str, status: str, *, total: int = 0, success: int = 0,
                     errors: int = 0, loaded: int = 0, published: bool = False,
                     error_code: Optional[str] = None, error_message: Optional[str] = None,
                     details: Optional[Dict[str, Any]] = None) -> None:
        self.db.execute(
            "UPDATE `etl_batch_history` SET `status` = %s, `total_records` = %s, `success_records` = %s, "
            "`error_records` = %s, `loaded_records` = %s, `published` = %s, `error_code` = %s, "
            "`error_message` = %s, `details` = %s, `ended_at` = CURRENT_TIMESTAMP(6) WHERE `batch_id` = %s",
            (status, total, success, errors, loaded, 1 if published else 0, error_code,
             (error_message or "")[:2000] or None,
             json.dumps(details, ensure_ascii=False, default=str) if details else None, batch_id))

    def record_skip(self, batch_id: str, *, run_id: str, job_name: str, job_run_id: str,
                    execution_id: str, trigger: str, f: Optional[SourceFile], reason: str) -> None:
        self.db.execute(
            "INSERT INTO `etl_batch_history` (`batch_id`, `dataset`, `run_id`, `job_name`, `job_run_id`, "
            "`execution_id`, `trigger_type`, `status`, `source_ts`, `file_count`, `source_bucket`, `source_key`, "
            "`source_version_id`, `error_message`, `ended_at`) "
            "VALUES (%s, %s, %s, %s, %s, %s, %s, 'SKIPPED', %s, %s, %s, %s, %s, %s, CURRENT_TIMESTAMP(6))",
            (batch_id, self.dataset, run_id, job_name, job_run_id, execution_id, trigger,
             f.source_ts if f else None, 1 if f else 0, f.bucket if f else None, f.key if f else None,
             f.version_id if f else None, reason[:2000]))

    def record_errors(self, batch_id: str, errors: Sequence[RowError], limit: int) -> int:
        rows = [(batch_id, e.source_file[:1024] or None, e.row_no, e.column, e.code, e.message[:500])
                for e in list(errors)[:limit]]
        self.db.executemany(
            "INSERT INTO `etl_error_detail` (`batch_id`, `s3_key`, `row_no`, `column_name`, `error_code`, "
            "`error_message`) VALUES (%s, %s, %s, %s, %s, %s)", rows)
        return len(rows)

    def stale_running_batches(self, older_than_minutes: int) -> List[str]:
        return [r[0] for r in self.db.query(
            "SELECT `batch_id` FROM `etl_batch_history` WHERE `dataset` = %s AND `status` = 'RUNNING' "
            "AND `started_at` < DATE_SUB(CURRENT_TIMESTAMP(6), INTERVAL %s MINUTE)",
            (self.dataset, int(older_than_minutes)))]
