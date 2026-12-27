"""Staging step for the Glue Spark runtime.

Flow (driver):
  1. ZIP sources are downloaded to the driver, checked/extracted by ``zip_safe`` and the parts
     uploaded to ``s3://<data>/temp/<dataset>/<batch_id>/``.
  2. Each input file is read as raw bytes (``read_lines``, so CP932 is decoded by Python, not
     by Spark) and numbered with ``zipWithIndex`` -> exact physical line numbers per file,
     deterministic on task retry.
  3. ``mapPartitions(process_partition)`` applies the shared RowProcessor.
  4. Counts/sums are computed with Spark actions (no ``collect`` of data rows); only a
     bounded sample of error rows is brought to the driver.
  5. Valid rows are ``coalesce``-d to ``db_write_partitions`` and written with
     ``foreachPartition``-style PyMySQL batches (idempotent upsert into staging).

Assumption: delimited records never contain embedded line breaks inside quotes.
"""
from __future__ import annotations

import json
import os
import shutil
import tempfile
from decimal import Decimal
from functools import partial
from typing import Any, Dict, List, Sequence, Tuple

from ..batch_manager import SourceFile
from ..exceptions import ConfigError
from ..logger import get_logger
from ..pipeline import RunContext, StageOutcome
from ..s3_client import ObjectInfo
from ..validator import BatchStats, RowError
from ..zip_safe import safe_extract
from .partition import ERR, OK, dedupe_key, process_partition, sum_columns, write_partition

log = get_logger("etl.spark")


def _executor_connect(secret_id, ca_uri, tls):
    """Executed on executors: fetch credentials there (they are never put in the closure)."""
    import boto3

    from ..runner import get_secret_json, local_secret_from_env
    from ..s3_client import parse_s3_uri
    from ..tidb_client import connect_pymysql

    secret = get_secret_json(secret_id) if secret_id else local_secret_from_env()
    ca_path = None
    if ca_uri:
        ca_path = os.path.join(tempfile.gettempdir(), "tidb-ca.pem")
        if not os.path.exists(ca_path):
            bucket, key = parse_s3_uri(ca_uri)
            boto3.client("s3").download_file(bucket, key, ca_path)
    return connect_pymysql(secret, ca_path=ca_path, tls=tls)


def read_lines(spark, path: str):
    """RDD of ``(line as raw bytes, 0-based line index)`` of one file, in file order.

    Not ``sc.textFile``: even with ``use_unicode=False`` the JVM decodes every line as UTF-8
    first, which destroys CP932 bytes. The text data source keeps the original bytes, and the
    cast to binary returns them unchanged.
    """
    from pyspark.sql.functions import col

    return spark.read.text(path).select(col("value").cast("binary")).rdd \
        .map(lambda r: bytes(r[0])).zipWithIndex()


def _expand_inputs(ctx: RunContext, batch_id: str, files: Sequence[SourceFile],
                   infos: Dict[str, ObjectInfo]) -> List[Tuple[str, str, str, str, Any]]:
    """Return [(s3a path, label, s3_key, version_id, source_ts)] — ZIPs are extracted."""
    cfg, args = ctx.cfg, ctx.args
    out = []
    for f in files:
        is_zip = cfg.source.compression == "zip" or (
            cfg.source.compression == "auto" and f.key.lower().endswith(".zip"))
        if not is_zip:
            out.append((f"s3://{f.bucket}/{f.key}", f.key, f.key, f.version_id, f.source_ts))
            continue
        local_dir = tempfile.mkdtemp(prefix="zip-")
        try:
            archive = ctx.s3.download(infos[f.key], f"{cfg.dataset}/{batch_id}")
            parts = safe_extract(archive, os.path.join(local_dir, "x"), cfg.source.zip)
            for p in parts:
                key = f"temp/{cfg.dataset}/{batch_id}/{os.path.basename(f.key)}/{os.path.basename(p.path)}"
                ctx.s3.upload_file(p.path, args.data_bucket, key)
                out.append((f"s3://{args.data_bucket}/{key}", f"{f.key}!{p.archive_name}", f.key,
                            f.version_id, f.source_ts))
        finally:
            shutil.rmtree(local_dir, ignore_errors=True)
    return out


