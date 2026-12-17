"""Deterministic model for local runs and tests (no credentials needed)."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Sequence

from .base import ChatMessage


class FakeChatModel:
    name = "fake"

    def __init__(self, delay: float = 0.0) -> None:
        self.delay = delay

    def reply(self, system: str, messages: Sequence[ChatMessage]) -> str:
        last = next((m["content"] for m in reversed(messages) if m["role"] == "user"), "")
        context = ""
        if "TOOL RESULT:" in system:
            context = " " + system.split("TOOL RESULT:", 1)[1].strip()
        return f"[fake] Bạn hỏi: {last.strip()[:200]}.{context}".strip()

    async def stream(self, system: str, messages: Sequence[ChatMessage]) -> AsyncIterator[str]:
        text = self.reply(system, messages)
        for i in range(0, len(text), 16):
            if self.delay:
                await asyncio.sleep(self.delay)
            yield text[i : i + 16]
