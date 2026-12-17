"""Runtime-independent ingest orchestration.

::

    acquire dataset lease
      -> discover files (event: 1 file version / schedule: unprocessed files)
      -> duplicate & out-of-order checks           (SKIPPED)
      -> register batch                             (RUNNING)
      -> stage rows (runtime specific: Stager)      stg_<table>, batch_id
      -> row errors -> etl_error_detail + s3 error/
      -> volume / error-rate check, reconciliation
      -> publish (load mode)  -> custom post_publish
      -> cleanup staging, retention                  (SUCCESS)
    on error: batch FAILED, files FAILED, staging cleaned, exception re-raised
    finally: release lease

Only the *staging* step differs between Glue Python Shell and Glue Spark.
"""
from __future__ import annotations

import re
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Callable, Dict, List, Optional, Protocol, Sequence

from .batch_manager import FAILED, SKIPPED, SUCCESS, BatchManager, SourceFile
from .config import DatasetConfig
from .exceptions import EtlError, InputContractError
from .loader import PublishResult, TiDBLoader
from .logger import get_logger
from .s3_client import ObjectInfo, S3Store
from .tidb_client import TiDBClient
from .validator import BatchStats, BatchValidator, RowError

JST = timezone(timedelta(hours=9))


def now_jst() -> datetime:
    return datetime.now(JST).replace(tzinfo=None)


@dataclass
class StageOutcome:
    stats: BatchStats
    errors: List[RowError] = field(default_factory=list)   # capped sample, stats has the totals
    staged_rows: int = 0


class Stager(Protocol):
    def __call__(self, ctx: "RunContext", batch_id: str, files: Sequence[SourceFile],
                 infos: Dict[str, ObjectInfo]) -> StageOutcome: ...


@dataclass
class RunContext:
    cfg: DatasetConfig
    args: Any                      # glue_context.JobArgs
    s3: S3Store
    db: TiDBClient
    hmac_key: Optional[bytes] = None
    plugin: Any = None
    clock: Callable[[], datetime] = now_jst


@dataclass
class RunSummary:
    status: str
    batch_id: Optional[str]
    files: int = 0
    total_rows: int = 0
    valid_rows: int = 0
    error_rows: int = 0
    loaded_rows: int = 0
    reason: str = ""
    skipped_partitions: int = 0


def source_ts_of(cfg: DatasetConfig, key: str, last_modified: datetime) -> datetime:
    """Business timestamp of a file: from the file name (preferred) or S3 LastModified (JST)."""
    m = cfg.source.file_regex.search(key)
    if m and "ts" in m.groupdict() and cfg.source.source_ts_format:
        try:
            return datetime.strptime(m.group("ts"), cfg.source.source_ts_format)
        except ValueError:
            raise InputContractError(f"timestamp in file name does not match {cfg.source.source_ts_format}")
    lm = last_modified if last_modified.tzinfo else last_modified.replace(tzinfo=timezone.utc)
    return lm.astimezone(JST).replace(tzinfo=None, microsecond=0)


def _match(cfg: DatasetConfig, key: str) -> bool:
    return bool(cfg.source.file_regex.fullmatch(key))


