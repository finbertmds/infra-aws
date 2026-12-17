# 01. Phân tích source code tham khảo (Existing reference implementation)

- Reference directory (READ ONLY): `C:\Users\RIKKEI\Documents\projects\35Airbyte_AirFlow\glue`
- Ngày phân tích: 2026-12-17
- Phạm vi: toàn bộ `*.py` ở thư mục gốc (20 file) và PoC `tidb/` (chỉ tham khảo).
- Không có file nào trong reference directory bị sửa, tạo mới hay được thực thi.

> Ký hiệu: **[Existing]** = hiện trạng của source cũ, **[New]** = quyết định cho hệ thống mới,
> **[Assumption]** = giả định, **[Confirm]** = cần xác nhận với business.

## 1. Inventory Glue Job

| # | File | Dòng | Phân loại | Runtime | Input | Output | Load strategy [Existing] |
|---|---|---|---|---|---|---|---|
| 1 | `UAT_POS_MS_LINE_COL_TO_RDS.py` | 98 | File ingestion / Master | Spark | S3 TSV UTF-8, no header, 8 cột | PostgreSQL (RDS) | Spark JDBC `mode("overwrite")` |
| 2 | `STG_POS_MS_CALENDAR_TENPO_TO_RDS.py` | 78 | File ingestion / Master | Spark | S3 CSV MS932, no header, 14 cột, `yyyyMMdd` | PostgreSQL (RDS) | Spark JDBC `overwrite` |
| 3 | `IDPOS_CTP_MSC_MEMBER.py` | 134 | File ingestion / Master | Spark | `TD_MEMBER.csv` UTF-8, ~80 cột | Redshift | `merge_remove_duplicates_redshift` (key `no_jitsu_card`) |
| 4 | `CUSTOMER_RI_CSV.py` | 133 | File ingestion / Customer | Spark | CSV MS932 header, 17 cột (path cố định) | Redshift | append |
| 5 | `CUSTOMER_RI_ZIP.py` | 136 | File ingestion / Customer | Spark | `tmp/*.csv` (đã giải nén ở nơi khác), 19 cột | Redshift | append |
| 6 | `CUSTOMER_RI_ALL.py` | 196 | File ingestion / Customer | Spark | `*/*/*.csv`, 49 cột | Redshift | append |
| 7 | `JTMT004.py` | 77 | File ingestion / Transaction | Spark | CSV MS932 (`atp_trade_credit_log`) | Redshift | TRUNCATE rồi merge |
| 8 | `IO_TR_JOURNAL_POS_D_010.py` | 324 | Transaction | Python Shell | Fixed width `SFFS0100.DAT` 287 byte/dòng | Redshift | COPY → staging → `INSERT … WHERE NOT EXISTS` |
| 9 | `POS_DM_DAY_BUMON.py` | 1136 | Aggregation | Python Shell | Bảng Redshift | Redshift DM | DELETE + INSERT (SQL lớn) |
| 10 | `POS_DM_DAY_TANPIN.py` | 1453 | Aggregation | Python Shell | Bảng Redshift | Redshift DM | UPDATE nguồn + DELETE + INSERT |
| 11 | `JSDM001.py` | 49 | DB synchronization | Spark (Glue Studio) | Redshift query | Redshift | `preactions: delete` + load, DQ `RowCount > 0` |
| 12 | `idpos_etl_dynamic_unload.py` | 649 | Data export | Spark | Redshift | S3 CSV/Parquet | UNLOAD theo day/week/month |
| 13 | `EXPORT_MASTER_DATA.py` | 182 | Data export | Spark | Redshift | S3 CSV | copy giữa bucket |
| 14 | `EXPORT_MASTER_DATA_EXCEL.py` | 200 | Data export | Spark + pandas | Redshift | S3 Excel | n/a |
| 15 | `UNLOAD_TO_S3.py` | 53 | Data export | Python Shell | Redshift | S3 | UNLOAD |
| 16 | `UNLOAD_STL_QUERY.py` | 77 | Utility | Python Shell | Redshift system tables | S3 | UNLOAD |
| 17 | `CSV_TO_EXCEL_MASTER.py` | 44 | Utility | Python Shell + pandas | S3 CSV | S3 Excel | n/a |
| 18 | `UTILITY_CONVERT_PARQUEST_2_DELTALAKE.py` | 119 | Utility | Spark + Delta | S3 Parquet | S3 Delta | n/a |
| — | `tidb/` (PoC) | ~250 | File ingestion | Python Shell | TSV `ms_line_col` | TiDB | snapshot + publish pointer |

- `ID-POS_DWH_2_RDS.py` được nêu trong yêu cầu nhưng **không tồn tại** trong reference directory, nên không phân tích được.
- `bash.exe.stackdump` không phải source code và được bỏ qua.

