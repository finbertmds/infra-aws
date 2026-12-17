from __future__ import annotations

import json
from datetime import datetime
from importlib import resources
from typing import Any


def load_fixture() -> dict[str, Any]:
    return json.loads(resources.files("aiplatform.fixtures").joinpath("tracking.json").read_text())


async def tracking_ingest(conn, job: dict[str, Any], params: dict[str, Any]) -> dict[str, Any]:
    """Insert tracking events idempotently (PK = shipment, status, time).
    Integration point: carrier API / webhook payloads instead of the fixture."""
    data = load_fixture()
    inserted = 0
    async with conn.transaction():
        for ev in data["events"]:
            cur = await conn.execute(
                "INSERT INTO app.tracking_events (shipment_id, status, occurred_at, location, source) "
                "VALUES (%s, %s, %s, %s, %s) ON CONFLICT DO NOTHING",
                (ev["shipment_id"], ev["status"], datetime.fromisoformat(ev["occurred_at"]),
                 ev.get("location"), data["source"]),
            )
            inserted += cur.rowcount
    return {"source": data["source"], "events": len(data["events"]), "inserted": inserted}
