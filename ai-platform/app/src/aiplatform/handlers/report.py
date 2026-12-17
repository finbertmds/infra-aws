from __future__ import annotations

from typing import Any


async def generate_report(conn, job: dict[str, Any], params: dict[str, Any]) -> dict[str, Any]:
    """Real aggregate over the owner's jobs plus the demo catalog/tracking data."""
    days = int(params.get("period_days", 7))
    by_status = await (await conn.execute(
        "SELECT status, count(*) AS n FROM app.jobs WHERE owner = %s "
        "AND created_at >= now() - make_interval(days => %s) GROUP BY status ORDER BY status",
        (job["owner"], days),
    )).fetchall()
    catalog = await (await conn.execute(
        "SELECT count(*) AS skus, coalesce(sum(price_cents * inventory), 0) AS stock_value_cents, "
        "count(*) FILTER (WHERE inventory = 0) AS out_of_stock FROM app.catalog_items"
    )).fetchone()
    shipments = await (await conn.execute(
        "SELECT status, count(*) AS n FROM (SELECT DISTINCT ON (shipment_id) shipment_id, status "
        "FROM app.tracking_events ORDER BY shipment_id, occurred_at DESC) latest GROUP BY status ORDER BY status"
    )).fetchall()
    return {
        "period_days": days,
        "jobs_by_status": {r["status"]: r["n"] for r in by_status},
        "catalog": {k: int(v) for k, v in catalog.items()},
        "shipments_by_latest_status": {r["status"]: r["n"] for r in shipments},
    }