class IngestPipeline:
    def __init__(self, ctx: RunContext, stager: Stager):
        self.ctx = ctx
        self.cfg = ctx.cfg
        self.stager = stager
        self.bm = BatchManager(ctx.db, ctx.cfg.dataset)
        self.loader = TiDBLoader(ctx.db, ctx.cfg)
        self.log = get_logger("etl.pipeline", dataset=ctx.cfg.dataset, job_run_id=ctx.args.job_run_id)

    # ---------------------------------------------------------------- discovery
    def _event_file(self) -> List[ObjectInfo]:
        a = self.ctx.args
        if not _match(self.cfg, a.s3_key):
            raise InputContractError(f"key does not match source.file_pattern: {a.s3_key}")
        return [self.ctx.s3.head(a.data_bucket, a.s3_key, a.s3_version_id)]

    def _scheduled_files(self) -> List[ObjectInfo]:
        a = self.ctx.args
        keys = [k for k in self.ctx.s3.list_keys(a.data_bucket, self.cfg.source.prefix) if _match(self.cfg, k)]
        if self.cfg.trigger.suffixes:
            keys = [k for k in keys if k.lower().endswith(tuple(s.lower() for s in self.cfg.trigger.suffixes))]
        done = self.bm.processed_versions(a.data_bucket, keys) if not a.force_rerun else {}
        infos = []
        for k in keys:
            info = self.ctx.s3.head(a.data_bucket, k)
            if done.get(k) == info.version_id:
                continue
            infos.append(info)
        infos.sort(key=lambda i: (source_ts_of(self.cfg, i.key, i.last_modified), i.key))
        return infos[: a.max_files]

    # ---------------------------------------------------------------- main
    def run(self) -> RunSummary:
        a = self.ctx.args
        owner = f"{a.job_run_id}:{uuid.uuid4().hex[:8]}"
        self.bm.acquire_lock(owner, a.lock_ttl_minutes)
        try:
            return self._run_locked()
        finally:
            try:
                self.bm.release_lock(owner)
            except Exception:  # noqa: BLE001 - lease expires anyway
                self.log.error("failed to release dataset lock")

    def _skip(self, reason: str, f: Optional[SourceFile], update_file: bool = True) -> RunSummary:
        a = self.ctx.args
        batch_id = str(uuid.uuid4())
        self.bm.record_skip(batch_id, run_id=a.job_run_id, job_name=a.job_name, job_run_id=a.job_run_id,
                            execution_id=a.execution_id, trigger=a.trigger, f=f, reason=reason)
        if f is not None and update_file:
            self.bm.set_file_status(f, SKIPPED, batch_id)
        self.log.info("batch skipped", ctx={"reason": reason, "batch_id": batch_id})
        return RunSummary(SKIPPED, batch_id, files=1 if f else 0, reason=reason)

    def _run_locked(self) -> RunSummary:
        a, cfg = self.ctx.args, self.cfg
        infos = self._event_file() if a.trigger == "event" else self._scheduled_files()
        if not infos:
            return self._skip("no new files", None)

        files: List[SourceFile] = []
        info_by_key: Dict[str, ObjectInfo] = {}
        for info in infos:
            f = SourceFile(info.bucket, info.key, info.version_id, info.etag, info.size,
                           source_ts_of(cfg, info.key, info.last_modified))
            state = self.bm.register_file(f)
            if state.status in (SUCCESS, SKIPPED) and not a.force_rerun:
                if a.trigger == "event":
                    # Duplicate delivery: audit it, but keep the file's original status.
                    return self._skip(f"duplicate event: file version already {state.status} "
                                      f"(batch {state.batch_id})", f, update_file=False)
                continue
            files.append(f)
            info_by_key[f.key] = info
        if not files:
            return self._skip("all files already processed", None)

        if cfg.target.load_mode == "SNAPSHOT":
            if len(files) > 1:
                files = files[-1:]  # only the newest snapshot matters
            last = self.bm.state()["last_source_ts"]
            if last is not None and files[0].source_ts < last and not a.force_rerun:
                return self._skip(f"stale snapshot: {files[0].source_ts} < published {last}", files[0])

        batch_ts = max(f.source_ts for f in files)
        batch_id = str(uuid.uuid4())
        run_id = a.job_run_id
        log = self.log.bind(batch_id=batch_id)
        self.bm.start_batch(batch_id, run_id=run_id, job_name=a.job_name, job_run_id=a.job_run_id,
                            execution_id=a.execution_id, trigger=a.trigger, source_ts=batch_ts,
                            files=files, force_rerun=a.force_rerun)
        log.info("batch started", ctx={"files": len(files), "load_mode": cfg.target.load_mode})

        stats = BatchStats()
        try:
            outcome = self.stager(self.ctx, batch_id, files, info_by_key)
            stats = outcome.stats
            if outcome.errors:
                self.bm.record_errors(batch_id, outcome.errors, cfg.validation.max_error_rows_stored)
                self._write_error_report(batch_id, outcome.errors)
            log.info("staged", ctx={"total": stats.total_rows, "valid": stats.valid_rows,
                                    "errors": stats.error_rows, "duplicates": stats.duplicate_rows})
            BatchValidator(cfg).check_volume(stats)
            self.loader.reconcile(batch_id, stats.valid_rows, stats.sums)

            result: PublishResult = self.loader.publish(batch_id, run_id, self.ctx.clock(), batch_ts,
                                                        stats.valid_rows)
            published = bool(result.published_partitions) or cfg.target.load_mode in ("UPSERT", "FULL_REFRESH") \
                or (cfg.target.load_mode == "APPEND" and not cfg.target.replace_partition_by)
            if published and self.ctx.plugin is not None and hasattr(self.ctx.plugin, "post_publish"):
                self.ctx.plugin.post_publish(self.ctx, batch_id, result)

            self.loader.cleanup_staging(batch_id)
            status = SUCCESS if published else SKIPPED
            reason = "" if published else "nothing published (older than data in TiDB)"
            self.bm.finish_batch(batch_id, status, total=stats.total_rows, success=stats.valid_rows,
                                 errors=stats.error_rows, loaded=result.loaded_rows, published=published,
                                 error_message=reason or None,
                                 details={"duplicates": stats.duplicate_rows,
                                          "skipped_partitions": len(result.skipped_partitions),
                                          "sums": {k: str(v) for k, v in stats.sums.items()}})
            for f in files:
                self.bm.set_file_status(f, status, batch_id)
            if cfg.target.load_mode == "SNAPSHOT":
                self.loader.purge_old_snapshots(cfg.target.snapshot_retention)
            self._archive(files, info_by_key)
            self._write_manifest(batch_id, status, files, stats, result)
            log.info("batch finished", ctx={"status": status, "loaded": result.loaded_rows})
            return RunSummary(status, batch_id, len(files), stats.total_rows, stats.valid_rows,
                              stats.error_rows, result.loaded_rows, reason, len(result.skipped_partitions))
        except EtlError as exc:
            self._fail(batch_id, files, stats, exc.error_code, str(exc), exc.details)
            raise
        except Exception as exc:  # unexpected: still record it, then fail the Glue run
            self._fail(batch_id, files, stats, "UNEXPECTED", f"{type(exc).__name__}: {exc}", None)
            raise

    # ---------------------------------------------------------------- helpers
    def _fail(self, batch_id: str, files: Sequence[SourceFile], stats: BatchStats, code: str,
              message: str, details: Optional[Dict[str, Any]]) -> None:
        self.log.error("batch failed", ctx={"batch_id": batch_id, "error_code": code, "error": message[:500]})
        for step in (
            lambda: self.loader.cleanup_staging(batch_id),
            lambda: self.bm.finish_batch(batch_id, FAILED, total=stats.total_rows, success=stats.valid_rows,
                                         errors=stats.error_rows, error_code=code, error_message=message,
                                         details=details),
            lambda: [self.bm.set_file_status(f, FAILED, batch_id) for f in files],
        ):
            try:
                step()
            except Exception as exc:  # noqa: BLE001 - best effort, keep original error
                self.log.error("failure bookkeeping step failed", ctx={"error": str(exc)[:300]})

    def _write_error_report(self, batch_id: str, errors: Sequence[RowError]) -> None:
        rows = [{"s3_key": e.source_file, "row_no": e.row_no, "column": e.column, "code": e.code,
                 "message": e.message} for e in errors[: self.cfg.validation.max_error_rows_stored]]
        key = f"error/{self.cfg.dataset}/{batch_id}/errors.jsonl"
        try:
            self.ctx.s3.put_jsonl(self.ctx.args.data_bucket, key, rows)
        except Exception:  # noqa: BLE001 - DB already has the errors
            self.log.warning("could not write error report to S3")

    def _write_manifest(self, batch_id, status, files, stats, result) -> None:
        manifest = {
            "dataset": self.cfg.dataset, "batch_id": batch_id, "status": status,
            "files": [{"key": f.key, "version_id": f.version_id, "source_ts": f.source_ts} for f in files],
            "total_rows": stats.total_rows, "valid_rows": stats.valid_rows, "error_rows": stats.error_rows,
            "loaded_rows": result.loaded_rows,
            "sums": {k: str(v) for k, v in stats.sums.items()},
        }
        try:
            self.ctx.s3.put_json(self.ctx.args.data_bucket,
                                 f"processed/{self.cfg.dataset}/{batch_id}/manifest.json", manifest)
        except Exception:  # noqa: BLE001
            self.log.warning("could not write manifest")

    def _archive(self, files: Sequence[SourceFile], infos: Dict[str, ObjectInfo]) -> None:
        for f in files:
            name = re.sub(r"^raw/", "", f.key)
            dest = f"archive/{f.source_ts:%Y/%m/%d}/{name}"
            try:
                self.ctx.s3.copy_version(infos[f.key], self.ctx.args.data_bucket, dest)
            except Exception:  # noqa: BLE001 - raw stays (versioned) and lifecycle-managed
                self.log.warning("archive copy failed", ctx={"key": f.key})


def sum_decimal(values: Dict[str, Any]) -> Dict[str, Decimal]:
    return {k: Decimal(str(v)) for k, v in values.items()}
