"""Job domain logic shared by the REST API, the LangGraph tools and MCP.

Consistency between the jobs table and SQS uses a transactional outbox:
``create_job`` writes the job and an outbox row in one transaction, then tries
to publish right away. If SQS is unavailable the row stays pending and the
``relay-outbox`` scheduled task (and the next API publish attempt) sends it
later. Workers are idempotent on ``job_id``, so a duplicate send is harmless.
"""

from __future__ import annotations

import json
import logging
import uuid
from typing import Any, Literal

from psycopg.types.json import Jsonb
from psycopg_pool import AsyncConnectionPool
from pydantic import BaseModel, Field, ValidationError

from .config import JOB_QUEUES, get_settings
from .queue import Publisher

log = logging.getLogger(__name__)


class ReportParams(BaseModel):
    period_days: int = Field(default=7, ge=1, le=90)


class CatalogParams(BaseModel):
    source: Literal["fixture"] = "fixture"


class TrackingParams(BaseModel):
    source: Literal["fixture"] = "fixture"


PARAM_MODELS: dict[str, type[BaseModel]] = {
    "generate_report": ReportParams,
    "catalog_sync": CatalogParams,
    "tracking_ingest": TrackingParams,
}


class JobMessage(BaseModel):
    """SQS message body contract (version 1)."""

    v: Literal[1] = 1
    job_id: uuid.UUID
    type: str


class JobError(ValueError):
    pass


def validate_params(job_type: str, params: dict[str, Any] | None) -> dict[str, Any]:
    model = PARAM_MODELS.get(job_type)
    if model is None:
        raise JobError(f"unknown job type {job_type!r}; expected one of {sorted(PARAM_MODELS)}")
    try:
        return model.model_validate(params or {}).model_dump()
    except ValidationError as exc:
        raise JobError(exc.errors(include_url=False, include_context=False)) from exc


def _public(row: dict[str, Any] | None) -> dict[str, Any] | None:
    if row is None:
        return None
    out = dict(row)
    for key in ("id", "thread_id"):
        if out.get(key) is not None:
            out[key] = str(out[key])
    for key in ("created_at", "updated_at", "started_at", "finished_at"):
        if out.get(key) is not None:
            out[key] = out[key].isoformat()
    return out


JOB_COLUMNS = ("id, owner, type, params, status, result, error, attempts, idempotency_key, thread_id, "
               "created_at, updated_at, started_at, finished_at")


def is_enabled(job_type: str) -> bool:
    """Terraform only injects QUEUE_URL_<X> when the consumer service is enabled."""
    return bool(getattr(get_settings(), f"queue_url_{JOB_QUEUES[job_type]}", None))


async def create_job(
    pool: AsyncConnectionPool,
    publisher: Publisher | None,
    owner: str,
    job_type: str,
    params: dict[str, Any] | None = None,
    idempotency_key: str | None = None,
    thread_id: str | None = None,
) -> dict[str, Any]:
    clean = validate_params(job_type, params)
    job_id = uuid.uuid4()
    queue = JOB_QUEUES[job_type]
    if publisher is not None and not is_enabled(job_type):
        raise JobError(f"job type {job_type!r} is not enabled in this environment")
    async with pool.connection() as conn, conn.transaction():
        row = await (await conn.execute(
            f"INSERT INTO app.jobs (id, owner, type, params, idempotency_key, thread_id) "
            f"VALUES (%s, %s, %s, %s, %s, %s) "
            f"ON CONFLICT (owner, idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING "
            f"RETURNING {JOB_COLUMNS}",
            (job_id, owner, job_type, Jsonb(clean), idempotency_key, thread_id),
        )).fetchone()
        if row is None:  # same idempotency key: return the original job, no new message
            existing = await (await conn.execute(
                f"SELECT {JOB_COLUMNS} FROM app.jobs WHERE owner = %s AND idempotency_key = %s",
                (owner, idempotency_key),
            )).fetchone()
            return {**_public(existing), "deduplicated": True}
        outbox_id = (await (await conn.execute(
            "INSERT INTO app.outbox (job_id, queue, body) VALUES (%s, %s, %s) RETURNING id",
            (job_id, queue, Jsonb(JobMessage(job_id=job_id, type=job_type).model_dump(mode="json"))),
        )).fetchone())["id"]
    published = False
    if publisher is not None:
        published = (await publish_pending(pool, publisher, only_id=outbox_id))["published"] == 1
    log.info("job created", extra={"job_id": str(job_id), "type": job_type, "published": published})
    return {**_public(row), "enqueued": published}


