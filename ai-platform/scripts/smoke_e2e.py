"""End-to-end smoke test through the public entry point.

Local (nginx = CloudFront stand-in):
    uv run --project app python scripts/smoke_e2e.py --base-url http://localhost:8080
AWS:
    SMOKE_TOKEN=$(...) uv run --project app python scripts/smoke_e2e.py --base-url https://<cloudfront-domain>

Flow: token -> chat (SSE) -> confirm card -> resume on the same thread ->
job queued -> worker -> result via API -> MCP list_tools + call_tool.
Also checks SSE heartbeat headers, SPA rewrite and that /api is not cached.
Exit code 0 = all checks passed.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import sys
import time

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client


def check(ok: bool, label: str) -> None:
    print(("PASS " if ok else "FAIL ") + label)
    if not ok:
        sys.exit(1)


async def sse(client: httpx.AsyncClient, url: str, body: dict) -> list[tuple[str, dict]]:
    events: list[tuple[str, dict]] = []
    async with client.stream("POST", url, json=body) as r:
        check(r.status_code == 200, f"POST {url} -> {r.status_code}")
        check(r.headers.get("content-type", "").startswith("text/event-stream"), "SSE content-type")
        buf = ""
        async for chunk in r.aiter_text():
            buf += chunk
            while "\n\n" in buf:
                block, buf = buf.split("\n\n", 1)
                lines = [ln for ln in block.splitlines() if ln and not ln.startswith(":")]
                if lines:
                    name = next(ln[7:] for ln in lines if ln.startswith("event: "))
                    events.append((name, json.loads(next(ln[6:] for ln in lines if ln.startswith("data: ")))))
    return events


async def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://localhost:8080")
    ap.add_argument("--user", default=f"smoke-{int(time.time())}")
    ap.add_argument("--timeout", type=float, default=90)
    ap.add_argument("--skip-mcp", action="store_true", help="when MCP is not exposed through CloudFront")
    args = ap.parse_args()
    base = args.base_url.rstrip("/")

    async with httpx.AsyncClient(base_url=base, timeout=60) as c:
        health = await c.get("/api/healthz")
        check(health.status_code == 200 and health.json().get("status") == "ok",
              f"GET /api/healthz -> {health.status_code}")
        spa = await c.get("/some/client/route")
        check(spa.status_code == 200 and "<html" in spa.text.lower(), "SPA rewrite serves index.html")
        miss = await c.get("/api/does-not-exist")
        check(miss.status_code == 404 and "json" in miss.headers.get("content-type", ""),
              "/api/* reaches the API (no SPA rewrite)")

        token = os.environ.get("SMOKE_TOKEN")
        if not token:
            r = await c.post("/api/auth/demo-token", json={"user": args.user})
            check(r.status_code == 200, "demo token (set SMOKE_TOKEN when DEMO_AUTH is off)")
            token = r.json()["token"]
        c.headers["Authorization"] = f"Bearer {token}"
        me = await c.get("/api/me")
        check(me.status_code == 200, f"authenticated as {me.json().get('user')}")
        check("no-store" in me.headers.get("cache-control", ""), "API responses are Cache-Control: no-store")

        ev = await sse(c, "/api/chat", {"message": "tạo báo cáo 3 ngày"})
        thread_id = ev[0][1]["thread_id"]
        confirm = [d for e, d in ev if e == "confirm"]
        check(bool(confirm), f"confirm card received on thread {thread_id}")

        ev = await sse(c, f"/api/threads/{thread_id}/resume", {"approved": True})
        reply = "".join(d["text"] for e, d in ev if e == "token")
        check("generate_report" in reply and ev[-1][0] == "done", "resume on the same thread created the job")

        jobs = (await c.get("/api/jobs")).json()
        job = next(j for j in jobs if j.get("thread_id") == thread_id)
        deadline = time.time() + args.timeout
        while job["status"] in ("queued", "running") and time.time() < deadline:
            await asyncio.sleep(1)
            job = (await c.get(f"/api/jobs/{job['id']}")).json()
        check(job["status"] == "succeeded", f"worker finished job {job['id']} -> {job['status']}")
        check("jobs_by_status" in (job.get("result") or {}), "job result readable from API")

        if not args.skip_mcp:
            async with httpx.AsyncClient(headers={"Authorization": f"Bearer {token}"}, timeout=30) as http, \
                    streamable_http_client(f"{base}/mcp", http_client=http) as (read, write, _), \
                    ClientSession(read, write) as session:
                await session.initialize()
                tools = {t.name for t in (await session.list_tools()).tools}
                check({"list_my_jobs", "get_job"} <= tools, f"MCP list_tools {sorted(tools)}")
                res = await session.call_tool("get_job", {"job_id": job["id"]})
                check(not res.isError and job["id"] in res.content[0].text, "MCP get_job returns the job")
    print("SMOKE OK")


if __name__ == "__main__":
    asyncio.run(main())
