"""MCP smoke test: real `aiplatform api` process, MCP Python client over Streamable HTTP."""

from __future__ import annotations

import os
import socket
import subprocess
import sys
import time

import httpx
import pytest
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

pytestmark = pytest.mark.db


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture(scope="module")
def api_server(database):
    port = _free_port()
    env = {**os.environ, "PORT": str(port), "SERVICE_NAME": "api"}
    for key in [k for k in env if k.startswith("QUEUE_URL_")]:
        env.pop(key)  # no SQS needed for read-only MCP tools
    proc = subprocess.Popen([sys.executable, "-m", "aiplatform.cli", "api", "--host", "127.0.0.1"],
                            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    base = f"http://127.0.0.1:{port}"
    for _ in range(100):
        try:
            if httpx.get(f"{base}/healthz", timeout=0.5).status_code == 200:
                break
        except httpx.HTTPError:
            time.sleep(0.1)
    else:
        proc.kill()
        raise RuntimeError(proc.stdout.read().decode())
    yield base
    proc.terminate()
    proc.wait(10)


def test_mcp_requires_auth(api_server):
    r = httpx.post(f"{api_server}/mcp", json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    assert r.status_code == 401
    assert "resource_metadata" in r.headers["www-authenticate"]
    meta = httpx.get(f"{api_server}/.well-known/oauth-protected-resource").json()
    assert meta["resource"].endswith("/mcp")


async def test_mcp_list_tools_and_call(api_server):
    async with httpx.AsyncClient(base_url=api_server) as c:
        tok = (await c.post("/api/auth/demo-token", json={"user": "mcp-user"})).json()["token"]
        headers = {"Authorization": f"Bearer {tok}"}
        # a job owned by the caller, created through the REST API (shared logic)
        job = (await c.post("/api/jobs", json={"type": "generate_report"}, headers=headers)).json()

    async with httpx.AsyncClient(headers=headers, timeout=30) as http, \
            streamable_http_client(f"{api_server}/mcp", http_client=http) as (read, write, _), \
            ClientSession(read, write) as session:
        await session.initialize()
        tools = {t.name for t in (await session.list_tools()).tools}
        assert {"list_my_jobs", "get_job"} <= tools
        result = await session.call_tool("list_my_jobs", {"limit": 5})
        assert not result.isError
        assert job["id"] in result.content[0].text
        other = await session.call_tool("get_job", {"job_id": "00000000-0000-0000-0000-000000000000"})
        assert other.isError
