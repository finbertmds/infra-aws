"""Failure-mode checks against the local Compose stack (needs `docker compose up -d`).

    uv run --project app python scripts/local_resilience.py

1. API restart: a thread waiting for confirmation is still pending afterwards
   and can be resumed (PostgreSQL checkpointer).
2. Enqueue failure: with ElasticMQ stopped the job is stored with a pending
   outbox row; after SQS is back, `run-task relay-outbox` publishes it and the
   worker finishes it.
3. Redelivery: a duplicate SQS message for a finished job is acknowledged
   without re-running the handler (attempts stays 1).
4. Scheduled command: `run-task reconcile-stuck-jobs` exits 0 and is audited.
"""

from __future__ import annotations

import json
import subprocess
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
BASE = "http://localhost:8080"


def sh(*args: str, check: bool = True) -> str:
    out = subprocess.run(["docker", "compose", *args], cwd=ROOT, capture_output=True, text=True)
    if check and out.returncode != 0:
        raise SystemExit(f"docker compose {' '.join(args)} failed:\n{out.stdout}\n{out.stderr}")
    return out.stdout


def psql(query: str) -> str:
    return sh("exec", "-T", "postgres", "psql", "-U", "postgres", "-d", "aiplatform", "-tAc", query).strip()


def ok(cond: bool, label: str) -> None:
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        sys.exit(1)


def wait_http(url: str, timeout: float = 60) -> None:
    end = time.time() + timeout
    while time.time() < end:
        try:
            if httpx.get(url, timeout=2).status_code == 200:
                return
        except httpx.HTTPError:
            pass
        time.sleep(1)
    raise SystemExit(f"{url} not healthy")


def sse_events(client: httpx.Client, url: str, body: dict) -> list[tuple[str, dict]]:
    text = client.post(url, json=body).text
    events = []
    for block in text.split("\n\n"):
        lines = [ln for ln in block.splitlines() if ln and not ln.startswith(":")]
        if lines:
            events.append((lines[0][7:], json.loads(lines[1][6:])))
    return events


def wait_job(client: httpx.Client, job_id: str, timeout: float = 60) -> dict:
    end = time.time() + timeout
    job = client.get(f"/api/jobs/{job_id}").json()
    while job["status"] in ("queued", "running") and time.time() < end:
        time.sleep(1)
        job = client.get(f"/api/jobs/{job_id}").json()
    return job


def main() -> None:
    c = httpx.Client(base_url=BASE, timeout=60)
    tok = c.post("/api/auth/demo-token", json={"user": f"resil-{int(time.time())}"}).json()["token"]
    c.headers["Authorization"] = f"Bearer {tok}"

    # 1. restart persistence
    ev = sse_events(c, "/api/chat", {"message": "đồng bộ catalog"})
    thread = ev[0][1]["thread_id"]
    ok(any(e == "confirm" for e, _ in ev), "confirm pending before restart")
    sh("restart", "api")
    wait_http(f"{BASE}/api/healthz")
    state = c.get(f"/api/threads/{thread}").json()
    ok(state["pending"] and state["pending"]["value"]["job_type"] == "catalog_sync",
       "pending confirmation survived API restart")
    ev = sse_events(c, f"/api/threads/{thread}/resume", {"approved": True})
    ok(ev[-1][0] == "done", "resume after restart")

    # 2. enqueue failure + relay
    sh("stop", "elasticmq")
    job = c.post("/api/jobs", json={"type": "generate_report", "params": {"period_days": 1}}).json()
    ok(job["status"] == "queued" and job["enqueued"] is False, "job stored while SQS is down (enqueued=false)")
    pending = psql(f"SELECT count(*) FROM app.outbox WHERE job_id = '{job['id']}' AND published_at IS NULL")
    ok(pending == "1", "outbox row pending")
    sh("start", "elasticmq")
    time.sleep(3)
    sh("run", "--rm", "run-task", "relay-outbox")
    done = wait_job(c, job["id"])
    ok(done["status"] == "succeeded", f"relay-outbox + worker recovered the job ({done['status']})")

    # 3. duplicate delivery
    body = json.dumps({"v": 1, "job_id": job["id"], "type": "generate_report"})
    sh("exec", "-T", "api", "python", "-c",
       "import boto3,os,sys; boto3.client('sqs', endpoint_url=os.environ['SQS_ENDPOINT_URL'], "
       "region_name='ap-southeast-2').send_message(QueueUrl=os.environ['QUEUE_URL_REPORTS'], MessageBody=sys.argv[1])",
       body)
    time.sleep(4)
    attempts = psql(f"SELECT attempts FROM app.jobs WHERE id = '{job['id']}'")
    logs = sh("logs", "--since", "30s", "worker")
    ok(attempts == "1" and "duplicate delivery ignored" in logs, "duplicate message acknowledged, handler not rerun")

    # 4. scheduled command
    out = sh("run", "--rm", "run-task", "reconcile-stuck-jobs")
    ok('"task": "reconcile-stuck-jobs"' in out, "reconcile-stuck-jobs exit 0")
    ok(psql("SELECT ok FROM app.task_runs WHERE task = 'reconcile-stuck-jobs' ORDER BY id DESC LIMIT 1") == "t",
       "task run audited in app.task_runs")
    print("RESILIENCE OK")


if __name__ == "__main__":
    main()