## 2. Dependency

| Dependency | Trạng thái | Ghi chú |
|---|---|---|
| `POS_Utilities` (`load_files`, `generate_schema`, `transform_data`, `insert_*_redshift*`, `merge_remove_duplicates_redshift`) | **Không có** trong thư mục | Chưa biết cách xử lý NULL, date format, dòng lỗi và dedupe. Không suy đoán implementation. |
| `POS_DM_Utilities` (`log_write`, `db_conn`, `execute`, `execute_many`) | **Không có** | `db_conn(connection_name)` có lẽ đọc Glue Connection rồi dùng `redshift_connector`. |
| `validate_redshift` (`truncate_redshift`, `load_files_with_date_handling`) | **Không có** | Được JTMT004 dùng. |
| `COM_FNC_001` (`log_write`) | **Không có** | Được EXPORT_* dùng. |
| `awsglue`, `pyspark` | Glue runtime | — |
| `boto3` | Glue runtime | — |
| `pandas` | Glue runtime (Python Shell analytics) | Chỉ các job Excel dùng. |
| `redshift_connector`, `pytz`, `dateutil`, `delta` | Phải cài thêm | Không dùng trong hệ thống mới. |

## 3. Phân tích theo khía cạnh

### 3.1 Input, file format, encoding, schema

- Schema được khai báo bằng chuỗi DDL (`table_schema`) trong `table_config`, kèm `options` (header/encoding/delimiter).
- Encoding gặp trong source cũ: UTF-8 (MS_LINE_COL, MEMBER) và MS932/CP932 (CALENDAR, CUSTOMER_RI_CSV, JTMT004).
- Format: TSV, CSV và fixed width (SFFS0100, 287 byte, cắt bằng `SUBSTRING` trong SQL).
- `CUSTOMER_RI_*` có ba layout khác nhau: 17, 19 và 49 cột. Như vậy contract của file không ổn định.
- **[New]** Mỗi dataset có một config JSON ghi rõ encoding, delimiter, số cột, vị trí cột và kiểu dữ liệu. Config được validate trước khi job chạy.

### 3.2 Transformation và business SQL

| Rule | Nguồn | [New] |
|---|---|---|
| `LPAD(cd_line,6,'0')`, `LPAD(cd_bumon,6,'0')` | MS_LINE_COL | Transform `lpad` 6. DDL sửa thành `CHAR(6)`; bản cũ khai báo `CHAR(3)`/`CHAR(2)` nên mâu thuẫn. |
| `LPAD(cd_tenpo,5,'0')` | CALENDAR | `lpad` 5, cột vẫn là `VARCHAR(6)` |
| `yyyyMMdd → DATE` | CALENDAR | type `date` + format `%Y%m%d` |
| `COALESCE(DATE_FORMAT(_c9,'yyyy-MM-01'))` (sinh nhật → tháng) | CUSTOMER_RI_ALL | `date_trunc_month` (tối thiểu hóa PII) |
| Mapping `cd_bumon` theo dải mã hàng 0058195-0058231 → 45, … → 48 | IO_TR_JOURNAL | plugin `pos_transaction.derive_bumon` |
| `cd_syohin`: class 10–30 → pos 273-276, khác → 272-278 | IO_TR_JOURNAL | plugin `derive_syohin` |
| `no_kaiin = '9999999999999999' → NULL` | IO_TR_JOURNAL | `null_if` |
| Chống trùng `NOT EXISTS` theo 7 cột | IO_TR_JOURNAL | dedupe keys + replace partition |
| SQL DM ngày/tuần (1.000+ dòng) | POS_DM_DAY_* | **Không port.** Chỉ làm một aggregate đại diện là `dm_sales_day`. |

### 3.3 Database connection, security

- Code cũ lấy credential bằng `glueContext.extract_jdbc_conf(connection_name)`, nghĩa là user/password nằm trong Glue Connection. Sau đó truyền vào Spark JDBC.
- `UNLOAD_TO_S3.py` và `UNLOAD_STL_QUERY.py` **hardcode IAM role ARN có AWS Account ID**.
- `CUSTOMER_RI_*` và `JSDM001` hardcode tên bucket/connection production.
- Theo README của PoC, `ID-POS_DWH_2_RDS.py` có chứa password trực tiếp. File này không có trong thư mục nên chưa kiểm chứng được. **[Confirm]** Nếu file vẫn còn ở nơi khác, cần thu hồi và đổi password đó.
- Không thấy cấu hình TLS cho kết nối DB.
- PII (tên, điện thoại, email, địa chỉ) được ghi plaintext. `hashlib`/`hmac` được import nhưng không dùng.
- **[New]** Credential nằm trong Secrets Manager (KMS). TLS bật mặc định và verify cả CA lẫn hostname. PII được băm HMAC. Không copy bất kỳ giá trị nào từ source cũ.