async def publish_pending(
    pool: AsyncConnectionPool, publisher: Publisher, limit: int = 100, only_id: int | None = None
) -> dict[str, int]:
    """Send pending outbox rows; rows locked by another relay are skipped."""
    sent = failed = 0
    async with pool.connection() as conn, conn.transaction():
        where = "id = %s AND published_at IS NULL" if only_id is not None else "published_at IS NULL"
        args: tuple = (only_id,) if only_id is not None else ()
        rows = await (await conn.execute(
            f"SELECT id, queue, body FROM app.outbox WHERE {where} "
            f"ORDER BY id LIMIT {int(limit)} FOR UPDATE SKIP LOCKED",
            args,
        )).fetchall()
        for row in rows:
            try:
                await publisher.send(row["queue"], row["body"])
            except Exception as exc:  # keep the row pending; relay retries later
                failed += 1
                await conn.execute(
                    "UPDATE app.outbox SET attempts = attempts + 1, last_error = %s WHERE id = %s",
                    (f"{type(exc).__name__}: {exc}"[:500], row["id"]),
                )
                log.warning("outbox publish failed", extra={"outbox_id": row["id"], "error": str(exc)})
                continue
            sent += 1
            await conn.execute(
                "UPDATE app.outbox SET published_at = now(), attempts = attempts + 1 WHERE id = %s", (row["id"],)
            )
    return {"published": sent, "failed": failed, "scanned": len(rows)}


async def get_job(pool: AsyncConnectionPool, owner: str, job_id: str) -> dict[str, Any] | None:
    try:
        uuid.UUID(job_id)
    except ValueError:
        return None
    async with pool.connection() as conn:
        row = await (await conn.execute(
            f"SELECT {JOB_COLUMNS} FROM app.jobs WHERE id = %s AND owner = %s", (job_id, owner)
        )).fetchone()
    return _public(row)


async def list_jobs(pool: AsyncConnectionPool, owner: str, limit: int = 20) -> list[dict[str, Any]]:
    async with pool.connection() as conn:
        rows = await (await conn.execute(
            f"SELECT {JOB_COLUMNS} FROM app.jobs WHERE owner = %s ORDER BY created_at DESC LIMIT %s",
            (owner, max(1, min(limit, 100))),
        )).fetchall()
    return [_public(r) for r in rows]


def summarize_jobs(jobs: list[dict[str, Any]]) -> str:
    if not jobs:
        return "Bạn chưa có job nào."
    lines = [f"- {j['type']} {j['id'][:8]}: {j['status']}" for j in jobs[:10]]
    return "Các job gần đây:\n" + "\n".join(lines)


async def reconcile_stuck_jobs(
    pool: AsyncConnectionPool, stuck_minutes: int, max_attempts: int, requeue_after_minutes: int | None = None
) -> dict[str, int]:
    """Scheduled task: recover jobs left behind by crashed workers or lost messages.

    * ``running`` longer than ``stuck_minutes``: requeue (new outbox row) or
      mark failed once ``attempts >= max_attempts``.
    * ``queued`` longer than ``requeue_after_minutes`` with no pending outbox
      row (message lost or sent to the DLQ): requeue once more.
    """
    requeue_after = requeue_after_minutes or stuck_minutes * 2
    summary = {"requeued": 0, "failed": 0, "requeued_queued": 0}
    async with pool.connection() as conn, conn.transaction():
        stuck = await (await conn.execute(
            "SELECT id, type, attempts FROM app.jobs WHERE status = 'running' "
            "AND updated_at < now() - make_interval(mins => %s) FOR UPDATE SKIP LOCKED",
            (stuck_minutes,),
        )).fetchall()
        for job in stuck:
            if job["attempts"] >= max_attempts:
                await conn.execute(
                    "UPDATE app.jobs SET status = 'failed', error = 'stuck: worker did not finish', "
                    "finished_at = now(), updated_at = now() WHERE id = %s",
                    (job["id"],),
                )
                summary["failed"] += 1
            else:
                await _requeue(conn, job)
                summary["requeued"] += 1
        orphans = await (await conn.execute(
            "SELECT j.id, j.type, j.attempts FROM app.jobs j WHERE j.status = 'queued' "
            "AND j.updated_at < now() - make_interval(mins => %s) "
            "AND NOT EXISTS (SELECT 1 FROM app.outbox o WHERE o.job_id = j.id AND o.published_at IS NULL) "
            "FOR UPDATE OF j SKIP LOCKED",
            (requeue_after,),
        )).fetchall()
        for job in orphans:
            await _requeue(conn, job)
            summary["requeued_queued"] += 1
    return summary


async def _requeue(conn, job: dict[str, Any]) -> None:
    await conn.execute(
        "UPDATE app.jobs SET status = 'queued', updated_at = now() WHERE id = %s", (job["id"],)
    )
    await conn.execute(
        "INSERT INTO app.outbox (job_id, queue, body) VALUES (%s, %s, %s)",
        (job["id"], JOB_QUEUES[job["type"]],
         Jsonb(json.loads(JobMessage(job_id=job["id"], type=job["type"]).model_dump_json()))),
    )
