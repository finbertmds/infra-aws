"""LangGraph assistant loop (diagram: "Inside api: Assistant loop").

route -> read_tool | write_tool | (chat) -> respond

A message starting with ``/`` is a slash command (``commands.py``) that names its
tool directly; anything else is routed by keywords.

* ``read_tool`` runs one read-only lookup chosen by ``classify``: the caller's
  jobs (same logic as ``GET /api/jobs`` and the MCP ``list_my_jobs`` tool), the
  caller's report results, products or shipments (``lookups.py``).
* ``write_tool`` proposes a job and pauses with ``interrupt()``; the client
  shows a confirm card and resumes the same thread with
  ``Command(resume={"approved": bool})`` via ``POST /api/threads/{id}/resume``.
  Code before ``interrupt()`` re-runs on resume, so it has no side effects; the
  job insert uses an idempotency key derived from the thread and turn.
* ``respond`` streams model tokens through ``get_stream_writer`` (custom stream
  mode) so the API can forward them as SSE.

The checkpointer is ``AsyncPostgresSaver`` (pattern from the reference
template), so a thread survives API restarts and can be resumed by any task.
The authenticated user id travels in ``config["configurable"]["user_id"]`` and
is never read from model output.
"""

from __future__ import annotations

import operator
import re
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Annotated, Any, TypedDict

from langchain_core.runnables import RunnableConfig
from langgraph.checkpoint.base import BaseCheckpointSaver
from langgraph.config import get_stream_writer
from langgraph.graph import END, START, StateGraph
from langgraph.types import interrupt
from psycopg_pool import AsyncConnectionPool

from . import commands, jobs, lookups
from .llm import ChatModel
from .queue import Publisher

SYSTEM_PROMPT = (
    "You are the assistant of a commerce AI platform. Answer briefly in the user's language. "
    "When a TOOL RESULT is present, base the answer only on it: do not invent job ids, "
    "products, shipments or figures, and say so when the data asked for is missing. Without a TOOL RESULT "
    "you have no access to platform data, so do not guess it."
)

WRITE_PATTERNS = re.compile(r"\b(report|báo cáo|bao cao|sync|đồng bộ|dong bo|ingest)\b|tạo job|create job", re.I)
# "tạo báo cáo", "create a new report": always a write, even with a read word elsewhere.
CREATE_REPORT = re.compile(
    r"\b(tạo|tao|lập|chạy|create|generate|make|run)\s+(?:\w+\s+){0,2}(báo cáo|bao cao|report)\b", re.I)
REPORT_WORDS = re.compile(r"\b(báo cáo|bao cao|reports?)\b", re.I)
REPORT_READ_WORDS = re.compile(
    r"\b(xem|đọc|kết quả|ket qua|trạng thái|trang thai|gần nhất|gần đây|mới nhất|"
    r"show|view|read|results?|status|latest|last)\b", re.I)
JOB_WORDS = re.compile(r"\bjobs?\b", re.I)
SHIPMENT_WORDS = re.compile(
    r"\b(shp-\w+|vận đơn|van don|đơn hàng|don hang|vận chuyển|van chuyen|giao hàng|giao hang|"
    r"shipments?|tracking|delivery)\b", re.I)
PRODUCT_WORDS = re.compile(
    r"\b(sản phẩm|san pham|tồn kho|ton kho|hết hàng|het hang|còn hàng|con hang|"
    r"products?|catalog|inventory|stock|sku)\b", re.I)
STATUS_WORDS = re.compile(r"\b(trạng thái|trang thai|status)\b", re.I)


class AssistantState(TypedDict, total=False):
    messages: Annotated[list[dict[str, str]], operator.add]
    route: str
    tool_result: str | None


@dataclass
class GraphDeps:
    pool: AsyncConnectionPool
    publisher: Publisher | None
    model: ChatModel


def classify(text: str) -> str:
    """Slash command, else keywords (first match wins). Anything but write/chat is a ``READERS`` key."""
    if (invocation := commands.parse_command(text)) is not None:
        return invocation.route
    if CREATE_REPORT.search(text):
        return "write"
    if REPORT_WORDS.search(text) and REPORT_READ_WORDS.search(text):
        return "reports"
    if WRITE_PATTERNS.search(text):
        return "write"
    if JOB_WORDS.search(text):
        return "jobs"
    if SHIPMENT_WORDS.search(text):
        return "shipments"
    if PRODUCT_WORDS.search(text):
        return "products"
    if STATUS_WORDS.search(text):
        return "jobs"
    return "chat"


