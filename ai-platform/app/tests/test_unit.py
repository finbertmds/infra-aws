from __future__ import annotations

import asyncio
import json
import time

import httpx
import pytest

from aiplatform import auth
from aiplatform.api import sse_with_heartbeat
from aiplatform.commands import COMMANDS, help_text, parse_command
from aiplatform.graph import READERS, classify, propose_job
from aiplatform.jobs import JobError, validate_params
from aiplatform.llm.base import normalize
from aiplatform.llm.bedrock import BedrockChatModel
from aiplatform.llm.fake import FakeChatModel
from aiplatform.llm.openai_compat import OpenAICompatChatModel


def test_token_roundtrip_and_tamper():
    token = auth.issue_token("alice")
    assert auth.verify_token(token) == "alice"
    head, sig = token.rsplit(".", 1)
    forged = head.replace(head.split(".")[1], auth._b64(b"bob")) + "." + sig
    with pytest.raises(auth.AuthError):
        auth.verify_token(forged)


def test_token_expiry(monkeypatch):
    token = auth.issue_token("alice", ttl_seconds=1)
    monkeypatch.setattr(time, "time", lambda: 10**12)
    with pytest.raises(auth.AuthError, match="expired"):
        auth.verify_token(token)


def test_bearer_header_required():
    with pytest.raises(auth.AuthError):
        auth.user_from_authorization(None)
    assert auth.user_from_authorization("Bearer " + auth.issue_token("carol")) == "carol"


@pytest.mark.parametrize("text,route", [
    ("tạo báo cáo 3 ngày", "write"),
    ("please create job catalog sync", "write"),
    ("đồng bộ sản phẩm", "write"),
    ("ingest tracking", "write"),
    ("báo cáo 7 ngày", "write"),
    ("tạo cho tôi báo cáo mới nhất", "write"),
    ("create a new report", "write"),
    ("trạng thái job của tôi?", "jobs"),
    ("trạng thái job catalog", "jobs"),
    ("trạng thái thế nào", "jobs"),
    ("xem báo cáo vừa tạo", "reports"),
    ("kết quả báo cáo 7 ngày", "reports"),
    ("trạng thái báo cáo", "reports"),
    ("đơn SHP-1001 ở đâu?", "shipments"),
    ("trạng thái vận đơn", "shipments"),
    ("sản phẩm nào hết hàng?", "products"),
    ("MUG-LOGO còn hàng không?", "products"),
    ("xin chào", "chat"),
])
def test_classify(text, route):
    assert classify(text) == route


@pytest.mark.parametrize("text,route", [
    ("/san-pham", "products"),
    ("/SAN-PHAM báo cáo", "products"),  # keywords in the arguments do not change the route
    ("/van-don shp-1001", "shipments"),
    ("/van-don abc", "help"),
    ("/bao-cao", "reports"),
    ("/bao-cao 1a2b3c4d", "reports"),
    ("/bao-cao abc", "help"),
    ("/job", "jobs"),
    ("/tao-bao-cao", "write"),
    ("/tao-bao-cao 90", "write"),
    ("/tao-bao-cao 3 ngày", "write"),
    ("/tao-bao-cao 0", "help"),
    ("/tao-bao-cao 500", "help"),
    ("/tao-bao-cao abc", "help"),
    ("/dong-bo-san-pham", "write"),
    ("/dong-bo-van-don", "write"),
    ("/tro-giup", "help"),
    ("/khong-co", "help"),
    ("/", "help"),
    ("xem /job", "jobs"),  # not at the start: plain keyword routing
])
def test_classify_slash_command(text, route):
    assert classify(text) == route


def test_slash_commands_are_consistent():
    assert len({c.name for c in COMMANDS}) == len(COMMANDS)
    for c in COMMANDS:
        assert (c.route == "write") == (c.job_type is not None)
        assert c.route == "write" or c.route in READERS
    assert parse_command("xin chào") is None
    assert "/tao-bao-cao [số ngày 1-90]" in help_text("/tao-bao-cao 500")
    assert help_text("/khong-co").startswith("Không có lệnh này")


