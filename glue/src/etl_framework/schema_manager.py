"""Schema helpers: SQL types and staging DDL generated from the dataset config.

Target tables are hand-written (``sql/ddl``) because they carry business decisions
(keys, indexes, comments). Staging tables are 100% derived from the config, so they are
generated here and committed to ``sql/staging`` by ``scripts/render_sql.py``; a unit test
keeps the committed files in sync.
"""
from __future__ import annotations

from typing import List

from .config import ColumnConfig, DatasetConfig


def q(identifier: str) -> str:
    """Quote an identifier that was already validated by the config parser."""
    if "`" in identifier:
        raise ValueError(f"invalid identifier {identifier!r}")
    return f"`{identifier}`"


def sql_type(col: ColumnConfig) -> str:
    if col.sql_type:
        return col.sql_type
    if col.type == "string":
        return f"VARCHAR({col.length or 255})"
    if col.type == "int":
        return "BIGINT"
    if col.type == "decimal":
        return f"DECIMAL({col.precision},{col.scale})"
    if col.type == "date":
        return "DATE"
    if col.type == "timestamp":
        return "DATETIME(6)"
    raise ValueError(col.type)


#: Staging metadata columns (in this order) before the business columns.
STAGING_META = (
    ("batch_id", "CHAR(36) NOT NULL"),
    ("row_key", "CHAR(64) NOT NULL"),
    ("row_no", "BIGINT NOT NULL"),
    ("source_s3_key", "VARCHAR(1024) NOT NULL"),
    ("source_version_id", "VARCHAR(1024) NOT NULL"),
    ("source_ts", "DATETIME(6) NULL"),
)


def staging_columns(cfg: DatasetConfig) -> List[str]:
    return [n for n, _ in STAGING_META] + cfg.column_names


def render_staging_ddl(cfg: DatasetConfig) -> str:
    lines = [f"    {q(n)} {t}" for n, t in STAGING_META]
    lines += [f"    {q(c.name)} {sql_type(c)} NULL" for c in cfg.staged_columns]
    lines.append("    `staged_at` DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)")
    # Clustered PK: row_key is a SHA-256 hash, so concurrent writers of one batch spread
    # over regions instead of hitting an auto-increment hotspot.
    lines.append("    PRIMARY KEY (`batch_id`, `row_key`) CLUSTERED")
    body = ",\n".join(lines)
    return (
        f"-- GENERATED from src/config/datasets/{cfg.dataset}.json by scripts/render_sql.py.\n"
        f"-- Do not edit by hand. Rows are keyed by batch_id; the loader deletes them after publish.\n"
        f"CREATE TABLE IF NOT EXISTS {q(cfg.target.stage_table)} (\n{body}\n)"
        f" DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin;\n"
    )