async def _recent_jobs(pool: AsyncConnectionPool, owner: str, text: str) -> str:
    return jobs.summarize_jobs(await jobs.list_jobs(pool, owner, limit=10))


async def _help(pool: AsyncConnectionPool, owner: str, text: str) -> str:
    return commands.help_text(text)


READERS: dict[str, Callable[[AsyncConnectionPool, str, str], Awaitable[str]]] = {
    "jobs": _recent_jobs,
    "reports": lookups.reports,
    "shipments": lookups.shipments,
    "products": lookups.products,
    commands.HELP_ROUTE: _help,
}


def propose_job(text: str) -> tuple[str, dict[str, Any]]:
    invocation = commands.parse_command(text)
    if invocation and invocation.command and invocation.command.job_type:
        job_type = invocation.command.job_type
        if job_type == "generate_report":
            return job_type, {"period_days": invocation.report_days}
        return job_type, {"source": "fixture"}
    lowered = text.lower()
    if "catalog" in lowered or "sản phẩm" in lowered:
        return "catalog_sync", {"source": "fixture"}
    if "tracking" in lowered or "vận chuyển" in lowered or "shipment" in lowered:
        return "tracking_ingest", {"source": "fixture"}
    days = re.search(r"(\d{1,2})\s*(ngày|days?)", lowered)
    return "generate_report", {"period_days": int(days.group(1)) if days else 7}


def _last_user(state: AssistantState) -> str:
    return next((m["content"] for m in reversed(state.get("messages", [])) if m["role"] == "user"), "")


def build_graph(deps: GraphDeps, checkpointer: BaseCheckpointSaver | None):
    async def route(state: AssistantState) -> dict[str, Any]:
        return {"route": classify(_last_user(state)), "tool_result": None}

    async def read_tool(state: AssistantState, config: RunnableConfig) -> dict[str, Any]:
        user = config["configurable"]["user_id"]
        text = _last_user(state)
        invocation = commands.parse_command(text)
        if invocation and state["route"] != commands.HELP_ROUTE:
            text = invocation.args  # the command name itself is not a search term
        return {"tool_result": await READERS[state["route"]](deps.pool, user, text)}

    async def write_tool(state: AssistantState, config: RunnableConfig) -> dict[str, Any]:
        user = config["configurable"]["user_id"]
        thread_id = config["configurable"]["thread_id"]
        job_type, params = propose_job(_last_user(state))
        decision = interrupt({
            "action": "create_job",
            "job_type": job_type,
            "params": params,
            "message": f"Tạo job {job_type} với tham số {params}?",
        })
        if not (isinstance(decision, dict) and decision.get("approved") is True):
            return {"tool_result": f"Người dùng đã hủy tạo job {job_type}."}
        turn = len(state.get("messages", []))
        try:
            job = await jobs.create_job(
                deps.pool, deps.publisher, user, job_type, params,
                idempotency_key=f"thread:{thread_id}:turn:{turn}", thread_id=thread_id,
            )
        except jobs.JobError as exc:
            return {"tool_result": f"Không tạo được job {job_type}: {exc}"}
        return {"tool_result": f"Đã tạo job {job['type']} id={job['id']} trạng thái={job['status']}."}

    async def respond(state: AssistantState) -> dict[str, Any]:
        writer = get_stream_writer()
        system = SYSTEM_PROMPT
        if state.get("tool_result"):
            system += f"\n\nTOOL RESULT: {state['tool_result']}"
        history = [m for m in state.get("messages", []) if m["role"] in ("user", "assistant")][-20:]
        parts: list[str] = []
        async for delta in deps.model.stream(system, history):
            parts.append(delta)
            writer({"token": delta})
        return {"messages": [{"role": "assistant", "content": "".join(parts)}]}

    builder = StateGraph(AssistantState)
    builder.add_node("route", route)
    builder.add_node("read_tool", read_tool)
    builder.add_node("write_tool", write_tool)
    builder.add_node("respond", respond)
    builder.add_edge(START, "route")
    builder.add_conditional_edges(
        "route", lambda s: s["route"],
        {"write": "write_tool", "chat": "respond", **dict.fromkeys(READERS, "read_tool")},
    )
    builder.add_edge("read_tool", "respond")
    builder.add_edge("write_tool", "respond")
    builder.add_edge("respond", END)
    return builder.compile(checkpointer=checkpointer, name="assistant")


def pending_interrupt(snapshot) -> dict[str, Any] | None:
    for task in getattr(snapshot, "tasks", ()) or ():
        for intr in getattr(task, "interrupts", ()) or ():
            return {"id": getattr(intr, "id", None), "value": intr.value}
    return None
