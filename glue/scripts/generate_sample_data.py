"""Generate deterministic synthetic sample data + expected results for the 4 sample datasets.

Nothing here comes from production. Every input row is written next to the result it must
produce (``expected/*.csv``), defined *independently* of the framework code, so the unit
tests compare framework output with an expectation written by hand.

Usage: python scripts/generate_sample_data.py [--large N]   (--large: N extra POS lines into
       sample_data/pos_transaction/generated/ for performance tests; not committed)
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import hmac
import io
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "sample_data"
#: Test-only HMAC key. Real keys live in Secrets Manager. Also used by tests.
TEST_HMAC_KEY = b"local-test-hmac-key-not-a-secret"


def h(value: str) -> str:
    return hmac.new(TEST_HMAC_KEY, value.encode("utf-8"), hashlib.sha256).hexdigest()


def write_csv(path: Path, header, rows) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        for r in rows:
            w.writerow(["" if v is None else v for v in r])


def write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


ERR_HEADER = ["row_no", "column", "code"]


# =============================================================================== ms_line_col
def ms_line_col() -> None:
    d = OUT / "ms_line_col"
    ts1 = "2026-12-01 10:00:00"
    valid = [
        # raw fields (8)                                                         -> expected
        (["1", "青果", "セイカ", "1", "U00001", ts1, "U00002", "2026-12-10 09:30:00"],
         ["000001", "000001", "青果", "セイカ", "U00001", ts1, "U00002", "2026-12-10 09:30:00"]),
        (["12", "精肉", "セイニク", "2", "U00001", ts1, "", ""],
         ["000002", "000012", "精肉", "セイニク", "U00001", ts1, None, None]),
        ([" 5 ", "鮮魚（刺身）", "", "03", "U00003", ts1, "U00003", ts1],
         ["000003", "000005", "鮮魚（刺身）", None, "U00003", ts1, "U00003", ts1]),
        (["105", "日配・乳製品", "ニッパイ", "10", "", "", "", ""],
         ["000010", "000105", "日配・乳製品", "ニッパイ", None, None, None, None]),
    ]
    body = "\n".join("\t".join(r) for r, _ in valid) + "\n"
    # UTF-8 *with BOM* on purpose: the reader must strip it.
    write_bytes(d / "input/MS_LINE_COL_20261217090000.tsv", b"\xef\xbb\xbf" + body.encode("utf-8"))
    write_csv(d / "expected/MS_LINE_COL_20261217090000.target.csv",
              ["cd_bumon", "cd_line", "nm_line", "kn_line", "id_create_usr", "dt_create_ymd",
               "id_lastup_usr", "dt_lastup_ymd"], [e for _, e in valid])

    bad = [
        (["1", "青果", "セイカ", "1", "U00001", ts1, "U00002", ts1], None),                     # 1 ok
        (["1", "青果（重複）", "セイカ", "1", "U00001", ts1, "U00002", ts1], ("cd_bumon,cd_line", "DUPLICATE_KEY")),
        (["2", "", "x", "1", "U00001", ts1, "U00002", ts1], ("nm_line", "REQUIRED")),           # 3
        (["1234", "長いコード", "x", "1", "U00001", ts1, "U00002", ts1], ("cd_line", "PATTERN_MISMATCH")),
        (["3", "日付不正", "x", "1", "U00001", "2026/12/01", "U00002", ts1], ("dt_create_ymd", "INVALID_TIMESTAMP")),
        (["4", "列不足", "x", "1"], (None, "COLUMN_COUNT")),                                   # 6
    ]
    body = "\n".join("\t".join(r) for r, _ in bad) + "\n"
    write_bytes(d / "input/MS_LINE_COL_20261217100000.tsv", body.encode("utf-8"))
    write_csv(d / "expected/MS_LINE_COL_20261217100000.errors.csv", ERR_HEADER,
              [[i, e[0], e[1]] for i, (_, e) in enumerate(bad, 1) if e])


# ========================================================================= ms_calendar_tenpo
def ms_calendar_tenpo() -> None:
    d = OUT / "ms_calendar_tenpo"
    rows = []      # (raw 14 fields, expected row or None, expected error or None)

    def row(dt, tenpo, eda, kyu, pm, am, youbi, npm, nam, nyoubi, cu="USR001", cd="20261101",
            lu="USR002", ld="20261115"):
        return [dt, tenpo, eda, kyu, pm, am, youbi, npm, nam, nyoubi, cu, cd, lu, ld]

    rows.append((row("20261201", "1234", "01", "0", "1", "2", "2", "晴れ", "曇り", "火曜日"), None, None))
    rows.append((row("20261202", "1234", "", "0", "", "", "3", "", "", "水曜日"),
                 ["2026-12-02", "01234", "00", 0, None, None, 3, None, None, "水曜日"], None))
    rows.append((row("20261302", "1234", "01", "0", "1", "1", "4", "雪", "雪", "木曜日"), None,
                 ("dt_eigyo_ymd", "INVALID_DATE")))
    rows.append((row("20261203", "1234", "01", "X", "1", "1", "4", "雪", "雪", "木曜日"), None,
                 ("kb_kyuten", "PATTERN_MISMATCH")))
    rows.append((row("20261204", "1234", "01", "0", "1", "1", "9", "雪", "雪", "金曜日"), None,
                 ("cd_youbi", "PATTERN_MISMATCH")))
    # duplicate key of row 1 (later row wins: 雨)
    rows.append((row("20261201", "1234", "01", "1", "3", "2", "2", "雨", "曇り", "火曜日"),
                 ["2026-12-01", "01234", "01", 1, 3, 2, 2, "雨", "曇り", "火曜日"], None))
    rows.append((row("20261205", "NULL", "01", "0", "1", "1", "6", "晴れ", "晴れ", "土曜日"), None,
                 ("cd_tenpo", "REQUIRED")))
    rows.append((row("20261206", "987654", "01", "1", "1", "1", "7", "晴れ", "晴れ", "日曜日"),
                 ["2026-12-06", "987654", "01", 1, 1, 1, 7, "晴れ", "晴れ", "日曜日"], None))
    rows.append((row("20261207", "1234", "01", "0", "1", "1", "1", "晴", "晴", "月曜日")[:13], None,
                 (None, "COLUMN_COUNT")))
    for day in range(8, 24):  # 16 plain valid rows
        dt = f"202612{day:02d}"
        rows.append((row(dt, "55", "01", "0", "1", "1", str((day % 7) + 1), "晴れ", "晴れ", "曜日"),
                     [f"2026-12-{day:02d}", "00055", "01", 0, 1, 1, (day % 7) + 1, "晴れ", "晴れ", "曜日"], None))

    out = io.StringIO()
    w = csv.writer(out, lineterminator="\r\n")
    for raw, _, _ in rows:
        w.writerow(raw)
    write_bytes(d / "input/MS_CALENDAR_TENPO_20261217090000.csv", out.getvalue().encode("cp932"))
    expected = sorted((e for _, e, _ in rows if e), key=lambda e: (e[0], e[1], e[2]))
    write_csv(d / "expected/MS_CALENDAR_TENPO_20261217090000.target.csv",
              ["dt_eigyo_ymd", "cd_tenpo", "cd_tenpo_eda", "kb_kyuten", "kb_tenki_pm", "kb_tenki_am",
               "cd_youbi", "nm_tenki_pm", "nm_tenki_am", "nm_youbi"], expected)
    write_csv(d / "expected/MS_CALENDAR_TENPO_20261217090000.errors.csv", ERR_HEADER,
              [[i, e[0], e[1]] for i, (_, _, e) in enumerate(rows, 1) if e])


# =============================================================================== customer_ri
CUSTOMER_HEADER = ["カード番号", "最終購買日", "ポイント残高", "姓カナ", "名カナ", "姓", "名", "生年月日", "性別",
                   "市外局番", "市内局番", "加入者番号", "郵便番号", "住所1", "住所2", "携帯メール", "メール"]
SEI = ["ヤマダ", "スズキ", "タナカ", "サトウ", "ワタナベ"]
SEI_K = ["山田", "鈴木", "田中", "佐藤", "渡辺"]
MEI = ["タロウ", "ハナコ", "ジロウ", "ユミ", "ケン"]
MEI_K = ["太郎", "花子", "次郎", "由美", "健"]


def customer_ri() -> None:
    d = OUT / "customer_ri"
    rows = []   # (raw, expected or None, error or None)
    for i in range(1, 101):
        card = f"{9000000000000000 + i:016d}"
        email = f"user{i}@example.com" if i % 4 else ""
        mobile = f"m{i}@example.ne.jp" if i % 3 == 0 else ""
        phone = ("03", f"{1000 + i}", f"{2000 + i}") if i % 5 else ("", "", "")
        raw = [card, f"2026/12/{(i % 28) + 1:02d}", f"{i * 10:,}", SEI[i % 5], MEI[i % 5], SEI_K[i % 5],
               MEI_K[i % 5], f"19{60 + i % 40}/{(i % 12) + 1:02d}/{(i % 27) + 1:02d}", str(1 + i % 2),
               *phone, f"{100 + i:03d}-{i:04d}", "東京都千代田区", f"{i}-1-1", mobile, email]
        digits = "".join(phone)
        exp = [card, f"2026-12-{(i % 28) + 1:02d}", i * 10, SEI[i % 5], MEI[i % 5], SEI_K[i % 5], MEI_K[i % 5],
               f"19{60 + i % 40}-{(i % 12) + 1:02d}-01", "M" if 1 + i % 2 == 1 else "F",
               h(digits) if digits else None, f"{100 + i:03d}{i:04d}", "東京都千代田区", f"{i}-1-1",
               h(mobile) if mobile else None, h(email) if email else None]
        rows.append((raw, exp, None))
    # updates in the same file: card 1 appears again later -> later row wins
    upd = list(rows[0][0])
    upd[2], upd[16] = "999", "NEW@Example.com "
    upd_exp = list(rows[0][1])
    upd_exp[2], upd_exp[14] = 999, h("new@example.com")
    rows[0] = (rows[0][0], None, None)
    rows.append((upd, upd_exp, None))
    # errors (5 / 106 rows < 5%)
    bad = list(rows[1][0]); bad[0] = "900000000000001"                          # 15 digits
    rows.append((bad, None, ("card_number", "PATTERN_MISMATCH")))
    bad = list(rows[2][0]); bad[0] = "9000000000009991"; bad[1] = "2026/13/01"
    rows.append((bad, None, ("last_purchase_date", "INVALID_DATE")))
    bad = list(rows[3][0]); bad[0] = "9000000000009992"; bad[2] = "abc"
    rows.append((bad, None, ("point_balance", "INVALID_INTEGER")))
    bad = list(rows[4][0]); bad[0] = "9000000000009993"; bad[12] = "12-345"
    rows.append((bad, None, ("postal_code", "PATTERN_MISMATCH")))
    bad = list(rows[5][0]); bad[0] = "9000000000009994"; bad[9:12] = ["03", "12", "3"]
    rows.append((bad, None, ("phone_hash", "INVALID_PHONE")))

    out = io.StringIO()
    w = csv.writer(out, lineterminator="\r\n", quoting=csv.QUOTE_MINIMAL)
    w.writerow(CUSTOMER_HEADER)
    for raw, _, _ in rows:
        w.writerow(raw)
    data = out.getvalue().encode("cp932")
    write_bytes(d / "input/CustomerRI_20261217090000.csv", data)
    # The same content delivered as ZIP (deterministic timestamp for reproducible bytes).
    zbuf = io.BytesIO()
    with zipfile.ZipFile(zbuf, "w", zipfile.ZIP_DEFLATED) as z:
        info = zipfile.ZipInfo("CustomerRI_20261217100000.csv", date_time=(2026, 12, 17, 10, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(info, data)
    write_bytes(d / "input/CustomerRI_20261217100000.zip", zbuf.getvalue())

    exp = sorted((e for _, e, _ in rows if e), key=lambda e: e[0])
    write_csv(d / "expected/CustomerRI_20261217090000.target.csv",
              ["card_number", "last_purchase_date", "point_balance", "last_name_kana", "first_name_kana",
               "last_name_kanji", "first_name_kanji", "birth_month", "gender", "phone_hash", "postal_code",
               "address_line1", "address_line2", "mobile_email_hash", "email_hash"], exp)
    write_csv(d / "expected/CustomerRI_20261217090000.errors.csv", ERR_HEADER,
              [[i, e[0], e[1]] for i, (_, _, e) in enumerate(rows, 1) if e])


# =========================================================================== pos_transaction
def pos_line(*, kaiin="9999999999999999", tenpo="001", hinban="0012345", category="101", jan="4901234567890",
             qty=1, tanka=100, amount=100, ymd="20261216", hms="101500", nebiki=0, sb_kaiin=0, genka=60,
             reji=1, kb="40", syohin7="1234567", receipt="0001", raw_amount=None, length=287,
             tenpo_override=None) -> str:
    """Place fields at the SFFS0100-like positions (1-based) in a 287 character record."""
    buf = [" "] * 287

    def put(start, text):
        for i, ch in enumerate(text):
            buf[start - 1 + i] = ch
    put(1, f"{kaiin:<16}")
    put(24, tenpo_override or tenpo)
    put(35, hinban)                     # 35-41 (37-38 = bumon by default)
    put(39, category)                   # overlaps 39-41 like the reference layout
    put(49, f"{jan:<13}")
    put(112, f"{qty:010d}")
    put(122, f"{tanka:09d}")
    put(131, raw_amount if raw_amount is not None else f"{amount:010d}")
    put(141, ymd)
    put(156, hms)
    put(175, f"{nebiki:010d}")
    put(197, str(sb_kaiin))
    put(199, f"{genka:010d}")
    put(219, f"{reji:03d}")
    put(270, kb)
    put(272, syohin7)
    put(284, receipt)
    line = "".join(buf)
    return line[:length] if length < 287 else line


def pos_transaction() -> None:
    d = OUT / "pos_transaction"
    f1 = [  # store 001, two days — valid rows + one exact duplicate
        (pos_line(receipt="0001", amount=300, qty=3, tanka=100), "ok"),
        (pos_line(receipt="0001", jan="4900000000001", syohin7="7654321", amount=150), "ok"),
        (pos_line(receipt="0002", kaiin="1234567890123456", sb_kaiin=1, amount=500, hinban="0058200",
                  category="200"), "ok"),            # product code 0058200 in range -> bumon 45
        (pos_line(receipt="0003", kb="15", syohin7="0987654", amount=80), "ok"),   # cd_syohin = pos 273-276
        (pos_line(receipt="0001", amount=300, qty=3, tanka=100), "dup"),          # exact duplicate of line 1
        (pos_line(receipt="0007", ymd="20261217", reji=2, amount=1000, hinban="0058900", category="900"), "ok"),
    ]
    f2 = [  # store 002
        (pos_line(tenpo="002", receipt="0001", amount=200, qty=2), "ok"),
        (pos_line(tenpo="002", receipt="0002", amount=-100, qty=-1, hms="235959"), "ok"),  # return
    ]
    f3 = [  # store 003 — invalid rows; a batch including this file fails the 1% error-rate check
        (pos_line(tenpo="003", receipt="0001", amount=100), "ok"),
        (pos_line(tenpo="003", receipt="0004", raw_amount="00000ABC00"), ("kg_kaiage", "INVALID_INTEGER")),
        (pos_line(tenpo="003", receipt="0005", ymd="20261232"), ("dt_kaiage_ymd", "INVALID_DATE")),
        (pos_line(tenpo="003", receipt="0006", length=200), (None, "RECORD_LENGTH")),
        (pos_line(tenpo="003", receipt="0003", hms="250000"), ("tm_kaiage_hms", "PATTERN_MISMATCH")),
        (pos_line(tenpo="003", receipt="0008", tenpo_override="0X3"), ("cd_tenpo", "PATTERN_MISMATCH")),
    ]
    for name, lines in (("SFFS0100_001_20261217010000.dat", f1), ("SFFS0100_002_20261217010500.dat", f2),
                        ("SFFS0100_003_20261217011000.dat", f3)):
        write_bytes(d / f"input/{name}", ("\n".join(l for l, _ in lines) + "\n").encode("ascii"))
        write_csv(d / f"expected/{name}.errors.csv", ERR_HEADER,
                  [[i, e[0], e[1]] for i, (_, e) in enumerate(lines, 1) if isinstance(e, tuple)])
    # dm_sales_day expectations for a batch of files 001 + 002 (by hand, duplicate removed):
    write_csv(d / "expected/dm_sales_day.csv",
              ["dt_kaiage_ymd", "cd_tenpo", "cd_bumon", "receipt_count", "item_count", "sales_qty", "sales_amount"],
              [["2026-12-16", "001", "12", 2, 3, 5, 530],     # receipts 0001(x2 items), 0003
               ["2026-12-16", "001", "45", 1, 1, 1, 500],     # receipt 0002
               ["2026-12-16", "002", "12", 2, 2, 1, 100],     # 200 + (-100)
               ["2026-12-17", "001", "48", 1, 1, 1, 1000]])   # receipt 0007 (bumon range -> 48)


def large_pos(n: int) -> None:
    path = OUT / "pos_transaction/generated/SFFS0100_009_20261217020000.dat"
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="ascii", newline="\n") as f:
        for i in range(n):
            f.write(pos_line(tenpo="009", receipt=f"{i % 10000:04d}", reji=1 + i // 10000 % 999,
                             amount=100 + i % 500) + "\n")
    print(f"wrote {n} lines to {path}")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--large", type=int, default=0)
    a = ap.parse_args()
    ms_line_col()
    ms_calendar_tenpo()
    customer_ri()
    pos_transaction()
    if a.large:
        large_pos(a.large)
    print("sample data written to", OUT)


if __name__ == "__main__":
    main()
