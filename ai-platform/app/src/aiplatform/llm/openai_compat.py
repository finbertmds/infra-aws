"""OpenAI-compatible Chat Completions adapter (streaming).

The reference template (wassim249/fastapi-langgraph-agent-production-ready-template)
uses OpenAI chat models; this adapter targets the same ``/chat/completions``
contract with ``stream=true`` so it also works with Perplexity or Gemini's
OpenAI-compatible endpoint by changing OPENAI_BASE_URL/OPENAI_MODEL. The key
comes from Secrets Manager via ECS secret injection (OPENAI_API_KEY); calls
leave the VPC through the NAT gateway.
"""

from __future__ import annotations

import json
from collections.abc import AsyncIterator, Sequence

import httpx

from .base import ChatMessage, normalize


class OpenAICompatChatModel:
    def __init__(self, base_url: str, api_key: str, model: str, max_tokens: int = 800,
                 transport: httpx.AsyncBaseTransport | None = None) -> None:
        if not api_key:
            raise RuntimeError("OPENAI_API_KEY is required when LLM_PROVIDER=openai")
        self.name = f"openai:{model}"
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.model = model
        self.max_tokens = max_tokens
        self.transport = transport

    async def stream(self, system: str, messages: Sequence[ChatMessage]) -> AsyncIterator[str]:
        body = {
            "model": self.model,
            "stream": True,
            "max_tokens": self.max_tokens,
            "messages": [{"role": "system", "content": system}, *normalize(messages)],
        }
        headers = {"Authorization": f"Bearer {self.api_key}"}
        async with httpx.AsyncClient(timeout=httpx.Timeout(60, connect=10), transport=self.transport) as client:
            async with client.stream("POST", f"{self.base_url}/chat/completions", json=body,
                                     headers=headers) as resp:
                resp.raise_for_status()
                async for line in resp.aiter_lines():
                    if not line.startswith("data:"):
                        continue
                    data = line[5:].strip()
                    if data == "[DONE]":
                        break
                    choices = json.loads(data).get("choices") or [{}]
                    delta = choices[0].get("delta", {}).get("content")
                    if delta:
                        yield delta
