# 04. Glue job design (common framework + 4 sample jobs)

## 1. Configuration-driven ETL framework

```
src/
├── jobs/
│   ├── python_shell_ingest.py     # Glue Python Shell entry (generic)
│   └── spark_ingest.py            # Glue Spark entry (generic)
├── etl_framework/                 # packaged as dist/etl_framework-<ver>-py3-none-any.whl
│   ├── config.py                  # dataset JSON -> validated dataclasses
│   ├── glue_context.py            # job arguments (--KEY value), tolerant to optional args
│   ├── s3_client.py               # version-pinned reads, error/manifest writes, archive copy
│   ├── file_reader.py             # CSV/TSV/fixed width/Parquet streaming, UTF-8(BOM)/CP932
│   ├── zip_safe.py                # safe ZIP extraction
│   ├── transformer.py             # trim/lpad/rpad/substring/null_if/map/regex/hmac/date
│   ├── validator.py               # RowProcessor, Deduplicator, BatchValidator, row_key
│   ├── schema_manager.py          # SQL types, staging DDL generator
│   ├── sql_builder.py             # staging insert, dedupe select, publish SQL per mode
│   ├── tidb_client.py             # PyMySQL, TLS verify, connect retry, transactions
│   ├── loader.py                  # stage -> reconcile -> publish -> cleanup
│   ├── batch_manager.py           # lease lock, file history, batch status, error detail
│   ├── pipeline.py                # runtime-independent orchestration
│   ├── python_stager.py           # staging for Python Shell (streaming)
│   ├── spark/partition.py         # executor functions (pure Python, unit tested)
│   ├── spark/stager.py            # staging for Spark (raw bytes, mapPartitions)
│   ├── runner.py                  # bootstrap: args, config, secrets, CA, clients
│   ├── logger.py                  # JSON logs, secret redaction
│   ├── exceptions.py              # error codes ([CODE] prefix in messages)
│   └── custom/                    # dataset plugins (only when config cannot express a rule)
└── config/
    ├── dataset.schema.json        # editor/CI aid
    └── datasets/*.json            # one file per dataset
```

### 1.1 Một logic cho hai runtime

`RowProcessor.process(row_no, fields)` là điểm áp dụng mọi rule cấp cell theo thứ tự sau:

1. Kiểm tra số cột (delimited) hoặc độ dài record (fixed width).
2. Lấy giá trị: `index` (delimited) hoặc `start/width` (fixed width).
3. `null_values` → NULL. Áp các transform chuỗi theo thứ tự trong config. Nếu kết quả rỗng → NULL. Sau đó áp `default`.
4. `required`, sau đó `length` / `pattern` (kiểm tra trên giá trị **sau** transform).
5. Convert kiểu: int (chỉ chấp nhận chữ số ASCII), decimal (kiểm tra scale/precision), date/timestamp (`strptime`).
6. Transform cần giá trị đã có kiểu (`date_trunc_month`).
7. Plugin `row_hook` (dẫn xuất cột, rule nghiệp vụ). Hook chỉ được gọi khi dòng chưa có lỗi nào.

Python Shell gọi hàm này theo dạng streaming. Spark gọi trong `mapPartitions`. Unit test chạy cùng code mà không cần Spark (`tests/unit/test_spark_partition.py` so sánh kết quả hai đường).

**Trade-off:** chạy Python row-by-row trong executor chậm hơn Spark native expression. Đổi lại, chỉ có một implementation duy nhất và test được 100% trên máy local. Ở mức Large (1 GB × 1.000 file/ngày) nên benchmark lại; nếu cần thì chuyển rule sang native expression hoặc dùng `IMPORT INTO` (xem Known limitations trong README).

### 1.2 Dataset config (rút gọn)