def spark_stager(ctx: RunContext, batch_id: str, files: Sequence[SourceFile],
                 infos: Dict[str, ObjectInfo]) -> StageOutcome:
    from pyspark import StorageLevel
    from pyspark.sql import SparkSession

    cfg, args = ctx.cfg, ctx.args
    if cfg.source.format == "parquet":
        raise ConfigError("parquet sources: use the python_shell runtime or extend the Spark reader")
    spark = SparkSession.builder.getOrCreate()
    sc = spark.sparkContext

    inputs = _expand_inputs(ctx, batch_id, files, infos)
    meta = {i: (label, key, vid, ts.isoformat() if ts else None)
            for i, (_, label, key, vid, ts) in enumerate(inputs)}
    meta_b = sc.broadcast(meta)
    cfg_json = json.dumps(cfg.raw, ensure_ascii=False)

    rdds = []
    for i, (path, *_rest) in enumerate(inputs):
        rdd = read_lines(spark, path).map(lambda x, i=i: (i, x[1] + 1, x[0]))
        rdds.append(rdd)
    lines = sc.union(rdds) if len(rdds) > 1 else rdds[0]

    hmac_key = ctx.hmac_key
    processed = lines.mapPartitions(
        lambda it: process_partition(it, cfg_json, meta_b.value, hmac_key)
    ).persist(StorageLevel.MEMORY_AND_DISK)

    ok = processed.filter(lambda r: r[0] == OK).map(lambda r: r[1])
    err = processed.filter(lambda r: r[0] == ERR).map(lambda r: r[1])

    stats = BatchStats()
    stats.valid_rows = ok.count()
    err_lines = err.map(lambda e: (e[0], e[1])).distinct().count()
    stats.error_rows = err_lines

    # Duplicate handling: publish SQL keeps one row per key; here we count, or reject.
    keyed = ok.map(lambda r: (dedupe_key(cfg, r), 1))
    dup_counts = keyed.reduceByKey(lambda a, b: a + b).filter(lambda kv: kv[1] > 1)
    errors: List[RowError] = []
    if cfg.dedupe.on_duplicate == "error" and not dup_counts.isEmpty():
        dup_keys = sc.broadcast(set(dup_counts.keys().collect()))  # duplicated keys only (expected small)
        order = (lambda r: (r[4] or "", r[2], r[1]))
        dups = ok.filter(lambda r: dedupe_key(cfg, r) in dup_keys.value) \
            .map(lambda r: (dedupe_key(cfg, r), r)).groupByKey() \
            .flatMap(lambda kv: sorted(kv[1], key=order)[1:])
        rejected = dups.map(lambda r: r[0]).collect()
        rejected_set = sc.broadcast(set(rejected))
        for r in dups.take(cfg.validation.max_error_rows_stored):
            errors.append(RowError(r[1], ",".join(cfg.dedupe.keys or cfg.target.primary_key),
                                   "DUPLICATE_KEY", "duplicate key", r[2]))
        ok = ok.filter(lambda r: r[0] not in rejected_set.value)
        stats.valid_rows -= len(rejected)
        stats.error_rows += len(rejected)
    else:
        stats.duplicate_rows = dup_counts.map(lambda kv: kv[1] - 1).sum() if not dup_counts.isEmpty() else 0
    stats.total_rows = stats.valid_rows + stats.error_rows

    if cfg.reconcile_sum_columns and stats.valid_rows:
        totals = ok.map(lambda r: sum_columns(cfg, r)).reduce(
            lambda a, b: tuple(x + y for x, y in zip(a, b)))
        stats.sums = {c: Decimal(t) for c, t in zip(cfg.reconcile_sum_columns, totals)}

    cap = cfg.validation.max_error_rows_stored
    for label, row_no, column, code, message in err.take(cap - len(errors) if cap > len(errors) else 0):
        errors.append(RowError(row_no, column, code, message, label))

    connect = partial(_executor_connect, args.secret_id, args.tidb_ca_uri, args.tls)
    batch_size = cfg.runtime.db_batch_size
    written = ok.coalesce(max(1, cfg.runtime.db_write_partitions)).mapPartitions(
        lambda rows: write_partition(rows, cfg_json, batch_id, connect, batch_size)).sum()

    processed.unpersist()
    # Spark reads the *current* object, not a pinned version: make sure nobody replaced
    # the object while we were reading it (otherwise the batch would mix two versions).
    for f in files:
        if not f.key.lower().endswith(".zip"):
            current = ctx.s3.head(f.bucket, f.key)
            if current.version_id != f.version_id:
                from ..exceptions import InputContractError
                raise InputContractError(f"object replaced during load: {f.key}; rerun the new version")
    if any(f.key.lower().endswith(".zip") for f in files):
        try:
            ctx.s3.delete_prefix(args.data_bucket, f"temp/{cfg.dataset}/{batch_id}/")
        except Exception:  # noqa: BLE001 - lifecycle rule expires temp/ anyway
            log.warning("temp cleanup failed")
    log.info("spark staging done", ctx={"inputs": len(inputs), "written": int(written)})
    return StageOutcome(stats=stats, errors=errors, staged_rows=int(written))
