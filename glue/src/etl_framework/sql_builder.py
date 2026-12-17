"""SQL generation for staging and publish steps.

All identifiers come from a validated config (lower_snake) and are back-quoted; all values
are bound parameters (``%s``). No value is ever formatted into SQL text.
"""
from __future__ import annotations

from typing import List, Sequence, Tuple

from .config import DatasetConfig
from .schema_manager import q, staging_columns

#: Metadata columns every target table carries (written at publish time).
TARGET_META = ("batch_id", "run_id", "source_file_name", "source_s3_key",
               "source_version_id", "source_ts", "processing_date_time")


def _cols(names: Sequence[str]) -> str:
    return ", ".join(q(n) for n in names)


def insert_staging(cfg: DatasetConfig) -> str:
    cols = staging_columns(cfg)
    placeholders = ", ".join(["%s"] * len(cols))
    # Idempotent: a retried Spark task / rerun re-inserts the same (batch_id, row_key).
    return (f"INSERT INTO {q(cfg.target.stage_table)} ({_cols(cols)}) VALUES ({placeholders}) "
            f"ON DUPLICATE KEY UPDATE {q('row_no')} = VALUES({q('row_no')})")


def staging_stats(cfg: DatasetConfig) -> str:
    sums = "".join(f", SUM({q(c)})" for c in cfg.reconcile_sum_columns)
    return f"SELECT COUNT(*){sums} FROM {q(cfg.target.stage_table)} WHERE {q('batch_id')} = %s"


def delete_staging(cfg: DatasetConfig, limit: int = 10000) -> str:
    return (f"DELETE FROM {q(cfg.target.stage_table)} WHERE {q('batch_id')} = %s "
            f"LIMIT {int(limit)}")


def _dedupe_keys(cfg: DatasetConfig) -> Tuple[str, ...]:
    return cfg.dedupe.keys or cfg.target.primary_key


def deduped_select(cfg: DatasetConfig, extra_where: str = "") -> str:
    """SELECT one row per key from the batch's staging rows.

    Parameters: ``batch_id`` followed by any parameters used in ``extra_where``.
    """
    cols = cfg.column_names + ["source_s3_key", "source_version_id", "source_ts"]
    where = f"s.{q('batch_id')} = %s" + (f" AND {extra_where}" if extra_where else "")
    keys = _dedupe_keys(cfg)
    if not keys:
        return f"SELECT {_cols(cols)} FROM {q(cfg.target.stage_table)} s WHERE {where}"
    direction = "DESC" if cfg.dedupe.keep == "last" else "ASC"
    return (
        f"SELECT {_cols(cols)} FROM ("
        f"SELECT s.*, ROW_NUMBER() OVER (PARTITION BY {_cols(keys)} "
        f"ORDER BY s.{q('source_ts')} {direction}, s.{q('source_s3_key')} {direction}, "
        f"s.{q('row_no')} {direction}) AS `_rn` "
        f"FROM {q(cfg.target.stage_table)} s WHERE {where}) r WHERE r.`_rn` = 1"
    )


def _insert_select(cfg: DatasetConfig, table: str, extra_where: str = "") -> str:
    """INSERT INTO <table> (business cols + metadata) SELECT ... FROM deduped staging.

    Parameters: batch_id, run_id, processing_date_time, batch_id (staging filter), extra...
    """
    target_cols = cfg.column_names + list(TARGET_META)
    select_cols = (
        ", ".join(f"d.{q(c)}" for c in cfg.column_names)
        + ", %s, %s, SUBSTRING_INDEX(d.`source_s3_key`, '/', -1), d.`source_s3_key`,"
          " d.`source_version_id`, d.`source_ts`, %s"
    )
    return (f"INSERT INTO {q(table)} ({_cols(target_cols)}) "
            f"SELECT {select_cols} FROM ({deduped_select(cfg, extra_where)}) d")


def insert_snapshot(cfg: DatasetConfig) -> str:
    return _insert_select(cfg, cfg.target.snapshot_table)