```json
{
  "dataset": "ms_line_col",
  "source": {"prefix": "raw/ms_line_col/", "file_pattern": "^raw/ms_line_col/MS_LINE_COL_(?P<ts>[0-9]{14})\\.tsv$",
             "source_ts_format": "%Y%m%d%H%M%S", "format": "delimited", "encoding": "utf-8",
             "delimiter": "\t", "quotechar": "", "header": false, "expected_columns": 8},
  "target": {"table": "ms_line_col", "load_mode": "SNAPSHOT", "primary_key": ["cd_bumon", "cd_line"]},
  "columns": [
    {"name": "cd_line", "index": 0, "required": true, "length": 6, "pattern": "^0{3}[0-9]{3}$",
     "transforms": [{"op": "trim"}, {"op": "lpad", "length": 6, "char": "0"}], "sql_type": "CHAR(6)"}
  ],
  "dedupe": {"keep": "last", "on_duplicate": "error"},
  "validation": {"max_error_rate": 0.0},
  "runtime": {"type": "python_shell", "max_capacity": 0.0625, "timeout_minutes": 30},
  "trigger": {"type": "event", "suffixes": [".tsv"]}
}
```

Config được validate (`config.parse_config`) trong unit test/CI và ở đầu mỗi lần job chạy. Các lỗi bị bắt gồm: key lạ, identifier không hợp lệ, load mode, PK không phải cột, cột metadata bị dùng trùng tên, regex sai, date thiếu format, ZIP chạy trên Python Shell, cấu hình HMAC không khớp…

### 1.3 Metadata

| Cột | Staging | Target | Nguồn |
|---|---|---|---|
| `batch_id` | ✅ | ✅ | UUID mỗi lần chạy |
| `run_id` | | ✅ | Glue JobRunId |
| `row_key` | ✅ PK | | SHA-256(source key, version, row_no): giống nhau khi retry |
| `row_no` | ✅ | | Số thứ tự record trong file |
| `source_s3_key`, `source_version_id` | ✅ | ✅ | S3 |
| `source_file_name` | | ✅ | `SUBSTRING_INDEX(key,'/',-1)` |
| `source_ts` | ✅ | ✅ | Timestamp trong tên file (hoặc S3 LastModified, JST) |
| `processing_date_time` | | ✅ | Thời điểm publish (JST) |
| `created_at`, `updated_at` | | ✅ | DB default / upsert |

### 1.4 Glue job parameters

| Argument | Non-overridable | Mô tả |
|---|---|---|
| `--DATASET` | ✅ | Tên dataset |
| `--CONFIG_URI` | ✅ | `s3://<etl>/config/datasets/` |
| `--DATA_BUCKET` | ✅ | Data bucket |
| `--SECRET_ID` | ✅ | Secret TiDB |
| `--HMAC_SECRET_ID` | ✅ | Secret HMAC (`none` nếu không dùng) |
| `--TIDB_CA_URI` | ✅ | CA PEM trên S3 (`none` = trust store) |
| `--TIDB_TLS` | ✅ | Chỉ có khi `tidb_tls = false` (chỉ dev cho phép). Không có = bắt buộc TLS |
| `--S3_KEY`, `--S3_VERSION_ID` | | Event: object version cần nạp |
| `--TRIGGER` | | `event` / `schedule` / `manual` |
| `--FORCE_RERUN` | | `true`: nạp lại version đã SUCCESS |
| `--SFN_EXECUTION_ID` | | Execution ARN (traceability) |
| `--LOCK_TTL_MINUTES` | | Lease = timeout + 15 phút |
| `--MAX_FILES` | | Giới hạn số file cho một lần chạy theo schedule |
| `--extra-py-files` | | Wheels trên `s3://<etl>/libraries/` |

## 2. Sample jobs

### Job 01: MS_LINE_COL (ライン マスタ)

