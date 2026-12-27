"""Read-only lookups behind the assistant's ``read_tool``.

Each function takes the user's message, runs parameterised SELECTs and returns
plain text for the model (TOOL RESULT). Catalog and tracking data are shared by
the whole platform; report results are limited to the caller's own jobs.
"""

from __future__ import annotations

import re
from typing import Any

from psycopg_pool import AsyncConnectionPool

MAX_ROWS = 20
MAX_REPORTS = 5

SHIPMENT_ID = re.compile(r"\bshp-\w+", re.I)
OUT_OF_STOCK = re.compile(r"hết hàng|het hang|out of stock|sold out", re.I)
JOB_ID_PREFIX = re.compile(r"\b(?=[0-9a-f-]*\d)[0-9a-f]{8}(?:-[0-9a-f-]{1,27})?\b", re.I)

# Words that describe the question rather than a product name.
_STOPWORDS = frozenset(
    "sản phẩm san pham hàng hang hết het còn con tồn ton kho giá gia bao nhiêu nhieu nào nao những nhung "
    "các cac của cua cho tôi toi xem danh sách sach mục muc không khong trong "
    "product products catalog inventory stock sku price list show all the are out what which how many much "
    "for and any our have has with sold".split()
)


def _search_terms(text: str) -> list[str]:
    words = (w.strip("-_") for w in re.findall(r"[\w-]+", text.lower()))
    return list(dict.fromkeys(w for w in words if len(w) >= 3 and w not in _STOPWORDS))[:10]


async def products(pool: AsyncConnectionPool, owner: str, text: str) -> str:
    """Products whose SKU/title match the message; otherwise out-of-stock items or the whole list."""
    async with pool.connection() as conn:
        totals = await (await conn.execute(
            "SELECT count(*) AS skus, count(*) FILTER (WHERE inventory <= 0) AS out_of_stock FROM app.catalog_items"
        )).fetchone()
        if not totals["skus"]:
            return "Chưa có dữ liệu sản phẩm. Cần chạy job đồng bộ sản phẩm (catalog_sync) trước."
        rows = await (await conn.execute(
            "SELECT * FROM (SELECT sku, title, price_cents, inventory, "
            "(SELECT count(*) FROM unnest(%s::text[]) AS term "
            " WHERE strpos(lower(sku || ' ' || title), term) > 0) AS score "
            "FROM app.catalog_items) AS scored WHERE score > 0 ORDER BY score DESC, sku LIMIT %s",
            (_search_terms(text), MAX_ROWS),
        )).fetchall()
        heading = "Sản phẩm khớp từ khóa"
        if not rows:
            only_out = bool(OUT_OF_STOCK.search(text))
            heading = "Sản phẩm hết hàng" if only_out else "Danh mục sản phẩm (không lọc theo tên)"
            rows = await (await conn.execute(
                "SELECT sku, title, price_cents, inventory FROM app.catalog_items "
                "WHERE NOT %s OR inventory <= 0 ORDER BY sku LIMIT %s",
                (only_out, MAX_ROWS),
            )).fetchall()
    lines = [
        f"- {r['sku']} | {r['title']} | giá {r['price_cents'] / 100:.2f} | "
        + (f"tồn kho {r['inventory']}" if r["inventory"] > 0 else "hết hàng")
        for r in rows
    ]
    summary = f"Tổng {totals['skus']} sản phẩm, {totals['out_of_stock']} hết hàng."
    return "\n".join([summary, f"{heading} (tối đa {MAX_ROWS} dòng):", *(lines or ["- không có"])])


def _event(row: dict[str, Any]) -> str:
    return f"{row['status']} lúc {row['occurred_at']:%Y-%m-%d %H:%M} tại {row['location'] or 'không rõ'}"