def upsert(cfg: DatasetConfig, chunk_where: str = "") -> str:
    """Out-of-order safe upsert: a row is updated only by data from a newer (or same) file.

    ``source_ts`` is assigned last because MySQL/TiDB evaluates the assignments left to
    right and later ``IF`` conditions must still see the *old* source_ts.
    """
    pk = set(cfg.target.primary_key)
    t = q(cfg.target.table)
    # Target columns are table-qualified: unqualified names could resolve to the SELECT's
    # derived table (same column names) and raise "column is ambiguous".
    guard = f"VALUES({q('source_ts')}) >= {t}.{q('source_ts')} OR {t}.{q('source_ts')} IS NULL"
    updatable = [c for c in cfg.column_names if c not in pk] + [
        "batch_id", "run_id", "source_file_name", "source_s3_key", "source_version_id",
        "processing_date_time"]
    sets = [f"{t}.{q(c)} = IF({guard}, VALUES({q(c)}), {t}.{q(c)})" for c in updatable]
    sets.append(f"{t}.{q('updated_at')} = IF({guard}, CURRENT_TIMESTAMP(6), {t}.{q('updated_at')})")
    sets.append(f"{t}.{q('source_ts')} = IF({guard}, VALUES({q('source_ts')}), {t}.{q('source_ts')})")
    return _insert_select(cfg, cfg.target.table, chunk_where) + " ON DUPLICATE KEY UPDATE " + ", ".join(sets)


def append_ignore_existing(cfg: DatasetConfig, chunk_where: str = "") -> str:
    """APPEND without partitions: rows whose PK already exists are left unchanged."""
    first_pk = cfg.target.primary_key[0] if cfg.target.primary_key else cfg.column_names[0]
    t = q(cfg.target.table)
    return (_insert_select(cfg, cfg.target.table, chunk_where)
            + f" ON DUPLICATE KEY UPDATE {t}.{q(first_pk)} = {t}.{q(first_pk)}")


def chunk_predicate(cfg: DatasetConfig) -> str:
    """Hash split on the dedupe key so each key lives in exactly one chunk.

    Parameters: n_chunks, chunk_index.
    """
    keys = _dedupe_keys(cfg) or ("row_key",)
    expr = "CONCAT_WS('|', " + ", ".join(f"s.{q(k)}" for k in keys) + ")"
    return f"CRC32({expr}) % %s = %s"


# ----------------------------------------------------------------- partitions (APPEND)

def partition_list(cfg: DatasetConfig) -> str:
    cols = _cols(cfg.target.replace_partition_by)
    return (f"SELECT {cols}, MAX({q('source_ts')}) FROM {q(cfg.target.stage_table)} "
            f"WHERE {q('batch_id')} = %s GROUP BY {cols} ORDER BY {cols}")


def partition_where(cfg: DatasetConfig, alias: str = "") -> str:
    prefix = f"{alias}." if alias else ""
    return " AND ".join(f"{prefix}{q(c)} = %s" for c in cfg.target.replace_partition_by)


def partition_newest_ts(cfg: DatasetConfig) -> str:
    return f"SELECT MAX({q('source_ts')}) FROM {q(cfg.target.table)} WHERE {partition_where(cfg)}"


def partition_delete(cfg: DatasetConfig) -> str:
    return f"DELETE FROM {q(cfg.target.table)} WHERE {partition_where(cfg)}"


def partition_insert(cfg: DatasetConfig) -> str:
    return _insert_select(cfg, cfg.target.table, partition_where(cfg, "s"))


# ----------------------------------------------------------------- full refresh

def full_refresh_statements(cfg: DatasetConfig) -> List[str]:
    t = cfg.target.table
    new, old = f"{t}__new", f"{t}__old"
    return [
        f"DROP TABLE IF EXISTS {q(new)}",
        f"DROP TABLE IF EXISTS {q(old)}",
        f"CREATE TABLE {q(new)} LIKE {q(t)}",
        _insert_select(cfg, new),  # params: batch_id, run_id, ts, batch_id
        # One RENAME statement swaps both names atomically: readers never see a missing table.
        f"RENAME TABLE {q(t)} TO {q(old)}, {q(new)} TO {q(t)}",
        f"DROP TABLE {q(old)}",
    ]