def test_propose_job_from_slash_command():
    assert propose_job("/tao-bao-cao") == ("generate_report", {"period_days": 7})
    assert propose_job("/tao-bao-cao 3") == ("generate_report", {"period_days": 3})
    assert propose_job("/dong-bo-san-pham")[0] == "catalog_sync"
    assert propose_job("/dong-bo-van-don")[0] == "tracking_ingest"


def test_propose_job():
    assert propose_job("tạo báo cáo 3 ngày") == ("generate_report", {"period_days": 3})
    assert propose_job("đồng bộ catalog")[0] == "catalog_sync"
    assert propose_job("ingest tracking")[0] == "tracking_ingest"


def test_validate_params():
    assert validate_params("generate_report", {}) == {"period_days": 7}
    with pytest.raises(JobError):
        validate_params("generate_report", {"period_days": 500})
    with pytest.raises(JobError):
        validate_params("drop_tables", {})


def test_normalize_alternates_roles():
    out = normalize([
        {"role": "assistant", "content": "hi"},
        {"role": "user", "content": "a"},
        {"role": "user", "content": "b"},
        {"role": "assistant", "content": ""},
    ])
    assert out == [{"role": "user", "content": "a\n\nb"}]


async def test_fake_model_is_deterministic():
    m = FakeChatModel()
    a = "".join([t async for t in m.stream("sys", [{"role": "user", "content": "x"}])])
    b = "".join([t async for t in m.stream("sys", [{"role": "user", "content": "x"}])])
    assert a == b and "x" in a


class _StubBedrock:
    def __init__(self):
        self.request = None

    def converse_stream(self, **kwargs):
        self.request = kwargs
        return {"stream": iter([
            {"messageStart": {"role": "assistant"}},
            {"contentBlockDelta": {"delta": {"text": "Xin "}}},
            {"contentBlockDelta": {"delta": {"text": "chào"}}},
            {"messageStop": {"stopReason": "end_turn"}},
        ])}


async def test_bedrock_converse_stream_request_shape():
    stub = _StubBedrock()
    model = BedrockChatModel("jp.anthropic.claude-haiku-4-5-20251001-v1:0", "ap-northeast-1", client=stub)
    text = "".join([t async for t in model.stream("be brief", [{"role": "user", "content": "hi"}])])
    assert text == "Xin chào"
    assert stub.request["modelId"].startswith("jp.anthropic")
    assert stub.request["system"] == [{"text": "be brief"}]
    assert stub.request["messages"] == [{"role": "user", "content": [{"text": "hi"}]}]


def test_bedrock_requires_model_id():
    with pytest.raises(RuntimeError):
        BedrockChatModel("", "ap-northeast-1", client=object())


async def test_openai_compat_stream():
    def handler(request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content)
        assert body["stream"] is True and body["messages"][0]["role"] == "system"
        assert request.headers["authorization"] == "Bearer sk-test"
        chunks = [{"choices": [{"delta": {"content": "Hel"}}]}, {"choices": [{"delta": {"content": "lo"}}]}]
        sse = "".join(f"data: {json.dumps(c)}\n\n" for c in chunks) + "data: [DONE]\n\n"
        return httpx.Response(200, text=sse, headers={"content-type": "text/event-stream"})

    model = OpenAICompatChatModel("https://example.test/v1", "sk-test", "m", transport=httpx.MockTransport(handler))
    assert "".join([t async for t in model.stream("s", [{"role": "user", "content": "x"}])]) == "Hello"


async def test_sse_heartbeat_and_cancel():
    cancelled = asyncio.Event()

    async def slow():
        try:
            yield "token", {"text": "a"}
            await asyncio.sleep(10)
            yield "token", {"text": "never"}
        except asyncio.CancelledError:
            cancelled.set()
            raise

    gen = sse_with_heartbeat(slow(), heartbeat=0.05)
    first = await gen.__anext__()
    assert first.startswith("event: token")
    assert await gen.__anext__() == ": ping\n\n"
    await gen.aclose()  # what Starlette does when the client disconnects
    await asyncio.wait_for(cancelled.wait(), 1)
