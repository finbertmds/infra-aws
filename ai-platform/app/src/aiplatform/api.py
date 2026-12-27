"""FastAPI service: REST + SSE chat + MCP (diagram box "api: REST, SSE, MCP").

Contract (identical locally behind nginx and on AWS behind CloudFront -> ALB):

  GET  /healthz                          ALB target health (no DB)
  GET  /api/healthz                      same, through CloudFront
  GET  /api/readyz                       DB check
  POST /api/auth/demo-token              only when DEMO_AUTH=true
  GET  /api/me
  GET  /api/commands                     slash commands for the chat input
  POST /api/chat                         SSE: thread, token*, confirm?, done | error
  POST /api/threads/{id}/resume          SSE, resumes the interrupt of that thread
  GET  /api/threads, /api/threads/{id}
  POST /api/jobs, GET /api/jobs, GET /api/jobs/{id}
  GET  /.well-known/oauth-protected-resource
  *    /mcp, /mcp/                       MCP Streamable HTTP (bearer auth)

SSE: a ``: ping`` comment every SSE_HEARTBEAT_SECONDS keeps CloudFront
(origin read timeout) and the ALB (idle timeout) from closing idle streams.
When the client disconnects Starlette cancels the response generator, which
cancels the graph task.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import uuid
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, StreamingResponse
from langgraph.checkpoint.postgres.aio import AsyncPostgresSaver
from langgraph.types import Command
from pydantic import BaseModel, Field

from . import commands, jobs
from .auth import AuthError, issue_token, require_user
from .config import Settings, get_settings
from .db import close_pool, get_pool, open_pool
from .graph import GraphDeps, build_graph, pending_interrupt
from .llm import build_chat_model
from .logs import configure_logging
from .mcp_server import BearerAuthASGI, build_mcp
from .queue import SqsPublisher

log = logging.getLogger(__name__)


class ChatRequest(BaseModel):
    message: str = Field(min_length=1, max_length=4000)
    thread_id: uuid.UUID | None = None


class ResumeRequest(BaseModel):
    approved: bool


class JobRequest(BaseModel):
    type: str
    params: dict[str, Any] = Field(default_factory=dict)
    idempotency_key: str | None = Field(default=None, max_length=128)


class DemoTokenRequest(BaseModel):
    user: str = Field(min_length=1, max_length=64, pattern=r"^[A-Za-z0-9_.@-]+$")


def _sse(event: str, data: dict[str, Any]) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False, default=str)}\n\n"


async def sse_with_heartbeat(events: AsyncIterator[tuple[str, dict]], heartbeat: float) -> AsyncIterator[str]:
    queue: asyncio.Queue[str | None] = asyncio.Queue()

    async def produce() -> None:
        try:
            async for event, data in events:
                await queue.put(_sse(event, data))
        except Exception as exc:
            log.exception("stream failed")
            await queue.put(_sse("error", {"message": f"{type(exc).__name__}: {exc}"[:300]}))
        finally:
            await queue.put(None)

    task = asyncio.create_task(produce())
    try:
        while True:
            try:
                item = await asyncio.wait_for(queue.get(), timeout=heartbeat)
            except TimeoutError:
                yield ": ping\n\n"
                continue
            if item is None:
                break
            yield item
    finally:  # normal end or client disconnect (generator closed/cancelled)
        if not task.done():
            task.cancel()
            log.info("client disconnected; graph run cancelled")
        with contextlib.suppress(asyncio.CancelledError, Exception):
            await task


SSE_HEADERS = {"Cache-Control": "no-store", "X-Accel-Buffering": "no", "Connection": "keep-alive"}


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or get_settings()
    configure_logging(settings.service_name, settings.environment, settings.log_level)
    mcp = build_mcp()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        pool = await open_pool(settings)
        publisher = SqsPublisher(settings) if settings.queue_url_reports else None
        app.state.publisher = publisher
        app.state.graph = build_graph(
            GraphDeps(pool=pool, publisher=publisher, model=build_chat_model(settings)),
            AsyncPostgresSaver(pool),  # tables created by `aiplatform migrate`
        )
        relay = asyncio.create_task(_relay_loop(publisher)) if publisher else None
        async with mcp.session_manager.run():
            log.info("api started", extra={"llm": settings.llm_provider, "db": settings.redacted_db_url()})
            yield
        if relay:
            relay.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await relay
        await close_pool()

    app = FastAPI(title="ai-platform", lifespan=lifespan, docs_url="/api/docs", openapi_url="/api/openapi.json")
    if settings.otel_enabled:
        from .telemetry import setup_tracing

        setup_tracing(app, f"ai-platform-{settings.service_name}")

    @app.middleware("http")
    async def no_store(request: Request, call_next):
        response = await call_next(request)
        if request.url.path.startswith(("/api", "/.well-known")):
            response.headers.setdefault("Cache-Control", "no-store")
        return response

    # ----- health -----
    @app.get("/healthz")
    @app.get("/api/healthz")
    async def healthz() -> dict[str, str]:
        return {"status": "ok", "service": settings.service_name}

    @app.get("/api/readyz")
    async def readyz() -> dict[str, str]:
        async with get_pool().connection() as conn:
            await conn.execute("SELECT 1")
        return {"status": "ready"}

    # ----- auth -----
    @app.post("/api/auth/demo-token")
    async def demo_token(body: DemoTokenRequest) -> dict[str, str]:
        if not settings.demo_auth:
            raise HTTPException(404, "demo auth disabled")
        try:
            return {"token": issue_token(body.user), "user": body.user}
        except AuthError as exc:
            raise HTTPException(400, str(exc)) from exc

    @app.get("/api/me")
    async def me(user: str = Depends(require_user)) -> dict[str, str]:
        return {"user": user}

    @app.get("/api/commands")
    async def list_commands(user: str = Depends(require_user)) -> list[dict[str, str]]:
        return [{"name": c.name, "description": c.description, "args_hint": c.args_hint}
                for c in commands.available()]

    @app.get("/.well-known/oauth-protected-resource")
    async def protected_resource() -> dict[str, Any]:
        base = settings.public_base_url.rstrip("/")
        return {"resource": f"{base}/mcp", "bearer_methods_supported": ["header"], "authorization_servers": []}

    # ----- threads / chat -----
    async def _owned_thread(thread_id: uuid.UUID, user: str) -> None:
        async with get_pool().connection() as conn:
            row = await (await conn.execute("SELECT owner FROM app.threads WHERE id = %s", (thread_id,))).fetchone()
        if row is None or row["owner"] != user:
            raise HTTPException(404, "thread not found")  # same answer for "not yours"

    def _config(thread_id: uuid.UUID, user: str) -> dict[str, Any]:
        return {"configurable": {"thread_id": str(thread_id), "user_id": user}}

    async def _run(app_graph, graph_input, thread_id: uuid.UUID, user: str):
        yield "thread", {"thread_id": str(thread_id)}
        async for mode, chunk in app_graph.astream(graph_input, _config(thread_id, user),
                                                   stream_mode=["custom", "updates"]):
            if mode == "custom" and "token" in chunk:
                yield "token", {"text": chunk["token"]}
            elif mode == "updates" and "__interrupt__" in chunk:
                intr = chunk["__interrupt__"][0]
                yield "confirm", {"thread_id": str(thread_id), "interrupt": intr.value}
        yield "done", {"thread_id": str(thread_id)}

    @app.post("/api/chat")
    async def chat(body: ChatRequest, request: Request, user: str = Depends(require_user)):
        graph = request.app.state.graph
        if body.thread_id:
            await _owned_thread(body.thread_id, user)
            snapshot = await graph.aget_state(_config(body.thread_id, user))
            if pending_interrupt(snapshot):
                raise HTTPException(409, "thread is waiting for confirmation; call /resume first")
            thread_id = body.thread_id
        else:
            thread_id = uuid.uuid4()
            async with get_pool().connection() as conn:
                await conn.execute("INSERT INTO app.threads (id, owner, title) VALUES (%s, %s, %s)",
                                   (thread_id, user, body.message[:80]))
        graph_input = {"messages": [{"role": "user", "content": body.message}]}
        return StreamingResponse(
            sse_with_heartbeat(_run(graph, graph_input, thread_id, user), settings.sse_heartbeat_seconds),
            media_type="text/event-stream", headers=SSE_HEADERS)

    @app.post("/api/threads/{thread_id}/resume")
    async def resume(thread_id: uuid.UUID, body: ResumeRequest, request: Request,
                     user: str = Depends(require_user)):
        await _owned_thread(thread_id, user)
        graph = request.app.state.graph
        if not pending_interrupt(await graph.aget_state(_config(thread_id, user))):
            raise HTTPException(409, "nothing to confirm on this thread")
        return StreamingResponse(
            sse_with_heartbeat(_run(graph, Command(resume={"approved": body.approved}), thread_id, user),
                               settings.sse_heartbeat_seconds),
            media_type="text/event-stream", headers=SSE_HEADERS)

    @app.get("/api/threads")
    async def list_threads(user: str = Depends(require_user)) -> list[dict[str, Any]]:
        async with get_pool().connection() as conn:
            rows = await (await conn.execute(
                "SELECT id, title, created_at FROM app.threads WHERE owner = %s ORDER BY created_at DESC LIMIT 50",
                (user,))).fetchall()
        return [{"id": str(r["id"]), "title": r["title"], "created_at": r["created_at"].isoformat()} for r in rows]

    @app.get("/api/threads/{thread_id}")
    async def get_thread(thread_id: uuid.UUID, request: Request, user: str = Depends(require_user)):
        await _owned_thread(thread_id, user)
        snapshot = await request.app.state.graph.aget_state(_config(thread_id, user))
        return {"thread_id": str(thread_id), "messages": (snapshot.values or {}).get("messages", []),
                "pending": pending_interrupt(snapshot)}

    # ----- jobs -----
    @app.post("/api/jobs", status_code=202)
    async def create_job(body: JobRequest, request: Request, user: str = Depends(require_user)):
        try:
            return await jobs.create_job(get_pool(), request.app.state.publisher, user, body.type, body.params,
                                         idempotency_key=body.idempotency_key)
        except jobs.JobError as exc:
            raise HTTPException(422, exc.args[0]) from exc

    @app.get("/api/jobs")
    async def list_jobs(limit: int = 20, user: str = Depends(require_user)):
        return await jobs.list_jobs(get_pool(), user, limit)

    @app.get("/api/jobs/{job_id}")
    async def get_job(job_id: str, user: str = Depends(require_user)):
        job = await jobs.get_job(get_pool(), user, job_id)
        if job is None:
            raise HTTPException(404, "job not found")
        return job

    @app.exception_handler(Exception)
    async def unhandled(request: Request, exc: Exception):
        log.exception("unhandled error", extra={"path": request.url.path})
        return JSONResponse({"detail": "internal error"}, status_code=500)

    app.state.mcp_asgi = BearerAuthASGI(mcp.streamable_http_app())
    return app


async def _relay_loop(publisher, interval: float = 30.0) -> None:
    """Background safety net: republish outbox rows left by failed sends."""
    while True:
        await asyncio.sleep(interval)
        try:
            stats = await jobs.publish_pending(get_pool(), publisher, limit=50)
            if stats["scanned"]:
                log.info("outbox relay", extra=stats)
        except Exception:
            log.exception("outbox relay failed")


class Dispatcher:
    """Send /mcp and /mcp/* to the MCP app (path rewritten to /), the rest to FastAPI."""

    def __init__(self, api: FastAPI) -> None:
        self.api = api

    async def __call__(self, scope, receive, send) -> None:
        if scope["type"] == "http" and (scope["path"] == "/mcp" or scope["path"].startswith("/mcp/")):
            scope = dict(scope, path="/", raw_path=b"/")
            await self.api.state.mcp_asgi(scope, receive, send)
            return
        await self.api(scope, receive, send)


def asgi_app() -> Dispatcher:
    return Dispatcher(create_app())
