# 05. Database design (TiDB)

DDL: `sql/management/001_etl_management.sql`, `sql/ddl/*.sql`, `sql/staging/*.sql` (sinh từ config), `sql/grants/001_roles.sql`. Truy vấn vận hành: `sql/management/900_maintenance.sql`.

Tương thích: TiDB v7.5+/v8.x, gồm `AUTO_RANDOM`, `CLUSTERED`/`NONCLUSTERED` PK, `SHARD_ROW_ID_BITS`, window functions, `INSERT … ON DUPLICATE KEY UPDATE`, `VALUES()`, và `RENAME TABLE` nhiều bảng.

## 1. Management tables (chỉ 4 bảng)

| Bảng | Grain | Vai trò |
|---|---|---|
| `etl_dataset_state` | 1 dòng / dataset | Lease lock, con trỏ snapshot `current_batch_id`, watermark `last_source_ts` |
| `etl_batch_history` | 1 dòng / lần chạy (kể cả SKIPPED) | Status, số dòng, lỗi, liên kết Glue run và SFN execution |
| `etl_file_history` | 1 dòng / (dataset, bucket, key, version_id) | Chống trùng, theo dõi file chưa xử lý |
| `etl_error_detail` | 1 dòng / lỗi dòng (có giới hạn) | Chẩn đoán. **Không lưu giá trị gốc** (có thể là PII) |

`etl_job_master` không được tạo vì job và dataset đã được định nghĩa trong JSON config (single source of truth). Thêm bảng này sẽ tạo ra hai nguồn sự thật.

### 1.1 Các cột chính

- `etl_batch_history`: `batch_id`, `dataset`, `job_name`, `job_run_id`, `execution_id`, `trigger_type`, `status`, `source_bucket/key/version_id` (khi batch chỉ có 1 file), `file_count`, `total_records`, `success_records`, `error_records`, `loaded_records`, `published`, `force_rerun`, `error_code`, `error_message`, `details` (JSON), `started_at`, `ended_at`.
- `etl_file_history`: `dataset`, `bucket`, `s3_key`, `version_id`, `etag`, `size_bytes`, `source_ts`, `status`, `batch_id`, `attempt_count`, `first_seen_at`, `last_seen_at`, `processed_at`.

### 1.2 Status

| Status | Bảng | Ý nghĩa |
|---|---|---|
| PENDING | file | Đã thấy file nhưng chưa nạp |
| RUNNING | batch, file | Đang chạy (nếu bị kẹt quá lâu thì xem 900_maintenance.sql §4) |
| SUCCESS | batch, file | Đã publish |
| FAILED | batch, file | Lỗi; dữ liệu production không bị thay đổi |
| SKIPPED | batch, file | Event trùng, snapshot cũ, hoặc không có file mới / partition mới hơn |

### 1.3 Index, unique, transaction

- `uk_file_version (dataset, bucket, s3_key(512), version_id(255))` dùng để chống trùng. Prefix index đủ cho key S3 dưới 512 ký tự (**[Assumption]** về naming convention).
- `etl_batch_history`: PK `NONCLUSTERED` + `SHARD_ROW_ID_BITS=4` (UUID làm PK, tránh hotspot ghi), index `(dataset, started_at)` và `(dataset, status, started_at)`.
- `etl_error_detail`, `etl_file_history`: PK `AUTO_RANDOM` để phân tán ghi.
- Bảng staging có PK `(batch_id, row_key) CLUSTERED`. `row_key` là SHA-256 nên ghi song song được phân tán.
- Các transaction đều ngắn:
  - Publish SNAPSHOT: UPDATE pointer + INSERT snapshot.
  - Mỗi partition của APPEND: `SELECT … FOR UPDATE` + DELETE + INSERT.
  - Mỗi lần aggregate.
  - UPSERT: mỗi chunk là một statement autocommit (idempotent).
- Lock **không** dùng transaction dài. Thay vào đó là một lease row: `UPDATE … SET lock_owner=? WHERE lock_owner IS NULL OR lock_expires_at < NOW()`.

## 2. Load modes

```mermaid
flowchart LR
  F[file version] --> R[read + RowProcessor]
  R -->|valid| STG[(stg_table<br/>batch_id,row_key)]
  R -->|invalid| ERR[(etl_error_detail<br/>s3 error/)]
  STG --> REC{COUNT/SUM<br/>= expected?}
  REC -- no --> FAIL[FAILED, cleanup]
  REC -- yes --> P{load_mode}
  P -->|SNAPSHOT| S1[tx: move pointer if newer<br/>+ insert table_snapshot]
  P -->|UPSERT| U1[INSERT..SELECT dedup<br/>ON DUPLICATE KEY UPDATE<br/>IF source_ts newer]
  P -->|APPEND+partition| A1[per partition tx:<br/>skip if newer, DELETE, INSERT]
  P -->|FULL_REFRESH| FR[CREATE t__new, INSERT,<br/>RENAME t->t__old, t__new->t]
  S1 & U1 & A1 & FR --> CL[cleanup staging, SUCCESS]
```