async def shipments(pool: AsyncConnectionPool, owner: str, text: str) -> str:
    """Full history for shipment ids in the message; otherwise the latest status of recent shipments."""
    ids = list(dict.fromkeys(m.upper() for m in SHIPMENT_ID.findall(text)))[:MAX_REPORTS]
    async with pool.connection() as conn:
        # Fixed zone so the answer does not depend on the server's TimeZone setting.
        if ids:
            rows = await (await conn.execute(
                "SELECT shipment_id, status, occurred_at AT TIME ZONE 'UTC' AS occurred_at, location "
                "FROM app.tracking_events WHERE upper(shipment_id) = ANY(%s) ORDER BY tracking_events.occurred_at",
                (ids,),
            )).fetchall()
        else:
            rows = await (await conn.execute(
                "SELECT shipment_id, status, occurred_at AT TIME ZONE 'UTC' AS occurred_at, location FROM ("
                "SELECT DISTINCT ON (shipment_id) * FROM app.tracking_events ORDER BY shipment_id, occurred_at DESC"
                ") AS latest ORDER BY latest.occurred_at DESC LIMIT %s",
                (MAX_ROWS,),
            )).fetchall()
    if not ids:
        if not rows:
            return "Chưa có dữ liệu vận đơn. Cần chạy job đồng bộ vận chuyển (tracking_ingest) trước."
        return "\n".join([
            f"Trạng thái mới nhất của các vận đơn gần đây (tối đa {MAX_ROWS} dòng, giờ UTC):",
            *(f"- {r['shipment_id']}: {_event(r)}" for r in rows),
        ])
    out: list[str] = []
    for shipment_id in ids:
        events = [r for r in rows if r["shipment_id"].upper() == shipment_id]
        if not events:
            out.append(f"Không tìm thấy vận đơn {shipment_id}.")
            continue
        out.append(f"Vận đơn {shipment_id}, hiện tại: {events[-1]['status']}. Lịch sử (giờ UTC):")
        out.extend(f"- {_event(e)}" for e in events)
    return "\n".join(out)


def _counts(values: dict[str, Any] | None) -> str:
    return ", ".join(f"{k}={v}" for k, v in (values or {}).items()) or "không có"


def _report(row: dict[str, Any]) -> str:
    head = f"- Báo cáo {str(row['id'])[:8]} (tạo {row['created_at']:%Y-%m-%d %H:%M} UTC): "
    result = row["result"]
    if row["status"] != "succeeded" or not result:
        return head + f"chưa có kết quả, trạng thái {row['status']}"
    catalog = result.get("catalog") or {}
    return head + (
        f"{result.get('period_days')} ngày; job theo trạng thái: {_counts(result.get('jobs_by_status'))}; "
        f"sản phẩm: {catalog.get('skus', 0)} SKU, {catalog.get('out_of_stock', 0)} hết hàng, "
        f"giá trị tồn kho {catalog.get('stock_value_cents', 0) / 100:.2f}; "
        f"vận đơn theo trạng thái: {_counts(result.get('shipments_by_latest_status'))}"
    )


async def reports(pool: AsyncConnectionPool, owner: str, text: str) -> str:
    """The caller's newest reports, or the one whose job id (or its first 8 characters) is in the message."""
    match = JOB_ID_PREFIX.search(text)
    prefix = match.group(0).lower() if match else ""
    async with pool.connection() as conn:
        rows = await (await conn.execute(
            "SELECT id, status, result, created_at AT TIME ZONE 'UTC' AS created_at FROM app.jobs "
            "WHERE owner = %s AND type = 'generate_report' AND starts_with(id::text, %s) "
            "ORDER BY jobs.created_at DESC LIMIT %s",
            (owner, prefix, MAX_REPORTS),
        )).fetchall()
    if not rows:
        return f"Không tìm thấy báo cáo {prefix} của bạn." if prefix else "Bạn chưa có báo cáo nào."
    return "\n".join([f"Báo cáo của bạn, mới nhất trước (tối đa {MAX_REPORTS}):", *map(_report, rows)])
