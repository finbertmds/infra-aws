"""Staging step for the Glue Python Shell runtime (streaming, single process)."""
from __future__ import annotations

import os
from typing import Dict, Iterator, List, Sequence

from .batch_manager import SourceFile
from .file_reader import iter_records
from .loader import StagedRow, TiDBLoader
from .pipeline import RunContext, StageOutcome
from .s3_client import ObjectInfo
from .validator import BatchStats, Deduplicator, RowError, RowProcessor, row_key


def python_stager(ctx: RunContext, batch_id: str, files: Sequence[SourceFile],
                  infos: Dict[str, ObjectInfo]) -> StageOutcome:
    cfg = ctx.cfg
    hook = getattr(ctx.plugin, "row_hook", None) if ctx.plugin else None
    processor = RowProcessor(cfg, ctx.hmac_key, hook)
    dedupe = Deduplicator(cfg)
    stats = BatchStats()
    errors: List[RowError] = []
    cap = cfg.validation.max_error_rows_stored

    def add_error(e: RowError) -> None:
        if len(errors) < cap:
            errors.append(e)

    def rows_of(path: str, f: SourceFile) -> Iterator[StagedRow]:
        with open(path, "rb") as stream:
            for row_no, fields in iter_records(stream, cfg.source):
                stats.total_rows += 1
                result = processor.process(row_no, fields, f.key)
                if result.record is None:
                    stats.error_rows += 1
                    for e in result.errors:
                        add_error(e)
                    continue
                is_dup, dup_error = dedupe.offer(result.record, row_no, f.key)
                if dup_error is not None:
                    stats.error_rows += 1
                    add_error(dup_error)
                    continue
                if is_dup:
                    stats.duplicate_rows += 1
                stats.valid_rows += 1
                stats.add_sums(result.record, cfg.reconcile_sum_columns)
                yield StagedRow(row_key(f.key, f.version_id, row_no), row_no, f.key,
                                f.version_id, f.source_ts, result.record)

    def rows() -> Iterator[StagedRow]:
        for f in files:
            path = ctx.s3.download(infos[f.key], f"{cfg.dataset}/{batch_id}")
            try:
                yield from rows_of(path, f)
            finally:
                try:
                    os.remove(path)  # Python Shell /tmp is small; never keep source copies
                except OSError:
                    pass

    staged = TiDBLoader(ctx.db, cfg).stage(batch_id, rows())
    return StageOutcome(stats=stats, errors=errors, staged_rows=staged)
