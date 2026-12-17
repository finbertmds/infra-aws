"""Single entry point for every workload of the shared image.

  aiplatform api                     FastAPI + MCP on :8000      (ECS service "api")
  aiplatform worker [--queue NAME]   SQS consumer, default reports (service "worker")
  aiplatform catalog                 = worker --queue catalog    (service "catalog")
  aiplatform tracking                = worker --queue tracking   (service "tracking")
  aiplatform run-task NAME           scheduled / one-off task    (EventBridge Scheduler)
  aiplatform migrate                 versioned SQL + checkpointer (one-off before rollout)
  aiplatform bootstrap-db            create/rotate runtime DB role (one-off)
  aiplatform issue-token USER        mint a bearer token (operators; needs AUTH_SECRET)
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import sys

from .config import get_settings
from .logs import configure_logging

log = logging.getLogger("aiplatform")


def _settings(service: str):
    os.environ.setdefault("SERVICE_NAME", service)
    get_settings.cache_clear()
    settings = get_settings()
    configure_logging(settings.service_name, settings.environment, settings.log_level)
    return settings


async def _worker(queue: str) -> None:
    from .db import new_pool
    from .queue import sqs_client
    from .worker import Worker

    settings = _settings(queue if queue != "reports" else "worker")
    pool = await new_pool(settings)
    worker = Worker(settings, pool, queue, sqs_client(settings),
                    visibility_timeout=int(os.environ.get("QUEUE_VISIBILITY_TIMEOUT", "120")))
    worker.install_signal_handlers()
    try:
        await worker.run()
    finally:
        await pool.close()


async def _run_task(name: str) -> None:
    from .db import new_pool
    from .tasks import run_task

    settings = _settings("run-task")
    pool = await new_pool(settings)
    try:
        summary = await run_task(name, settings, pool)
        print(json.dumps({"task": name, "summary": summary}, default=str))
    finally:
        await pool.close()


async def _migrate() -> None:
    from .migrate import migrate

    await migrate(_settings("migrate"))


async def _bootstrap() -> None:
    from .migrate import bootstrap_db

    await bootstrap_db(_settings("bootstrap-db"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="aiplatform")
    sub = parser.add_subparsers(dest="cmd", required=True)
    api = sub.add_parser("api")
    api.add_argument("--host", default="0.0.0.0")
    api.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8000")))
    w = sub.add_parser("worker")
    w.add_argument("--queue", default="reports", choices=["reports", "catalog", "tracking"])
    sub.add_parser("catalog")
    sub.add_parser("tracking")
    rt = sub.add_parser("run-task")
    rt.add_argument("name")
    sub.add_parser("migrate")
    sub.add_parser("bootstrap-db")
    tok = sub.add_parser("issue-token")
    tok.add_argument("user")
    tok.add_argument("--ttl", type=int, default=None)
    args = parser.parse_args(argv)

    if args.cmd == "run-task":
        from .tasks import TASKS

        if args.name not in TASKS:
            parser.error(f"unknown task {args.name!r}; choose from {sorted(TASKS)}")
    try:
        if args.cmd == "api":
            import uvicorn

            _settings("api")
            uvicorn.run("aiplatform.api:asgi_app", factory=True, host=args.host, port=args.port,
                        proxy_headers=True, forwarded_allow_ips="*", timeout_graceful_shutdown=20,
                        log_config=None, access_log=False)
        elif args.cmd in ("worker", "catalog", "tracking"):
            asyncio.run(_worker(args.queue if args.cmd == "worker" else args.cmd))
        elif args.cmd == "run-task":
            asyncio.run(_run_task(args.name))
        elif args.cmd == "migrate":
            asyncio.run(_migrate())
        elif args.cmd == "bootstrap-db":
            asyncio.run(_bootstrap())
        elif args.cmd == "issue-token":
            from .auth import issue_token

            print(issue_token(args.user, args.ttl))
    except KeyboardInterrupt:
        return 130
    except Exception:
        log.exception("command failed", extra={"cmd": args.cmd})
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
