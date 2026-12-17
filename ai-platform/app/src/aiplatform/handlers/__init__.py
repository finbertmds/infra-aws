"""Job handlers: one per job type. Each receives an open connection inside the
job's transaction-free context and returns a JSON-serialisable result."""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from typing import Any

from .catalog import catalog_sync
from .report import generate_report
from .tracking import tracking_ingest

Handler = Callable[[Any, dict[str, Any], dict[str, Any]], Awaitable[dict[str, Any]]]

HANDLERS: dict[str, Handler] = {
    "generate_report": generate_report,
    "catalog_sync": catalog_sync,
    "tracking_ingest": tracking_ingest,
}
