"""SQS consumer used by the ``worker``, ``catalog`` and ``tracking`` services.

Delivery semantics (SQS standard queue = at-least-once):

* The message is deleted only after the job's final status is committed.
* ``job_id`` is the idempotency key: a redelivered message for a finished job
  is acknowledged without running the handler again; handlers use upserts.
* A failure leaves the message in flight; it becomes visible again after a
  short backoff and moves to the DLQ after ``maxReceiveCount`` receives
  (Terraform ``queues`` map). Jobs reaching ``JOB_MAX_ATTEMPTS`` are failed.
* While a handler runs, a heartbeat extends the visibility timeout so slow
  jobs are not delivered twice.
* SIGTERM (ECS stop / scale-in) stops polling, finishes the current message
  and releases the rest of the batch (visibility 0) before exiting.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import signal
from dataclasses import dataclass, field
from typing import Any, Literal

from psycopg_pool import AsyncConnectionPool
from pydantic import ValidationError

from .config import JOB_QUEUES, Settings
from .handlers import HANDLERS
from .jobs import JobMessage

log = logging.getLogger(__name__)
Outcome = Literal["done", "retry", "reject"]


async def process_message(
    pool: AsyncConnectionPool, raw_body: str, queue: str, max_attempts: int
) -> tuple[Outcome, str]:
    try:
        msg = JobMessage.model_validate(json.loads(raw_body))
    except (ValueError, ValidationError) as exc:
        log.error("invalid message payload", extra={"queue": queue, "error": str(exc)[:300]})
        return "reject", "invalid payload"
    if JOB_QUEUES.get(msg.type) != queue or msg.type not in HANDLERS:
        log.error("message type not handled by this queue", extra={"queue": queue, "type": msg.type})
        return "reject", "wrong queue"

    # 1. Claim the job (short transaction, row lock).
    async with pool.connection() as conn, conn.transaction():
        job = await (await conn.execute(
            "SELECT id, owner, type, params, status, attempts, "
            "updated_at > now() - interval '60 seconds' AS fresh FROM app.jobs WHERE id = %s FOR UPDATE",
            (msg.job_id,),
        )).fetchone()
        if job is None:
            return "reject", "unknown job"
        if job["status"] in ("succeeded", "failed"):
            log.info("duplicate delivery ignored", extra={"job_id": str(msg.job_id), "status": job["status"]})
            return "done", f"already {job['status']}"
        if job["status"] == "running" and job["fresh"]:
            return "retry", "running elsewhere"
        if job["attempts"] >= max_attempts:
            await conn.execute(
                "UPDATE app.jobs SET status = 'failed', error = coalesce(error, 'max attempts reached'), "
                "finished_at = now(), updated_at = now() WHERE id = %s", (msg.job_id,))
            return "done", "max attempts"
        await conn.execute(
            "UPDATE app.jobs SET status = 'running', attempts = attempts + 1, started_at = now(), "
            "updated_at = now(), error = NULL WHERE id = %s", (msg.job_id,))
        attempt = job["attempts"] + 1

    # 2. Run the handler, 3. commit the outcome.
    try:
        async with pool.connection() as conn:
            result = await HANDLERS[msg.type](conn, job, job["params"] or {})
        async with pool.connection() as conn:
            await conn.execute(
                "UPDATE app.jobs SET status = 'succeeded', result = %s::jsonb, finished_at = now(), "
                "updated_at = now() WHERE id = %s", (json.dumps(result, default=str), msg.job_id))
        log.info("job succeeded", extra={"job_id": str(msg.job_id), "type": msg.type, "attempt": attempt})
        return "done", "succeeded"
    except Exception as exc:
        final = attempt >= max_attempts
        log.exception("job failed", extra={"job_id": str(msg.job_id), "attempt": attempt, "final": final})
        async with pool.connection() as conn:
            await conn.execute(
                "UPDATE app.jobs SET status = %s, error = %s, updated_at = now(), "
                "finished_at = CASE WHEN %s THEN now() END WHERE id = %s",
                ("failed" if final else "queued", f"{type(exc).__name__}: {exc}"[:1000], final, msg.job_id),
            )
        return ("done", "failed permanently") if final else ("retry", "will retry")


@dataclass
class Worker:
    settings: Settings
    pool: AsyncConnectionPool
    queue: str
    client: Any
    visibility_timeout: int = 120
    retry_backoff: int = 15
    stopping: asyncio.Event = field(default_factory=asyncio.Event)

    @property
    def url(self) -> str:
        return self.settings.queue_url(self.queue)

    def install_signal_handlers(self) -> None:
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            with contextlib.suppress(NotImplementedError):
                loop.add_signal_handler(sig, self.stop)

    def stop(self) -> None:
        log.info("shutdown requested", extra={"queue": self.queue})
        self.stopping.set()

    async def _heartbeat(self, receipt: str) -> None:
        while True:
            await asyncio.sleep(self.visibility_timeout / 2)
            await asyncio.to_thread(self.client.change_message_visibility, QueueUrl=self.url,
                                    ReceiptHandle=receipt, VisibilityTimeout=self.visibility_timeout)

    async def poll_once(self, wait_seconds: int | None = None) -> dict[str, int]:
        resp = await asyncio.to_thread(
            self.client.receive_message,
            QueueUrl=self.url,
            MaxNumberOfMessages=self.settings.worker_batch_size,
            WaitTimeSeconds=self.settings.worker_wait_seconds if wait_seconds is None else wait_seconds,
            VisibilityTimeout=self.visibility_timeout,
            MessageSystemAttributeNames=["ApproximateReceiveCount"],
        )
        stats = {"received": 0, "done": 0, "retry": 0, "reject": 0, "released": 0}
        messages = resp.get("Messages", [])
        for i, m in enumerate(messages):
            stats["received"] += 1
            if self.stopping.is_set():  # give unprocessed messages back immediately
                for rest in messages[i:]:
                    await asyncio.to_thread(self.client.change_message_visibility, QueueUrl=self.url,
                                            ReceiptHandle=rest["ReceiptHandle"], VisibilityTimeout=0)
                    stats["released"] += 1
                break
            hb = asyncio.create_task(self._heartbeat(m["ReceiptHandle"]))
            try:
                outcome, reason = await process_message(
                    self.pool, m["Body"], self.queue, self.settings.job_max_attempts)
            finally:
                hb.cancel()
                with contextlib.suppress(asyncio.CancelledError):
                    await hb
            stats[outcome] += 1
            if outcome == "done":
                await asyncio.to_thread(self.client.delete_message, QueueUrl=self.url,
                                        ReceiptHandle=m["ReceiptHandle"])
            else:
                # retry: back off; reject: visible now so it reaches the DLQ quickly
                timeout = self.retry_backoff if outcome == "retry" else 0
                await asyncio.to_thread(self.client.change_message_visibility, QueueUrl=self.url,
                                        ReceiptHandle=m["ReceiptHandle"], VisibilityTimeout=timeout)
            log.info("message processed", extra={"queue": self.queue, "outcome": outcome, "reason": reason,
                                                 "message_id": m["MessageId"]})
        return stats

    async def run(self) -> None:
        log.info("worker started", extra={"queue": self.queue})
        while not self.stopping.is_set():
            try:
                await self.poll_once()
            except Exception:
                log.exception("poll failed; backing off")
                await asyncio.sleep(5)
        log.info("worker stopped", extra={"queue": self.queue})
