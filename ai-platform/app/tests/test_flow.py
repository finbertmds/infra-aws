"""End-to-end flows against real PostgreSQL + mocked SQS, in-process ASGI."""

from __future__ import annotations

import asyncio
import json
from contextlib import asynccontextmanager

import httpx
import pytest

from aiplatform import cli, jobs
from aiplatform.api import Dispatcher, create_app
from aiplatform.db import get_pool
from aiplatform.handlers import HANDLERS
from aiplatform.queue import SqsPublisher
from aiplatform.worker import Worker, process_message

pytestmark = pytest.mark.db


@asynccontextmanager
async def api_client(settings):
    app = create_app(settings)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=Dispatcher(app))
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            yield client


async def token(client, user):
    r = await client.post("/api/auth/demo-token", json={"user": user})
    r.raise_for_status()
    return {"Authorization": f"Bearer {r.json()['token']}"}


def parse_sse(text: str) -> list[tuple[str, dict]]:
    events = []
    for block in text.split("\n\n"):
        lines = [ln for ln in block.splitlines() if ln and not ln.startswith(":")]
        if not lines:
            continue
        name = next(ln[7:] for ln in lines if ln.startswith("event: "))
        data = json.loads(next(ln[6:] for ln in lines if ln.startswith("data: ")))
        events.append((name, data))
    return events


async def sse_post(client, url, body, headers):
    async with client.stream("POST", url, json=body, headers=headers) as r:
        assert r.status_code == 200, await r.aread()
        assert r.headers["content-type"].startswith("text/event-stream")
        return parse_sse((await r.aread()).decode())


def worker_for(settings, sqs, queue="reports"):
    return Worker(settings, get_pool(), queue, sqs, visibility_timeout=30, retry_backoff=0)


async def test_chat_confirm_job_worker_result(settings, sqs):
    async with api_client(settings) as c:
        alice, bob = await token(c, "alice"), await token(c, "bob")
        assert (await c.get("/api/jobs")).status_code == 401

        events = await sse_post(c, "/api/chat", {"message": "xin chào"}, alice)
        names = [e for e, _ in events]
        assert names[0] == "thread" and "token" in names and names[-1] == "done"
        assert "xin chào" in "".join(d["text"] for e, d in events if e == "token")

        events = await sse_post(c, "/api/chat", {"message": "tạo báo cáo 3 ngày"}, alice)
        thread_id = events[0][1]["thread_id"]
        confirm = [d for e, d in events if e == "confirm"]
        assert confirm and confirm[0]["interrupt"]["job_type"] == "generate_report"
        assert confirm[0]["interrupt"]["params"] == {"period_days": 3}

        # pending confirmation blocks new messages on the thread
        r = await c.post("/api/chat", json={"message": "hi", "thread_id": thread_id}, headers=alice)
        assert r.status_code == 409
        # another user cannot see or resume alice's thread
        assert (await c.get(f"/api/threads/{thread_id}", headers=bob)).status_code == 404
        r = await c.post(f"/api/threads/{thread_id}/resume", json={"approved": True}, headers=bob)
        assert r.status_code == 404

        events = await sse_post(c, f"/api/threads/{thread_id}/resume", {"approved": True}, alice)
        reply = "".join(d["text"] for e, d in events if e == "token")
        assert "Đã tạo job generate_report" in reply and events[-1][0] == "done"
        # resuming twice is rejected (no pending interrupt)
        r = await c.post(f"/api/threads/{thread_id}/resume", json={"approved": True}, headers=alice)
        assert r.status_code == 409

        listed = (await c.get("/api/jobs", headers=alice)).json()
        job = next(j for j in listed if j["thread_id"] == thread_id)
        assert job["status"] == "queued"
        assert (await c.get(f"/api/jobs/{job['id']}", headers=bob)).status_code == 404

        stats = await worker_for(settings, sqs).poll_once(wait_seconds=0)
        assert stats["done"] >= 1
        done = (await c.get(f"/api/jobs/{job['id']}", headers=alice)).json()
        assert done["status"] == "succeeded" and done["result"]["period_days"] == 3
        assert done["result"]["jobs_by_status"]

        # read tool answers from the same data
        events = await sse_post(c, "/api/chat", {"message": "trạng thái job?", "thread_id": thread_id}, alice)
        assert "generate_report" in "".join(d["text"] for e, d in events if e == "token")


