"""One-off / scheduled tasks run as ``aiplatform run-task <name>``.

EventBridge Scheduler starts the shared image with a container command
override, e.g. ``["run-task", "reconcile-stuck-jobs"]``. A task returns a
summary; any exception exits non-zero so the "scheduled task failed"
EventBridge rule (ECS Task State Change, exitCode != 0) fires.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable
from typing import Any

from psycopg.types.json import Jsonb
from psycopg_pool import AsyncConnectionPool

from . import jobs
from .config import Settings
from .queue import SqsPublisher

log = logging.getLogger(__name__)
Task = Callable[[Settings, AsyncConnectionPool], Awaitable[dict[str, Any]]]


async def reconcile_stuck_jobs(settings: Settings, pool: AsyncConnectionPool) -> dict[str, Any]:
    summary = await jobs.reconcile_stuck_jobs(pool, settings.stuck_job_minutes, settings.job_max_attempts)
    if settings.queue_url_reports:  # requeued jobs go out right away
        summary["relay"] = await jobs.publish_pending(pool, SqsPublisher(settings))
    return summary


async def relay_outbox(settings: Settings, pool: AsyncConnectionPool) -> dict[str, Any]:
    return await jobs.publish_pending(pool, SqsPublisher(settings), limit=500)


async def seed_demo(settings: Settings, pool: AsyncConnectionPool) -> dict[str, Any]:
    """Enqueue catalog + tracking sync for a demo owner (fixture data)."""
    publisher = SqsPublisher(settings)
    out = {}
    for job_type in ("catalog_sync", "tracking_ingest"):
        job = await jobs.create_job(pool, publisher, "demo-seed", job_type, {"source": "fixture"})
        out[job_type] = job["id"]
    return out


TASKS: dict[str, Task] = {
    "reconcile-stuck-jobs": reconcile_stuck_jobs,
    "relay-outbox": relay_outbox,
    "seed-demo": seed_demo,
}


async def run_task(name: str, settings: Settings, pool: AsyncConnectionPool) -> dict[str, Any]:
    if name not in TASKS:
        raise SystemExit(f"unknown task {name!r}; choose from {sorted(TASKS)}")
    async with pool.connection() as conn:
        run_id = (await (await conn.execute(
            "INSERT INTO app.task_runs (task) VALUES (%s) RETURNING id", (name,))).fetchone())["id"]
    ok, summary = False, {}
    try:
        summary = await TASKS[name](settings, pool)
        ok = True
        return summary
    except Exception as exc:
        summary = {"error": f"{type(exc).__name__}: {exc}"[:500]}
        raise
    finally:
        async with pool.connection() as conn:
            await conn.execute(
                "UPDATE app.task_runs SET finished_at = now(), ok = %s, summary = %s WHERE id = %s",
                (ok, Jsonb(json.loads(json.dumps(summary, default=str))), run_id))
        log.info("task finished", extra={"task": name, "ok": ok, "summary": summary})