### 3.4 Error handling, logging

- Lỗi chỉ được `print`/`log_write` rồi `raise`. Không có lịch sử batch, chi tiết lỗi theo dòng hay notification.
- `job.commit()` nằm trong `finally`, nên Job Bookmark vẫn được commit khi job lỗi. Một số job còn không gọi `job.init`.
- `IO_TR_JOURNAL` có rollback nhưng các bước COPY/DDL nằm trong cùng phiên, nên không rõ phạm vi transaction.
- Log in SQL (có thể chứa giá trị) và IAM role.
- **[New]** Có `etl_batch_history`, `etl_file_history` và `etl_error_detail`. Log là JSON và không ghi giá trị dữ liệu. SNS nhận thông báo từ Step Functions, từ Glue State Change và từ alarm.

### 3.5 Load strategy, idempotency, consistency

| Vấn đề [Existing] | Ảnh hưởng | [New] |
|---|---|---|
| JDBC `overwrite`: drop rồi create bảng | Mất DDL, index và grant. Nếu lỗi giữa chừng thì bảng bị rỗng. | Staging rồi mới publish (snapshot pointer, upsert hoặc partition replace) |
| TRUNCATE rồi MERGE ở hai bước | Lỗi sau TRUNCATE làm mất dữ liệu | Publish trong transaction hoặc idempotent |
| Wildcard đọc lại toàn bộ lịch sử rồi append | Chạy lại sinh duplicate | `etl_file_history` unique theo `(bucket,key,version_id)` |
| Ngày xử lý lấy từ `now()` | Không rerun được ngày cũ | `source_ts` lấy từ tên file, kèm `--FORCE_RERUN` |
| UPDATE bảng nguồn (`RPAD cd_syohin`) | Side effect lên dữ liệu nguồn | Không bao giờ sửa dữ liệu nguồn |
| Thiếu dấu phẩy trong schema (`CHAR(1)` ở CUSTOMER_RI_ALL) | Job lỗi khi parse schema | Config được validate trong CI và unit test |
| Job "ZIP" không đọc ZIP | Phụ thuộc bước giải nén thủ công | `zip_safe` có kiểm tra traversal, zip bomb và extension |

### 3.6 Performance

- Spark được dùng cho cả master rất nhỏ, nên chi phí tối thiểu cao (2 worker × 1 phút).
- Không giới hạn `numPartitions`/`batchsize` khi ghi JDBC.
- `POS_DM_*` dồn toàn bộ tính toán vào SQL trên DWH. Cách này phù hợp với Redshift (MPP) nhưng cần benchmark lại nếu chuyển sang TiDB.

### 3.7 Maintainability

- Mỗi dataset là một script copy-paste. `spark_sql_query` lặp ở ba file.
- Code do Glue Studio sinh ra (JSDM001) có tên node dài và hardcode.
- Business SQL được ghép bằng f-string, không test được.

## 4. Logic tái sử dụng cho hệ thống mới

| Ý tưởng | Áp dụng ở |
|---|---|
| `table_config` (format, options, schema) | `src/config/datasets/*.json` |
| Quy tắc LPAD, CP932, `yyyyMMdd` | Config `ms_line_col`, `ms_calendar_tenpo` |
| Parse fixed width theo vị trí + rule bumon/syohin/kaiin | `pos_transaction.json` + plugin |
| DQ `RowCount > 0` | `validation.min_rows`, `reject_empty_file` |
| `DateRangeCalculator` + `FIXED_DATE` | Tham số `--RUN_DATE` / `--FORCE_RERUN` (rerun) |
| PoC tidb: S3 version-id, publish pointer, TLS verify, test SQLite | `etl_dataset_state.current_batch_id`, `etl_file_history` |

## 5. Không đưa vào hệ thống mới

- Đích Redshift/RDS, export Excel, Delta Lake, UNLOAD. Đây là các luồng ngoài phạm vi "S3 → TiDB".
- Toàn bộ SQL DM của `POS_DM_DAY_BUMON/TANPIN`. Lý do: SQL quá lớn và phụ thuộc master `MS_CALENDAR`/`MS_SYOHIN`/`DM_MDBUNRUI` mà hệ thống mới chưa có. **[Confirm]** Cần làm rõ scope và yêu cầu hiệu năng trước khi port.
- JOIN master khi insert journal (`MS_SYOHIN`, `DM_MDBUNRUI`). Hệ thống mới chỉ lưu mã, việc tra cứu tên sẽ do view/consumer đảm nhận. **[Assumption]**
