"""MCP server (Streamable HTTP) mounted in the API service at ``/mcp``.

Pattern from aws-samples/sample-agentic-platform (FastMCP + tools as thin
wrappers over shared logic). Adjusted for running behind an ALB with several
API tasks: ``stateless_http=True`` + ``json_response=True`` so any task can
serve any request (no sticky sessions), and bearer-token auth in front of the
transport. Tools read the caller from the HTTP request, never from arguments.
"""

from __future__ import annotations

import json
from typing import Any

from mcp.server.fastmcp import Context, FastMCP
from mcp.server.transport_security import TransportSecuritySettings

from . import jobs
from .auth import AuthError, user_from_authorization
from .config import get_settings
from .db import get_pool


def _caller(ctx: Context) -> str:
    request = ctx.request_context.request
    if request is None:
        raise PermissionError("MCP over HTTP requires an authenticated request")
    return user_from_authorization(request.headers.get("authorization"))


def build_mcp() -> FastMCP:
    mcp = FastMCP(
        "ai-platform",
        instructions="Read-only access to the caller's platform jobs.",
        stateless_http=True,
        json_response=True,
        streamable_http_path="/",
        # Host header checks do not fit CloudFront -> ALB; auth is the bearer token.
        transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False),
    )

    @mcp.tool()
    async def list_my_jobs(ctx: Context, limit: int = 10) -> list[dict[str, Any]]:
        """List the caller's most recent jobs (newest first)."""
        return await jobs.list_jobs(get_pool(), _caller(ctx), limit=limit)

    @mcp.tool()
    async def get_job(ctx: Context, job_id: str) -> dict[str, Any]:
        """Get one of the caller's jobs, including its result when finished."""
        job = await jobs.get_job(get_pool(), _caller(ctx), job_id)
        if job is None:
            raise ValueError("job not found")
        return job

    return mcp


class BearerAuthASGI:
    """Reject unauthenticated MCP requests with 401 + RFC 9728 metadata hint."""

    def __init__(self, app) -> None:
        self.app = app

    async def __call__(self, scope, receive, send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        headers = {k.decode().lower(): v.decode() for k, v in scope.get("headers", [])}
        try:
            user_from_authorization(headers.get("authorization"))
        except AuthError as exc:
            meta = f'{get_settings().public_base_url.rstrip("/")}/.well-known/oauth-protected-resource'
            body = json.dumps({"error": "unauthorized", "detail": str(exc)}).encode()
            await send({"type": "http.response.start", "status": 401, "headers": [
                (b"content-type", b"application/json"),
                (b"www-authenticate", f'Bearer resource_metadata="{meta}"'.encode()),
            ]})
            await send({"type": "http.response.body", "body": body})
            return
        await self.app(scope, receive, send)
