from __future__ import annotations

import json
from decimal import Decimal
from importlib import resources
from typing import Any


def load_fixture() -> dict[str, Any]:
    return json.loads(resources.files("aiplatform.fixtures").joinpath("catalog.json").read_text())


async def catalog_sync(conn, job: dict[str, Any], params: dict[str, Any]) -> dict[str, Any]:
    """Upsert catalog items. Integration point: swap load_fixture() for the
    Shopify Admin API (products/variants) when a shop domain + token exist."""
    data = load_fixture()
    upserted = 0
    async with conn.transaction():
        for item in data["items"]:
            await conn.execute(
                "INSERT INTO app.catalog_items (sku, title, price_cents, inventory, source) "
                "VALUES (%s, %s, %s, %s, %s) ON CONFLICT (sku) DO UPDATE SET title = EXCLUDED.title, "
                "price_cents = EXCLUDED.price_cents, inventory = EXCLUDED.inventory, "
                "source = EXCLUDED.source, updated_at = now()",
                (item["sku"], item["title"], int(Decimal(item["price"]) * 100),
                 int(item["inventory_quantity"]), data["source"]),
            )
            upserted += 1
    return {"source": data["source"], "upserted": upserted}
