"""Provider-neutral chat model interface.

Every adapter streams plain text deltas. Messages use the Bedrock Converse
shape reduced to text: ``{"role": "user"|"assistant", "content": str}``.
"""

from __future__ import annotations

from collections.abc import AsyncIterator, Sequence
from typing import Protocol, TypedDict


class ChatMessage(TypedDict):
    role: str
    content: str


class ChatModel(Protocol):
    name: str

    def stream(self, system: str, messages: Sequence[ChatMessage]) -> AsyncIterator[str]:
        """Yield text deltas for the assistant reply."""
        ...


def normalize(messages: Sequence[ChatMessage]) -> list[ChatMessage]:
    """Converse requires alternating roles starting with ``user``: merge runs."""
    out: list[ChatMessage] = []
    for m in messages:
        if not m["content"]:
            continue
        if out and out[-1]["role"] == m["role"]:
            out[-1] = {"role": m["role"], "content": out[-1]["content"] + "\n\n" + m["content"]}
        else:
            out.append({"role": m["role"], "content": m["content"]})
    while out and out[0]["role"] != "user":
        out.pop(0)
    return out
