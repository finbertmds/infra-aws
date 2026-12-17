"""LangGraph assistant loop (diagram: "Inside api: Assistant loop").

route -> read_tool | write_tool | (chat) -> respond

* ``read_tool`` lists the caller's jobs (same logic as ``GET /api/jobs`` and the
  MCP ``list_my_jobs`` tool).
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
from dataclasses import dataclass
from typing import Annotated, Any, TypedDict

from langchain_core.runnables import RunnableConfig
from langgraph.checkpoint.base import BaseCheckpointSaver
from langgraph.config import get_stream_writer
from langgraph.graph import END, START, StateGraph
from langgraph.types import interrupt
from psycopg_pool import AsyncConnectionPool

from . import jobs
from .llm import ChatModel
from .queue import Publisher

SYSTEM_PROMPT = (
    "You are the assistant of a commerce AI platform. Answer briefly in the user's language. "
    "When a TOOL RESULT is present, base the answer on it and do not invent job ids."
)

WRITE_PATTERNS = re.compile(r"\b(report|báo cáo|bao cao|sync|đồng bộ|dong bo|ingest)\b|tạo job|create job", re.I)
READ_PATTERNS = re.compile(r"\b(jobs?|trạng thái|trang thai|status)\b", re.I)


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
    if WRITE_PATTERNS.search(text):
        return "write"
    if READ_PATTERNS.search(text):
        return "read"
    return "chat"


def propose_job(text: str) -> tuple[str, dict[str, Any]]:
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
        rows = await jobs.list_jobs(deps.pool, user, limit=10)
        return {"tool_result": jobs.summarize_jobs(rows)}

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
        "route", lambda s: s["route"], {"read": "read_tool", "write": "write_tool", "chat": "respond"}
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
