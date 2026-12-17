# PLAN — S3 → AWS Glue → TiDB Data Integration (Greenfield)

Trạng thái: **Approved 2026-12-17**. Tài liệu này ghi lại plan đã duyệt và các quyết định
được chốt trong lúc implementation.

## 1. Phạm vi

- Hệ thống mới, độc lập với reference directory
  (`C:\Users\RIKKEI\Documents\projects\35Airbyte_AirFlow\glue` — READ ONLY, chỉ dùng tham khảo).
- Output: `C:\Users\RIKKEI\Documents\test\infra-aws\glue`.
- Không `terraform apply`, không tạo AWS resource thật, không kết nối database thật.

## 2. Quyết định đã chốt (default của các open question)

| # | Chủ đề | Quyết định |
|---|---|---|
| 1 | Region | `ap-northeast-1`. TiDB lab hiện có (`infra-aws/tidb`, ap-southeast-2) **không** dùng trực tiếp; phương án self-hosted được mô tả trong `docs/03_network_design.md`. |
| 2 | TiDB | TiDB Cloud Dedicated qua AWS PrivateLink (Terraform hỗ trợ optional endpoint). Self-hosted = CIDR/SG rule. |
| 3 | PII (CUSTOMER_RI) | email/phone → HMAC-SHA256 (key trong Secrets Manager); birthday rút gọn về tháng; tên/địa chỉ giữ nguyên nhưng không log và không ghi vào `etl_error_detail`. |
| 4 | Job 04 input | Fixed-width ASCII (dựa trên layout SFFS0100), nhiều file, schedule-driven. |
| 5 | VPC | Module hỗ trợ cả existing VPC và tạo mới (`create_vpc`). `dev` example dùng VPC mới. |
| 6 | README gốc `infra-aws/README.md` | **Không sửa** (chưa có xác nhận). |
| 7 | Local tooling | `.venv` trong `glue/` cho pytest. tflint/checkov không cài. |

## 3. Runtime (đã verify docs 2026-12-17)

| Runtime | Version | Lý do |
|---|---|---|
| Glue Python Shell | Python 3.9, 0.0625 / 1 DPU | Master nhỏ, chi phí thấp nhất. Code core phải tương thích Python 3.9. |
| Glue Spark | **Glue 6.0** (Spark 4.1.1, Python 3.13, Java 17) | Đơn giá Tokyo $0.308/DPU-h (Glue ≤5.x: $0.44). Có thể đổi `glue_version = "5.1"` bằng biến. |

## 4. Kiến trúc

```
External → S3 raw/<dataset>/ → EventBridge rule (per dataset) ─┐
                    EventBridge Scheduler (per dataset) ───────┤→ Step Functions (generic ingest)
                                                               └→ Glue job (per dataset, shared script)
                                                                    → TiDB staging → publish/merge
                                                                    → etl_* management tables
Failure → SFN Catch → SNS; Glue Job State Change → SNS; EventBridge target DLQ (SQS) + alarms
```

## 5. Phases & trạng thái

| Phase | Nội dung | Output |
|---|---|---|
| 1 | Analyze reference | `docs/01_existing_source_analysis.md` |
| 2 | Infra + network design, diagrams | `docs/02`, `docs/03`, `docs/diagrams/` |
| 3 | Project structure | cây thư mục, `scripts/` |
| 4 | Terraform | `infra/` |
| 5 | Common ETL framework | `src/etl_framework/` |
| 6 | 4 sample jobs | `src/config/datasets/`, `sql/`, `sample_data/`, `tests/` |
| 7 | DB management | `docs/05`, `sql/management/` |
| 8 | Local dev & test | `docker/`, `scripts/*.ps1`, `tests/` |
| 9 | Cost | `docs/07_cost_estimation.md` |
| 10 | Review & README | `README.md`, `docs/04`, `docs/06`, `docs/08` |

## 6. Effort (man-day, 1 engineer)

| Phase | MD |
|---|---|
| 1 | 1 |
| 2 | 2.5 |
| 3 | 1 |
| 4 | 5 |
| 5 | 6 |
| 6 | 10 |
| 7 | 1.5 |
| 8 | 2.5 |
| 9 | 1.5 |
| 10 | 2 |
| **Tổng** | **33** (~38 với buffer 15%) |

## 7. Quyết định thiết kế bổ sung trong lúc implementation

- **Một logic, hai runtime**: transform/validate viết bằng pure Python (`RowProcessor`) và được dùng
  lại trong Spark qua `mapPartitions`. Đổi lại một phần hiệu năng lấy tính nhất quán và khả năng
  unit test không cần Spark. Tối ưu native Spark expression là hạng mục sau (xem Known limitations).
- **Staging writer trong Spark dùng PyMySQL `foreachPartition`** thay vì Spark JDBC:
  idempotent khi Spark task retry (`ON DUPLICATE KEY` trên PK `(batch_id,row_key)`),
  TLS verify bằng PEM CA đơn giản, số connection = số partition sau `coalesce`.
- **Lock theo dataset** bằng lease row trong `etl_dataset_state` (không giữ transaction dài).
- **SNAPSHOT** ghi thẳng vào bảng `<table>_snapshot` theo `batch_id`; publish = cập nhật pointer;
  view `<table>` đọc batch hiện hành.
