"""Structured JSON logging.

Rules:
- Never log row values. Log counts, row numbers, column names and error codes only.
- Secrets are never passed to the logger; ``redact`` is a last line of defence for dicts.
"""
from __future__ import annotations

import json
import logging
import sys
from datetime import datetime, timezone
from typing import Any

_SENSITIVE_KEYS = ("password", "secret", "token", "hmac", "key_material", "credential")


def redact(value: Any) -> Any:
    if isinstance(value, dict):
        return {
            k: ("***" if any(s in str(k).lower() for s in _SENSITIVE_KEYS) else redact(v))
            for k, v in value.items()
        }
    if isinstance(value, (list, tuple)):
        return [redact(v) for v in value]
    return value


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "ts": datetime.now(timezone.utc).isoformat(timespec="milliseconds"),
            "level": record.levelname,
            "logger": record.name,
            "msg": record.getMessage(),
        }
        context = getattr(record, "context", None)
        if context:
            payload.update(redact(context))
        if record.exc_info:
            payload["exc_type"] = record.exc_info[0].__name__ if record.exc_info[0] else None
            payload["exc"] = str(record.exc_info[1])[:2000]
        return json.dumps(payload, ensure_ascii=False, default=str)


class ContextLogger(logging.LoggerAdapter):
    """Logger adapter that merges a fixed context (dataset, batch_id, run_id) into each line."""

    def process(self, msg, kwargs):
        extra = dict(self.extra)
        extra.update(kwargs.pop("ctx", {}) or {})
        kwargs["extra"] = {"context": extra}
        return msg, kwargs

    def bind(self, **values: Any) -> "ContextLogger":
        merged = dict(self.extra)
        merged.update(values)
        return ContextLogger(self.logger, merged)


def get_logger(name: str = "etl", **context: Any) -> ContextLogger:
    logger = logging.getLogger(name)
    if not any(isinstance(h.formatter, JsonFormatter) for h in logger.handlers):
        handler = logging.StreamHandler(sys.stdout)
        handler.setFormatter(JsonFormatter())
        logger.addHandler(handler)
        logger.setLevel(logging.INFO)
        logger.propagate = False
    return ContextLogger(logger, context)