async def test_reject_confirmation_creates_no_job(settings, sqs):
    async with api_client(settings) as c:
        h = await token(c, "dave")
        events = await sse_post(c, "/api/chat", {"message": "đồng bộ catalog"}, h)
        thread_id = events[0][1]["thread_id"]
        events = await sse_post(c, f"/api/threads/{thread_id}/resume", {"approved": False}, h)
        assert "hủy" in "".join(d["text"] for e, d in events if e == "token")
        assert (await c.get("/api/jobs", headers=h)).json() == []


async def test_thread_survives_restart(settings, sqs):
    async with api_client(settings) as c:
        h = await token(c, "erin")
        events = await sse_post(c, "/api/chat", {"message": "ingest tracking"}, h)
        thread_id = events[0][1]["thread_id"]
    # new app instance, new pool: state comes from the Postgres checkpointer
    async with api_client(settings) as c:
        h = await token(c, "erin")
        state = (await c.get(f"/api/threads/{thread_id}", headers=h)).json()
        assert state["pending"]["value"]["job_type"] == "tracking_ingest"
        assert state["messages"][0]["content"] == "ingest tracking"
        events = await sse_post(c, f"/api/threads/{thread_id}/resume", {"approved": True}, h)
        assert "Đã tạo job tracking_ingest" in "".join(d["text"] for e, d in events if e == "token")
        stats = await worker_for(settings, sqs, "tracking").poll_once(wait_seconds=0)
        assert stats["done"] == 1


async def test_redelivery_is_idempotent(settings, sqs):
    async with api_client(settings) as c:
        h = await token(c, "frank")
        job = (await c.post("/api/jobs", json={"type": "catalog_sync"}, headers=h)).json()
        assert job["enqueued"] is True
        body = json.dumps({"v": 1, "job_id": job["id"], "type": "catalog_sync"})
        assert await process_message(get_pool(), body, "catalog", 3) == ("done", "succeeded")
        # same message again (SQS at-least-once): acknowledged, handler not rerun
        assert await process_message(get_pool(), body, "catalog", 3) == ("done", "already succeeded")
        async with get_pool().connection() as conn:
            row = await (await conn.execute("SELECT attempts FROM app.jobs WHERE id = %s", (job["id"],))).fetchone()
        assert row["attempts"] == 1
        # drain the real message too: also a duplicate now
        stats = await worker_for(settings, sqs, "catalog").poll_once(wait_seconds=0)
        assert stats["done"] == 1


async def test_invalid_payload_and_wrong_queue_rejected(settings, sqs):
    async with api_client(settings):
        assert (await process_message(get_pool(), "not json", "reports", 3))[0] == "reject"
        body = json.dumps({"v": 1, "job_id": "00000000-0000-0000-0000-000000000000", "type": "catalog_sync"})
        assert await process_message(get_pool(), body, "reports", 3) == ("reject", "wrong queue")


async def test_idempotency_key(settings, sqs):
    async with api_client(settings) as c:
        h = await token(c, "gina")
        body = {"type": "generate_report", "params": {"period_days": 1}, "idempotency_key": "k-1"}
        a = (await c.post("/api/jobs", json=body, headers=h)).json()
        b = (await c.post("/api/jobs", json=body, headers=h)).json()
        assert a["id"] == b["id"] and b["deduplicated"] is True
        r = await c.post("/api/jobs", json={"type": "nope"}, headers=h)
        assert r.status_code == 422


class FailingPublisher:
    async def send(self, queue, body, dedup_id=None):
        raise ConnectionError("SQS unavailable")


async def test_enqueue_failure_recovered_by_relay(settings, sqs):
    async with api_client(settings):
        pool = get_pool()
        job = await jobs.create_job(pool, FailingPublisher(), "henry", "generate_report", {})
        assert job["enqueued"] is False and job["status"] == "queued"
        async with pool.connection() as conn:
            ob = await (await conn.execute(
                "SELECT attempts, last_error, published_at FROM app.outbox WHERE job_id = %s",
                (job["id"],))).fetchone()
        assert ob["published_at"] is None and ob["attempts"] == 1 and "SQS unavailable" in ob["last_error"]

        # the scheduled relay-outbox command publishes it; the worker then finishes the job
        assert await asyncio.to_thread(cli.main, ["run-task", "relay-outbox"]) == 0
        await worker_for(settings, sqs).poll_once(wait_seconds=0)
        assert (await jobs.get_job(pool, "henry", job["id"]))["status"] == "succeeded"