| Mục | Nội dung |
|---|---|
| Reference | `UAT_POS_MS_LINE_COL_TO_RDS.py` |
| Input | `raw/ms_line_col/MS_LINE_COL_YYYYMMDDHHMMSS.tsv`, UTF-8 (có thể có BOM), TAB, không header, 8 cột |
| Runtime | Python Shell 0.0625 DPU |
| Load | **SNAPSHOT**: `stg_ms_line_col` → `ms_line_col_snapshot` (theo batch) + chuyển `current_batch_id`; view `ms_line_col` |
| Rule | LPAD 6 cho `cd_line`/`cd_bumon`, kèm pattern đảm bảo giá trị gốc ≤ 3 / ≤ 2 chữ số; `nm_line` bắt buộc; timestamp `%Y-%m-%d %H:%M:%S` **[Assumption]** |
| Chất lượng | `max_error_rate = 0`, duplicate key = lỗi. Chỉ cần một dòng lỗi là cả file bị từ chối, **snapshot cũ được giữ nguyên** |
| Out-of-order | File có timestamp cũ hơn snapshot đã publish → SKIPPED (guard ở cả bước pre-check lẫn lúc publish) |
| Config / SQL | `src/config/datasets/ms_line_col.json`, `sql/ddl/010_ms_line_col.sql`, `sql/staging/stg_ms_line_col.sql`, `sql/merge/ms_line_col.sql` |
| Sample | `sample_data/ms_line_col/input/*.tsv`, `expected/*.csv` |
| Business assumption | Giữ đủ 8 cột. Source cũ định nghĩa `TRANSFORM_SQL_01` chỉ với 5 cột nhưng không gọi tới. **[Confirm]** |

### Job 02: MS_CALENDAR_TENPO (店舗カレンダー)

| Mục | Nội dung |
|---|---|
| Reference | `STG_POS_MS_CALENDAR_TENPO_TO_RDS.py` |
| Input | `raw/ms_calendar_tenpo/MS_CALENDAR_TENPO_YYYYMMDDHHMMSS.csv`, CP932, `,`, không header, 14 cột |
| Runtime | **Python Shell** (master vài nghìn dòng; Spark tối thiểu 2 DPU = gấp 32 lần DPU) |
| Load | **UPSERT** theo PK `(dt_eigyo_ymd, cd_tenpo, cd_tenpo_eda)`, bảo vệ bằng `source_ts` |
| Rule | `yyyyMMdd` → DATE, LPAD 5 `cd_tenpo`, `cd_tenpo_eda` NULL → `00`, `kb_kyuten` ∈ {0,1}, `cd_youbi` 1–7, `"NULL"`/`""` → NULL |
| Chất lượng | `max_error_rate = 0.2` (sample: 5/25 dòng lỗi được chấp nhận và ghi vào `etl_error_detail`) **[Confirm ngưỡng]** |

### Job 03: CUSTOMER_RI (会員)

| Mục | Nội dung |
|---|---|
| Reference | `CUSTOMER_RI_CSV.py`, `CUSTOMER_RI_ZIP.py`, `CUSTOMER_RI_ALL.py` |
| Input | `raw/customer_ri/CustomerRI_YYYYMMDDHHMMSS.(csv|zip)`, CP932, header, 17 cột (layout `CUSTOMER_RI_CSV`) **[Assumption]** |
| Runtime | Spark (Glue 6.0, G.1X × 2) |
| ZIP | `compression: auto`. Giới hạn: ≤ 10 entry, ≤ 2 GiB/entry, ≤ 4 GiB tổng, tỷ lệ nén ≤ 100, chỉ nhận `.csv`. Chặn traversal, symlink, ZIP lồng nhau và entry mã hóa. File giải nén được đặt tên mới và đưa lên `temp/` |
| PII | email/mobile email → HMAC-SHA256 (lower + trim). Phone (3 cột) → chuỗi chữ số → HMAC (plugin). Ngày sinh → tháng. Tên và địa chỉ giữ nguyên **[Confirm]**. Cột `pii` không bao giờ xuất hiện trong log hay `etl_error_detail` |
| Load | UPSERT theo `card_number`, dedupe bằng cách giữ bản mới nhất (source_ts, key, row_no), chia chunk theo CRC32 (50k dòng/chunk) |
| Idempotent | `(batch_id,row_key)` + `ON DUPLICATE KEY` ở staging; upsert theo `source_ts` |

