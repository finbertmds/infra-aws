"""Amazon Bedrock adapter using the Converse / ConverseStream APIs (boto3).

The model is a foundation model ID or an inference profile ID/ARN from
BEDROCK_MODEL_ID (Terraform var ``bedrock_model_id``); IAM grants
``bedrock:InvokeModel`` + ``bedrock:InvokeModelWithResponseStream`` (the
actions behind Converse/ConverseStream) on exactly those ARNs.
"""

from __future__ import annotations

import asyncio
import threading
from collections.abc import AsyncIterator, Sequence

import boto3
from botocore.config import Config

from .base import ChatMessage, normalize

_DONE = object()


class BedrockChatModel:
    def __init__(self, model_id: str, region: str, max_tokens: int = 800, client=None) -> None:
        if not model_id:
            raise RuntimeError("BEDROCK_MODEL_ID is required when LLM_PROVIDER=bedrock")
        self.name = f"bedrock:{model_id}"
        self.model_id = model_id
        self.max_tokens = max_tokens
        self.client = client or boto3.client(
            "bedrock-runtime",
            region_name=region,
            config=Config(retries={"mode": "adaptive", "max_attempts": 4}, read_timeout=120),
        )

    def _request(self, system: str, messages: Sequence[ChatMessage]) -> dict:
        return {
            "modelId": self.model_id,
            "system": [{"text": system}],
            "messages": [
                {"role": m["role"], "content": [{"text": m["content"]}]} for m in normalize(messages)
            ],
            "inferenceConfig": {"maxTokens": self.max_tokens, "temperature": 0.2},
        }

    def converse(self, system: str, messages: Sequence[ChatMessage]) -> str:
        resp = self.client.converse(**self._request(system, messages))
        return "".join(b.get("text", "") for b in resp["output"]["message"]["content"])

    async def stream(self, system: str, messages: Sequence[ChatMessage]) -> AsyncIterator[str]:
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        stop = threading.Event()
        request = self._request(system, messages)

        def pump() -> None:  # boto3 is synchronous: read the event stream in a thread
            try:
                resp = self.client.converse_stream(**request)
                for event in resp["stream"]:
                    if stop.is_set():
                        break
                    delta = event.get("contentBlockDelta", {}).get("delta", {}).get("text")
                    if delta:
                        loop.call_soon_threadsafe(queue.put_nowait, delta)
            except Exception as exc:  # surfaced to the caller below
                loop.call_soon_threadsafe(queue.put_nowait, exc)
            finally:
                loop.call_soon_threadsafe(queue.put_nowait, _DONE)

        thread = threading.Thread(target=pump, daemon=True)
        thread.start()
        try:
            while True:
                item = await queue.get()
                if item is _DONE:
                    break
                if isinstance(item, Exception):
                    raise item
                yield item
        finally:
            stop.set()  # client disconnected or finished: stop reading the stream
