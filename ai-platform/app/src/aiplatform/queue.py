"""SQS access (boto3). SQS_ENDPOINT_URL points at ElasticMQ locally."""

from __future__ import annotations

import asyncio
import json
from typing import Any, Protocol

import boto3
from botocore.config import Config

from .config import Settings


class Publisher(Protocol):
    async def send(self, queue: str, body: dict[str, Any], dedup_id: str | None = None) -> str: ...


def sqs_client(settings: Settings):
    return boto3.client(
        "sqs",
        region_name=settings.aws_region,
        endpoint_url=settings.sqs_endpoint_url,
        config=Config(retries={"mode": "standard", "max_attempts": 3}, connect_timeout=5, read_timeout=30),
    )


class SqsPublisher:
    def __init__(self, settings: Settings, client=None) -> None:
        self.settings = settings
        self.client = client or sqs_client(settings)

    async def send(self, queue: str, body: dict[str, Any], dedup_id: str | None = None) -> str:
        url = self.settings.queue_url(queue)
        resp = await asyncio.to_thread(
            self.client.send_message, QueueUrl=url, MessageBody=json.dumps(body, separators=(",", ":"))
        )
        return resp["MessageId"]
