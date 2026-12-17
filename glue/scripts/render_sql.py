"""Render config-derived SQL into the repository.

  sql/staging/stg_<table>.sql   CREATE TABLE for the staging table (apply with the migrator)
  sql/merge/<dataset>.sql       the publish statements the loader executes (review only)

Usage:  python scripts/render_sql.py [--check]
  --check  exit 1 if a committed file differs from the generated one (used by tests / CI)
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from etl_framework import sql_builder as sb  # noqa: E402
from etl_framework.config import DatasetConfig, load_config_file  # noqa: E402
from etl_framework.schema_manager import render_staging_ddl  # noqa: E402


def render_merge(cfg: DatasetConfig) -> str:
    t = cfg.target
    parts = [
        f"-- GENERATED from src/config/datasets/{cfg.dataset}.json by scripts/render_sql.py (review only).",
        f"-- load_mode = {t.load_mode}. Placeholders (%s) are bound by the loader, in this order:",
        "--   batch_id, run_id, processing_date_time, batch_id [, chunk/partition params]",
        "",
        "-- staging insert (idempotent)",
        sb.insert_staging(cfg) + ";",
        "",
        "-- reconciliation",
        sb.staging_stats(cfg) + ";",
        "",
    ]
    if t.load_mode == "SNAPSHOT":
        parts += ["-- publish (one transaction, pointer moved first, guarded by source_ts)",
                  "UPDATE `etl_dataset_state` SET `current_batch_id` = %s, `last_source_ts` = %s "
                  "WHERE `dataset` = %s AND (`last_source_ts` IS NULL OR `last_source_ts` <= %s);",
                  sb.insert_snapshot(cfg) + ";"]
    elif t.load_mode == "UPSERT":
        parts += ["-- publish (hash-chunked when staged rows > chunk_rows)", sb.upsert(cfg) + ";"]
    elif t.load_mode == "APPEND" and t.replace_partition_by:
        parts += ["-- publish, per partition in one transaction",
                  sb.partition_list(cfg) + ";",
                  sb.partition_newest_ts(cfg) + " FOR UPDATE;",
                  sb.partition_delete(cfg) + ";",
                  sb.partition_insert(cfg) + ";"]
    elif t.load_mode == "APPEND":
        parts += [sb.append_ignore_existing(cfg) + ";"]
    else:
        parts += [s + ";" for s in sb.full_refresh_statements(cfg)]
    parts += ["", "-- cleanup", sb.delete_staging(cfg) + ";", ""]
    return "\n".join(parts)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    opts = ap.parse_args()
    outputs = {}
    for path in sorted((ROOT / "src/config/datasets").glob("*.json")):
        cfg = load_config_file(path)
        outputs[ROOT / f"sql/staging/{cfg.target.stage_table}.sql"] = render_staging_ddl(cfg)
        outputs[ROOT / f"sql/merge/{cfg.dataset}.sql"] = render_merge(cfg)
    stale = []
    for path, text in outputs.items():
        if opts.check:
            if not path.exists() or path.read_text(encoding="utf-8") != text:
                stale.append(str(path.relative_to(ROOT)))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
            print(f"wrote {path.relative_to(ROOT)}")
    if stale:
        print("out of date (run python scripts/render_sql.py):", *stale, sep="\n  ")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