### Job 04: POS_TRANSACTION (ジャーナル)

| Mục | Nội dung |
|---|---|
| Reference | `IO_TR_JOURNAL_POS_D_010.py`, `POS_DM_DAY_BUMON.py`, `POS_DM_DAY_TANPIN.py` |
| Input | `raw/pos_transaction/SFFS0100_<tenpo>_YYYYMMDDHHMMSS.dat`, fixed width 287, ASCII, nhiều file |
| Runtime | Spark Glue 6.0 **Flex**, schedule mỗi giờ (phút 15, JST) |
| Load | **APPEND + replace partition** `(dt_kaiage_ymd, cd_tenpo)`: mỗi partition là một transaction gồm DELETE + INSERT. Bỏ qua partition nếu bảng đang có `source_ts` mới hơn |
| Rule | Vị trí cột giống reference. Mapping bumon theo dải mã hàng. Mã sản phẩm theo class 10–30. `9999…` → NULL. Kiểm tra giờ `HHMMSS`. Kiểm tra dấu số lượng/số tiền |
| Dedupe | 9 cột (7 cột của reference + `tm_kaiage_hms`, `cd_jan`) |
| Đối soát | COUNT và SUM(`kg_kaiage`, `ct_kaiage`) giữa dữ liệu đọc được và staging |
| Aggregate | `dm_sales_day` (ngày × cửa hàng × bumon: số khách, số dòng, số lượng, số tiền, giảm giá, giá vốn), được tính lại cho mỗi partition đã publish |

**Business assumptions (Job 04):**

1. Một file chứa **đầy đủ** journal của cửa hàng cho những ngày có mặt trong file. Gửi lại file đã sửa = thay thế partition.
2. Không JOIN master sản phẩm/danh mục lúc nạp (khác với reference). Tên sẽ do view hoặc consumer tra cứu.
3. Số khách = số cặp (register, receipt) khác nhau. Hàng trả lại (số lượng âm) được cộng âm.
4. `sb_tokubai` (cố định là 0 trong reference) được bỏ.
5. Toàn bộ SQL `POS_DM_DAY_*` (tuần, cùng kỳ năm trước, lịch kinh doanh) nằm ngoài phạm vi sample.

### Expected outputs và error test cases

| Dataset | File | Kết quả mong đợi |
|---|---|---|
| ms_line_col | `MS_LINE_COL_20261217090000.tsv` (BOM, tiếng Nhật, NULL) | SUCCESS, 4 dòng (`expected/*.target.csv`) |
| ms_line_col | `MS_LINE_COL_20261217100000.tsv` | FAILED `DATA_QUALITY_ERROR`. Lỗi: DUPLICATE_KEY, REQUIRED, PATTERN_MISMATCH, INVALID_TIMESTAMP, COLUMN_COUNT. Snapshot cũ được giữ |
| ms_calendar_tenpo | `MS_CALENDAR_TENPO_20261217090000.csv` (CP932) | SUCCESS, 20 dòng hợp lệ (1 duplicate, bản sau thắng → "雨"), 5 dòng lỗi |
| customer_ri | `.csv` và `.zip` (cùng nội dung) | SUCCESS, 100 card, 5 dòng lỗi, email/phone được hash |
| pos_transaction | `SFFS0100_001_*.dat` + `SFFS0100_002_*.dat` | SUCCESS, 7 dòng sau dedupe, `dm_sales_day` 4 dòng |
| pos_transaction | thêm `SFFS0100_003_*.dat` | FAILED (5/6 dòng lỗi > 1%) |

## 3. Cách chạy

- Local (không cần AWS): `./scripts/test.sh`.
- Local với TiDB thật: xem `docs/08_deployment_guide.md` §6.
- Trên AWS: `aws stepfunctions start-execution` (xem README §7).