async def test_reconcile_stuck_jobs_task(settings, sqs):
    async with api_client(settings):
        pool = get_pool()
        stuck = await jobs.create_job(pool, None, "ivy", "generate_report", {})
        dead = await jobs.create_job(pool, None, "ivy", "generate_report", {})
        async with pool.connection() as conn:
            await conn.execute("UPDATE app.outbox SET published_at = now() WHERE job_id IN (%s, %s)",
                               (stuck["id"], dead["id"]))
            await conn.execute("UPDATE app.jobs SET status = 'running', attempts = 1, "
                               "updated_at = now() - interval '1 hour' WHERE id = %s", (stuck["id"],))
            await conn.execute("UPDATE app.jobs SET status = 'running', attempts = 3, "
                               "updated_at = now() - interval '1 hour' WHERE id = %s", (dead["id"],))

        # same command EventBridge Scheduler runs
        assert await asyncio.to_thread(cli.main, ["run-task", "reconcile-stuck-jobs"]) == 0

        assert (await jobs.get_job(pool, "ivy", dead["id"]))["status"] == "failed"
        assert (await jobs.get_job(pool, "ivy", stuck["id"]))["status"] == "queued"
        await worker_for(settings, sqs).poll_once(wait_seconds=0)
        assert (await jobs.get_job(pool, "ivy", stuck["id"]))["status"] == "succeeded"
        async with pool.connection() as conn:
            run = await (await conn.execute(
                "SELECT ok, summary FROM app.task_runs WHERE task = 'reconcile-stuck-jobs' "
                "ORDER BY id DESC LIMIT 1")).fetchone()
        assert run["ok"] is True and run["summary"]["requeued"] == 1 and run["summary"]["failed"] == 1


def test_unknown_task_exits_nonzero():
    with pytest.raises(SystemExit):
        cli.main(["run-task", "does-not-exist"])


async def test_handler_failure_retries_then_fails(settings, sqs, monkeypatch):
    from aiplatform import handlers, worker

    async def boom(conn, job, params):
        raise RuntimeError("boom")

    monkeypatch.setitem(worker.HANDLERS, "generate_report", boom)
    assert handlers.HANDLERS["generate_report"] is boom
    async with api_client(settings):
        pool = get_pool()
        job = await jobs.create_job(pool, None, "jack", "generate_report", {})
        body = json.dumps({"v": 1, "job_id": job["id"], "type": "generate_report"})
        assert await process_message(pool, body, "reports", 2) == ("retry", "will retry")
        assert (await jobs.get_job(pool, "jack", job["id"]))["status"] == "queued"
        assert await process_message(pool, body, "reports", 2) == ("done", "failed permanently")
        failed = await jobs.get_job(pool, "jack", job["id"])
        assert failed["status"] == "failed" and "boom" in failed["error"]


async def test_publisher_uses_configured_queue(settings, sqs):
    pub = SqsPublisher(settings, client=sqs)
    msg_id = await pub.send("catalog", {"hello": "world"})
    assert msg_id
    sqs.purge_queue(QueueUrl=settings.queue_url_catalog)


async def test_disabled_consumer_rejects_job_type(settings, sqs, monkeypatch):
    from aiplatform.config import get_settings

    monkeypatch.setattr(get_settings(), "queue_url_tracking", None)
    async with api_client(settings) as c:
        h = await token(c, "kate")
        r = await c.post("/api/jobs", json={"type": "tracking_ingest"}, headers=h)
        assert r.status_code == 422 and "not enabled" in r.json()["detail"]


async def ask(client, headers, message):
    events = await sse_post(client, "/api/chat", {"message": message}, headers)
    assert not [e for e, _ in events if e in ("confirm", "error")]
    return "".join(d["text"] for e, d in events if e == "token")