Dedupe khi publish: `ROW_NUMBER() OVER (PARTITION BY <keys> ORDER BY source_ts DESC, source_s3_key DESC, row_no DESC) = 1`.

## 3. Các tình huống

| Tình huống | Xử lý | Kết quả |
|---|---|---|
| **Import trùng file** (S3 event gửi 2 lần, người dùng chạy lại) | `etl_file_history` unique theo version → status SUCCESS/SKIPPED → batch SKIPPED, không nạp. Glue `max_concurrent_runs=1` và lease lock ngăn hai lần chạy cùng lúc. | Không duplicate |
| **Upload lại cùng key nhưng nội dung khác** | Versioning tạo `version_id` mới, nên được coi là file mới. SNAPSHOT: nếu cùng timestamp trong tên → `source_ts` bằng nhau → được publish (bản sau thắng). UPSERT: guard `>=`. APPEND partition: thay thế partition. | Phiên bản mới thắng |
| **Partial insert** (lỗi giữa chừng khi stage) | Production chưa bị thay đổi. Batch FAILED, staging của batch bị xoá. Chạy lại thì dùng batch mới. | Không có dữ liệu nửa vời |
| **Lỗi giữa publish UPSERT nhiều chunk** | Các chunk đã commit vẫn đúng (upsert idempotent). Chạy lại sẽ upsert lại toàn bộ và cho cùng kết quả. | Cuối cùng nhất quán |
| **Mất kết nối DB** | Connect được retry 4 lần với exponential backoff (mã 2003/2006/2013/9001-9007…). Statement không retry mù quáng. Job FAILED → SNS → chạy lại. | An toàn khi rerun |
| **Chạy đồng thời** | Glue `max_concurrent_runs=1` (SFN retry `ConcurrentRunsExceeded`). Lease lock (SFN đợi 5 phút × 6 khi gặp `LOCK_NOT_ACQUIRED`). Snapshot pointer có guard `last_source_ts <= ?`. | Tuần tự theo dataset |
| **File đến không theo thứ tự** | SNAPSHOT: file cũ hơn → SKIPPED. UPSERT: `IF(VALUES(source_ts) >= source_ts, …)` theo từng dòng. APPEND: bỏ qua partition có dữ liệu mới hơn. Schedule: xử lý theo `source_ts` tăng dần. | Dữ liệu mới nhất thắng |
| **Spark task retry** | Staging upsert trên `(batch_id,row_key)`; `row_key` xác định từ (key, version, line_no). | Không nhân bản |
| **Staging cleanup** | Xóa theo batch sau publish/failure (`LIMIT 10000` lặp lại). Rác do job bị kill → truy vấn §8 trong `900_maintenance.sql`. | |
| **Snapshot retention** | Giữ `snapshot_retention` (mặc định 3) batch SUCCESS gần nhất, cộng batch đang hiện hành. Rollback = cập nhật `current_batch_id`. | Khôi phục tức thì |
| **Job bị kill** (timeout, OOM) | Batch còn `RUNNING`; lease tự hết hạn (timeout + 15 phút); rerun bình thường. | |

## 4. Bảng nghiệp vụ

| Bảng | Mode | PK | Ghi chú |
|---|---|---|---|
| `ms_line_col_snapshot` + view `ms_line_col` | SNAPSHOT | `(batch_id, cd_bumon, cd_line)` | View join `etl_dataset_state` |
| `ms_calendar_tenpo` | UPSERT | `(dt_eigyo_ymd, cd_tenpo, cd_tenpo_eda)` | |
| `customer_ri` | UPSERT | `card_number` | Index trên `email_hash`, `phone_hash` |
| `tr_journal_pos` | APPEND + partition | `id AUTO_RANDOM` | Index `(dt_kaiage_ymd, cd_tenpo)` |
| `dm_sales_day` | rebuild theo partition | `(dt_kaiage_ymd, cd_tenpo, cd_bumon)` | |

Charset `utf8mb4`, collation `utf8mb4_bin` để so sánh chính xác mã và ký tự tiếng Nhật.

## 5. Quyền DB

| Role | Quyền |
|---|---|
| `etl_migrator` (người hoặc CI) | DDL |
| `etl_loader_role` (Glue) | DML trên `etl_*`, `stg_*` và bảng đích. **Không có DROP/ALTER**. FULL_REFRESH cần thêm CREATE/DROP, nên không dataset mẫu nào dùng mode này. |
| `app_reader_role` | SELECT trên bảng/view nghiệp vụ. `customer_ri` chỉ cấp cho role riêng. |

User được tạo với `REQUIRE SSL`. Password do người tạo, lưu trực tiếp vào Secrets Manager và không đi qua Terraform.
