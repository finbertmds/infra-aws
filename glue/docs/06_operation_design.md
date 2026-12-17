# 06. Operation design

## 1. Monitoring

| Tín hiệu | Nguồn | Hành động |
|---|---|---|
| Workflow fail | SFN Catch → SNS (dataset, key, execution, error) | Xem `etl_batch_history` và log Glue |
| Glue job FAILED/TIMEOUT/ERROR | EventBridge `Glue Job State Change` (prefix job của project) → SNS | Bắt cả các lần chạy thủ công không qua SFN |
| SFN `ExecutionsFailed/TimedOut/Throttled/Aborted` > 0 | CloudWatch alarm → SNS | |
| EventBridge rule `FailedInvocations` > 0 | Alarm theo từng rule → SNS | Trigger không tới được SFN: replay từ DLQ |
| DLQ có message | Alarm `ApproximateNumberOfMessagesVisible` > 0 | Replay |
| File chưa được xử lý | `900_maintenance.sql` §3 (PENDING/RUNNING/FAILED > 2h) | Có thể tạo một Glue job "watchdog" chạy hằng ngày (hạng mục sau) |

Log:

- Glue Spark → `/aws-glue/jobs/<prefix>` (KMS, retention theo env).
- Python Shell → `/aws-glue/python-jobs/*`.
- SFN → `/aws/vendedlogs/states/<prefix>-ingest` (level ERROR, không ghi execution data).
- Log là JSON gồm `dataset`, `batch_id`, `job_run_id`, `msg` và counts. Không có giá trị dòng, password hay token.

## 2. Troubleshooting

| Triệu chứng | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `[CONFIG_ERROR]` | Config JSON sai hoặc thiếu file trên S3 | Chạy `pytest tests/unit/test_config.py`, deploy lại |
| `[INPUT_CONTRACT_ERROR] key does not match` | Tên file sai convention | Yêu cầu bên gửi sửa tên và upload lại |
| `[INPUT_CONTRACT_ERROR] not valid cp932` | Sai encoding | Liên hệ bên gửi |
| `[UNSAFE_ARCHIVE]` | ZIP vi phạm giới hạn | Kiểm tra file; nếu hợp lệ thì nới `source.zip` |
| `[DATA_QUALITY_ERROR] error rate` | Quá nhiều dòng lỗi | `etl_error_detail` + `s3://<data>/error/<dataset>/<batch_id>/errors.jsonl` |
| `[DATA_QUALITY_ERROR] staged row count` | Mất dòng khi ghi (hiếm) | Chạy lại; nếu tái diễn thì kiểm tra TiDB |
| `[LOCK_NOT_ACQUIRED]` | Có run khác đang giữ lease | SFN tự đợi và retry; lease kẹt → `900_maintenance.sql` §5 |
| `[DATABASE_ERROR] cannot connect` | SG/PrivateLink/DNS/TLS/credential | `03_network_design.md` §6 |
| Glue timeout khi gọi AWS API | Thiếu interface endpoint | Thêm vào `interface_endpoints` |
| `Glue.ConcurrentRunsExceededException` nhiều lần | Burst file | Bình thường (SFN retry). Nếu kéo dài thì chuyển dataset sang schedule |

## 3. Recovery procedure

1. **Rerun một file** (sau khi sửa nguyên nhân):
   ```powershell
   aws stepfunctions start-execution --state-machine-arn <arn> --input file://rerun.json
   ```
   `rerun.json`:
   ```json
   {"dataset":"ms_calendar_tenpo","job_name":"dataint-prd-ms-calendar-tenpo",
    "s3_key":"raw/ms_calendar_tenpo/MS_CALENDAR_TENPO_20261217090000.csv",
    "s3_version_id":"<version>","trigger":"manual","force_rerun":"false"}
   ```
   Dùng `force_rerun: "true"` khi file đã SUCCESS nhưng vẫn muốn nạp lại.
2. **Replay DLQ**: đọc message (là event gốc của S3 hoặc input của Scheduler), rồi start execution với input tương ứng, sau đó xoá message.
3. **Rollback master SNAPSHOT**: `UPDATE etl_dataset_state SET current_batch_id = '<batch cũ>' WHERE dataset='ms_line_col'`. Chỉ làm được trong phạm vi retention.
4. **Nạp lại một ngày POS**: upload lại file (tạo version mới) hoặc chạy theo schedule với `force_rerun=true`. Các partition sẽ được thay thế.
5. **Batch kẹt RUNNING**: xác nhận trên Glue console rằng run đã dừng, rồi chạy `900_maintenance.sql` §4.
6. **Disaster**: S3 có versioning và bucket archive (7 năm). TiDB dùng backup/PITR của TiDB Cloud. Nạp lại từ `archive/` hoặc `raw/` theo thứ tự `source_ts`.

## 4. Thêm dataset mới (cùng pattern)

1. Viết `src/config/datasets/<dataset>.json` (copy từ dataset gần giống nhất).
2. Thêm DDL bảng đích `sql/ddl/0x0_<dataset>.sql`, gồm các cột metadata (xem 05 §4).
3. `.\scripts\generate-sample-data.ps1` (chạy `render_sql`) để sinh `sql/staging/stg_<table>.sql` và `sql/merge/<dataset>.sql`.
4. Thêm sample và expected vào `sample_data/<dataset>/`, kèm test trong `tests/unit/test_datasets.py`.
5. Nếu có rule không biểu diễn được bằng config → viết plugin `src/etl_framework/custom/<name>.py` (`row_hook`, `post_publish`).
6. Chạy DDL trên TiDB (migrator), rồi cấp quyền cho `etl_loader_role`.
7. `.\scripts\deploy.ps1 -Environment dev`: Terraform tự tạo job, trigger và IAM prefix.

## 5. Vận hành định kỳ

| Tần suất | Việc |
|---|---|
| Hằng ngày | Xem alert; truy vấn file chưa xử lý |
| Hằng tuần | Kiểm tra DLQ, batch RUNNING kẹt, xu hướng error rate |
| Hằng tháng | Chi phí (Cost Explorer theo tag `Project`), dung lượng TiDB, retention `etl_error_detail` |
| Theo quý | Rotate password DB / HMAC key¹, cập nhật Glue version, review IAM |

¹ Rotate HMAC key sẽ làm thay đổi giá trị hash. Cần kế hoạch re-hash hoặc giữ key cũ để tra cứu (**[Confirm]** chính sách).