async def test_lookup_products_and_shipments(settings, sqs):
    async with api_client(settings) as c:
        h = await token(c, "lookup-user")
        async with get_pool().connection() as conn:
            await conn.execute("DELETE FROM app.catalog_items")
            await conn.execute("DELETE FROM app.tracking_events")
        assert "Chưa có dữ liệu sản phẩm" in await ask(c, h, "sản phẩm nào hết hàng?")
        assert "Chưa có dữ liệu vận đơn" in await ask(c, h, "danh sách vận đơn")

        async with get_pool().connection() as conn:
            await HANDLERS["catalog_sync"](conn, {}, {})
            await HANDLERS["tracking_ingest"](conn, {}, {})

        reply = await ask(c, h, "sản phẩm nào hết hàng?")
        assert "CAP-NAVY" in reply and "MUG-LOGO" not in reply and "Tổng 4 sản phẩm, 1 hết hàng" in reply
        reply = await ask(c, h, "mug-logo còn hàng không?")
        assert "MUG-LOGO | Logo mug | giá 12.50 | tồn kho 120" in reply and "CAP-NAVY" not in reply
        # a named product is shown even when it does not match the stock filter
        assert "TSHIRT-BLK-M" in await ask(c, h, "TSHIRT-BLK-M hết hàng chưa?")
        reply = await ask(c, h, "danh sách sản phẩm")
        assert all(sku in reply for sku in ("CAP-NAVY", "MUG-LOGO", "TSHIRT-BLK-M", "TSHIRT-WHT-L"))

        reply = await ask(c, h, "đơn shp-1001 và SHP-9999 ở đâu?")
        assert "SHP-1001, hiện tại: delivered" in reply and "2026-12-03 01:10 tại Melbourne" in reply
        assert "Không tìm thấy vận đơn SHP-9999" in reply and "SHP-1002" not in reply
        reply = await ask(c, h, "trạng thái vận đơn")
        assert "SHP-1001: delivered" in reply and "SHP-1002: in_transit" in reply


async def test_lookup_reports_only_shows_own_results(settings, sqs):
    async with api_client(settings) as c:
        owner, other = await token(c, "report-owner"), await token(c, "report-other")
        assert "chưa có báo cáo nào" in await ask(c, owner, "xem báo cáo")
        r = await c.post("/api/jobs", json={"type": "generate_report", "params": {"period_days": 5}}, headers=owner)
        r.raise_for_status()
        job_id = r.json()["id"]
        assert "trạng thái queued" in await ask(c, owner, "xem báo cáo")

        for _ in range(5):  # other tests may leave messages on the shared queue
            await worker_for(settings, sqs).poll_once(wait_seconds=0)
            if (await c.get(f"/api/jobs/{job_id}", headers=owner)).json()["status"] == "succeeded":
                break
        for question in ("kết quả báo cáo", f"xem báo cáo {job_id[:8]}", f"xem báo cáo {job_id}"):
            reply = await ask(c, owner, question)
            assert f"Báo cáo {job_id[:8]}" in reply and "5 ngày" in reply and "SKU" in reply
        assert "Không tìm thấy báo cáo 00000000" in await ask(c, owner, "xem báo cáo 00000000")
        assert "Không tìm thấy" in await ask(c, other, f"xem báo cáo {job_id}")
        assert "chưa có báo cáo nào" in await ask(c, other, "xem báo cáo")


async def test_slash_commands(settings, sqs, monkeypatch):
    async with api_client(settings) as c:
        assert (await c.get("/api/commands")).status_code == 401
        h = await token(c, "slash-user")
        async with get_pool().connection() as conn:
            await HANDLERS["catalog_sync"](conn, {}, {})
            await HANDLERS["tracking_ingest"](conn, {}, {})

        reply = await ask(c, h, "/san-pham mug")
        assert "MUG-LOGO" in reply and "CAP-NAVY" not in reply
        reply = await ask(c, h, "/san-pham hết hàng")
        assert "CAP-NAVY" in reply and "MUG-LOGO" not in reply
        assert "SHP-1001, hiện tại: delivered" in await ask(c, h, "/van-don SHP-1001")
        assert "chưa có báo cáo nào" in await ask(c, h, "/bao-cao")
        assert "Cách dùng: /tao-bao-cao" in await ask(c, h, "/tao-bao-cao 500")
        assert "/dong-bo-van-don" in await ask(c, h, "/tro-giup")
        assert (await c.get("/api/jobs", headers=h)).json() == []

        events = await sse_post(c, "/api/chat", {"message": "/tao-bao-cao 3"}, h)
        interrupt = next(d["interrupt"] for e, d in events if e == "confirm")
        assert interrupt["job_type"] == "generate_report" and interrupt["params"] == {"period_days": 3}
        await sse_post(c, f"/api/threads/{events[0][1]['thread_id']}/resume", {"approved": True}, h)
        created = (await c.get("/api/jobs", headers=h)).json()
        assert [(j["type"], j["params"]) for j in created] == [("generate_report", {"period_days": 3})]

        names = [x["name"] for x in (await c.get("/api/commands", headers=h)).json()]
        assert "san-pham" in names and "dong-bo-van-don" in names
        from aiplatform.config import get_settings

        monkeypatch.setattr(get_settings(), "queue_url_tracking", None)
        names = [x["name"] for x in (await c.get("/api/commands", headers=h)).json()]
        assert "dong-bo-van-don" not in names and "van-don" in names
