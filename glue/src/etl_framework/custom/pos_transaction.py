"""POS journal (SFFS0100-like fixed width) business rules.

Ported *representative* rules from the reference job IO_TR_JOURNAL_POS_D_010 (see
docs/04_glue_job_design.md, "Business assumptions"):

- 部門コード cd_bumon: product codes (pos 35-41) in fixed ranges map to bumon 45 / 48,
  otherwise the 2 characters at pos 37-38.
- 商品コード cd_syohin: when the class code (pos 270-271) is 10..30 use pos 273-276,
  otherwise pos 272-278.
- 会員番号 no_kaiin: '9999999999999999' means "non member" -> NULL (done in config: null_if).

After publish, ``dm_sales_day`` (daily sales per store and bumon) is rebuilt for the
(date, store) partitions touched by the batch, inside one transaction per partition.
"""
from __future__ import annotations

from typing import Any, Dict, List, Optional, Tuple

from ..logger import get_logger

log = get_logger("etl.custom.pos_transaction")

# (low, high, bumon) — inclusive ranges on the 7-char product code (positions 35-41).
BUMON_RANGES = (
    ("0058195", "0058231", "45"),
    ("0058264", "0058284", "45"),
    ("0058601", "0058650", "45"),
    ("0058800", "0058955", "48"),
)


def derive_bumon(product_code_7: Optional[str], default_bumon: Optional[str]) -> Optional[str]:
    if product_code_7:
        for low, high, bumon in BUMON_RANGES:
            if low <= product_code_7 <= high:
                return bumon
    return default_bumon


def derive_syohin(class_code: Optional[str], code_4: Optional[str], code_7: Optional[str]) -> Optional[str]:
    if class_code and "10" <= class_code <= "30":
        return code_4
    return code_7


def row_hook(record: Dict[str, Any], row_no: int, hmac_key: Optional[bytes] = None) -> List[Tuple[Optional[str], str, str]]:
    record["cd_bumon"] = derive_bumon(record.pop("cd_hinban7", None), record.get("cd_bumon"))
    record["cd_syohin"] = derive_syohin(record.pop("kb_syohin", None), record.pop("cd_syohin4", None),
                                        record.get("cd_syohin"))
    errors: List[Tuple[Optional[str], str, str]] = []
    if not record.get("cd_syohin"):
        errors.append(("cd_syohin", "REQUIRED", "product code could not be derived"))
    # Business rule: an amount must be quantity * unit price minus nothing else; we only
    # reject clearly impossible values (negative quantity with positive amount).
    qty, amount = record.get("ct_kaiage"), record.get("kg_kaiage")
    if qty is not None and amount is not None and qty < 0 < amount:
        errors.append(("kg_kaiage", "SIGN_MISMATCH", "negative quantity with positive amount"))
    return errors


AGGREGATE_DELETE = "DELETE FROM `dm_sales_day` WHERE `dt_kaiage_ymd` = %s AND `cd_tenpo` = %s"

AGGREGATE_INSERT = """
INSERT INTO `dm_sales_day`
    (`dt_kaiage_ymd`, `cd_tenpo`, `cd_bumon`, `receipt_count`, `item_count`, `sales_qty`,
     `sales_amount`, `discount_amount`, `cost_amount`, `batch_id`, `refreshed_at`)
SELECT `dt_kaiage_ymd`, `cd_tenpo`, `cd_bumon`,
       COUNT(DISTINCT CONCAT_WS('|', `no_reji`, `no_receipt`)),
       COUNT(*), SUM(`ct_kaiage`), SUM(`kg_kaiage`), SUM(`kg_nebiki`), SUM(`kg_genka`),
       %s, CURRENT_TIMESTAMP(6)
FROM `tr_journal_pos`
WHERE `dt_kaiage_ymd` = %s AND `cd_tenpo` = %s
GROUP BY `dt_kaiage_ymd`, `cd_tenpo`, `cd_bumon`
"""


def post_publish(ctx, batch_id: str, result) -> None:
    """Rebuild daily aggregates for every partition this batch replaced."""
    for dt, tenpo in result.published_partitions:
        with ctx.db.transaction() as tx:
            tx.execute(AGGREGATE_DELETE, (dt, tenpo))
            tx.execute(AGGREGATE_INSERT, (batch_id, dt, tenpo))
    log.info("dm_sales_day refreshed", ctx={"batch_id": batch_id,
                                             "partitions": len(result.published_partitions)})
