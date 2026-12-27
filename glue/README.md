# Data Integration: S3 → AWS Glue → TiDB

Hệ thống mới (greenfield) nhận file từ hệ thống bên ngoài qua Amazon S3, validate, transform rồi nạp vào TiDB. Mọi lần import đều có lịch sử, cho phép retry/rerun an toàn, có cảnh báo lỗi, và toàn bộ hạ tầng được quản lý bằng Terraform.

- Plan đã duyệt: [PLAN.md](PLAN.md)
- Tài liệu thiết kế: [docs/](docs/)

## 1. System overview

| Đặc điểm | Thiết kế |
|---|---|
| Trigger | Event-driven (S3 Object Created → EventBridge) và schedule-driven (EventBridge Scheduler, JST) |
| Orchestration | 1 Step Functions workflow dùng chung (`startJobRun.sync`, Retry/Catch, SNS) |
| Xử lý | 1 Glue job cho mỗi dataset, nhưng **dùng chung 2 script**: Python Shell (master nhỏ) và Spark Glue 6.0 (ZIP, PII, transaction lớn) |
| Framework | Configuration-driven: mỗi dataset là 1 file JSON. Plugin chỉ dùng khi config không biểu diễn được rule |
| Load | Staging theo `batch_id`, rồi đối soát COUNT/SUM, rồi publish: `SNAPSHOT` / `UPSERT` / `APPEND` (replace partition) / `FULL_REFRESH` |
| An toàn dữ liệu | Idempotent, chống event trùng (S3 version), xử lý file đến không theo thứ tự (`source_ts`), lease lock theo dataset |
| Bảo mật | Private subnet không có NAT, VPC endpoints, PrivateLink tới TiDB, TLS verify, Secrets Manager, KMS, IAM least privilege, PII được HMAC, log không chứa dữ liệu |

## 2. Architecture

```mermaid
flowchart LR
  EXT[External systems] -->|PutObject raw/dataset/| S3D[(S3 data bucket)]
  S3D -->|Object Created| EB[EventBridge rule]
  SCH[EventBridge Scheduler] --> SFN
  EB --> SFN[Step Functions]
  SFN -->|startJobRun.sync| GJ[Glue job per dataset]
  GJ -->|TLS PrivateLink| TIDB[(TiDB)]
  GJ --> SM[Secrets Manager]
  SFN -->|failure| SNS[SNS]
```

Các diagram chi tiết nằm trong `docs/diagrams/`, gồm architecture, network, dataflow, sequence và error handling. Mỗi diagram có bản `.mmd` (Mermaid) và `.drawio` (editable).

## 3. Directory structure

```
glue/
├── PLAN.md, README.md, pyproject.toml, requirements*.txt
├── docs/                     01–09 design docs, cost/cost_model.py, diagrams/
├── infra/
│   ├── bootstrap/            remote-state bucket
│   ├── modules/              network, storage, security, iam, glue, orchestration, monitoring, platform
│   └── environments/         dev / stg / prd (S3 backend + use_lockfile)
├── src/
│   ├── jobs/                 python_shell_ingest.py, spark_ingest.py (generic entry points)
│   ├── etl_framework/        common library (wheel), spark/ adapter, custom/ plugins
│   └── config/               dataset.schema.json, datasets/*.json
├── sql/                      management/, ddl/, staging/ (generated), merge/ (generated), grants/
├── workflows/step_functions/ ingest.asl.json
├── sample_data/<dataset>/    input/ (synthetic), expected/
├── tests/                    unit/, integration/ (local TiDB)
├── docker/                   docker-compose.yml (TiDB, Glue image)
└── scripts/                  setup / build / test / generate-sample-data / package-library / deploy (.sh cho macOS/Linux, .ps1 cho Windows)
```

## 4. Prerequisites

Cần Python 3.10+, Terraform ≥ 1.10 và AWS CLI v2. Docker là tùy chọn (dùng cho TiDB local và Glue image). Chi tiết: [docs/08](docs/08_deployment_guide.md).

## 5. Local setup

Lệnh zsh/bash, chạy từ thư mục `glue/`:

```bash
./scripts/setup.sh
./scripts/test.sh
./scripts/build.sh
./scripts/test.sh --terraform
```

- `setup.sh`: tạo `.venv` với pytest, PyMySQL, boto3 (chọn Python khác: `PYTHON=python3.13 ./scripts/setup.sh`).
- `test.sh`: unit test, không cần AWS hay DB; `--terraform` chạy thêm terraform test (mock provider, cần wheel từ `build.sh`).
- `build.sh`: syntax Python 3.9, SQL generated in sync, wheels, terraform fmt/validate.

TiDB local: `docker compose -f docker/docker-compose.yml up -d tidb`, sau đó `TIDB_HOST=127.0.0.1 TIDB_TLS=false ./scripts/test.sh --integration`.

## 6. Terraform deployment

Tạo bucket state (một lần mỗi account):

```bash
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap apply -var "state_bucket_name=<org>-tfstate-dataint"
```

Tạo file cấu hình rồi điền giá trị:

```bash
cp -n infra/environments/dev/backend.hcl.example infra/environments/dev/backend.hcl
cp -n infra/environments/dev/terraform.tfvars.example infra/environments/dev/terraform.tfvars
```

Plan:

```bash
./scripts/deploy.sh --environment dev
```

Apply (có xác nhận):

```bash
./scripts/deploy.sh --environment dev --apply
```

Sau khi apply cần: chạy SQL migration, ghi secret TiDB/HMAC, upload CA và smoke test (xem [docs/08 §5](docs/08_deployment_guide.md)). Trigger mặc định tắt (`enable_triggers = false`).

Xóa môi trường dev: [docs/09 §7](docs/09_run_jobs_dev.md).

## 7. Glue job execution

Lần đầu ở dev với TiDB lab: chạy `scripts/init_tidb_dev.py` để tạo schema, user và secret ([docs/08 §5](docs/08_deployment_guide.md)). Lệnh chạy từng dataset mẫu và kết quả mong đợi: [docs/09](docs/09_run_jobs_dev.md).

```bash
aws stepfunctions start-execution --state-machine-arn "<state_machine_arn>" --input file://input.json
```

```json
{"dataset": "ms_line_col", "job_name": "dataint-dev-ms-line-col",
 "s3_key": "raw/ms_line_col/MS_LINE_COL_20261217090000.tsv", "s3_version_id": "<version-id>",
 "trigger": "event", "force_rerun": "false"}
```

`trigger = "event"` nạp đúng file trong `s3_key`, kể cả khi chạy tay. `manual` và `schedule` bỏ qua `s3_key` và nạp mọi file chưa xử lý.

Với dataset chạy theo schedule (`pos_transaction`), đặt `"s3_key": "none", "s3_version_id": "none", "trigger": "schedule"`. Job sẽ tự lấy các file chưa xử lý.

Sample jobs:

| Dataset | Runtime | Load mode | Trigger |
|---|---|---|---|
| `ms_line_col` | Python Shell | SNAPSHOT | event (`.tsv`) |
| `ms_calendar_tenpo` | Python Shell | UPSERT | event (`.csv`, CP932) |
| `customer_ri` | Spark | UPSERT (PII hashed) | event (`.csv` / `.zip`) |
| `pos_transaction` | Spark Flex | APPEND + partition replace, `dm_sales_day` | schedule mỗi giờ |

## 8. How to add a new dataset

1. Tạo `src/config/datasets/<dataset>.json` (copy từ dataset có pattern giống nhất).
2. Viết DDL bảng đích `sql/ddl/0x0_<dataset>.sql`, gồm các cột metadata.
3. Chạy `./scripts/generate-sample-data.sh` để sinh `sql/staging/stg_<table>.sql` và `sql/merge/<dataset>.sql`.
4. Thêm sample `input/` + `expected/` và test vào `tests/unit/test_datasets.py`.
5. Chạy migration SQL và GRANT trên TiDB, sau đó `deploy.sh`. Terraform tự tạo Glue job, trigger và quyền IAM cho prefix `raw/<dataset>/`.

## 9. How to add a new Glue job type

Hầu như không cần, vì mọi dataset đều dùng 2 entry point chung. Chỉ thêm khi có pattern xử lý mới:

- **Rule nghiệp vụ mới**: plugin `src/etl_framework/custom/<name>.py` với `row_hook(record, row_no, hmac_key)` và/hoặc `post_publish(ctx, batch_id, result)`, rồi khai báo `"custom": "<name>"` trong config.
- **Load mode mới**: thêm SQL vào `sql_builder.py`, nhánh mới trong `loader.publish`, và unit test.
- **Runtime mới**: viết một `Stager` (cùng signature với `python_stager`) và một entry script. Thêm `command` trong `infra/modules/glue`.

## 10. Monitoring and troubleshooting

- SNS topic `<prefix>-etl-alerts` nhận thông báo khi workflow fail, khi Glue State Change là FAILED/TIMEOUT/ERROR, và từ các alarm (SFN, EventBridge FailedInvocations, DLQ).
- Lịch sử nằm trong `etl_batch_history`, `etl_file_history`, `etl_error_detail`. Truy vấn mẫu ở `sql/management/900_maintenance.sql`.
- Thông điệp lỗi có prefix mã lỗi (`[DATA_QUALITY_ERROR]`, `[LOCK_NOT_ACQUIRED]`…). Bảng tra cứu: [docs/06](docs/06_operation_design.md).

## 11. Recovery procedure

| Tình huống | Cách khôi phục |
|---|---|
| Job fail | Sửa nguyên nhân, rồi chạy lại execution với cùng input (idempotent) |
| Muốn nạp lại file đã SUCCESS | Đặt `force_rerun: "true"` |
| Trigger bị mất | Replay message trong DLQ |
| Master hỏng | Cập nhật `etl_dataset_state.current_batch_id` về snapshot trước |
| Batch kẹt RUNNING | Lease tự hết hạn; dọn dẹp theo `900_maintenance.sql` |

Chi tiết: [docs/06 §3](docs/06_operation_design.md).

## 12. Known limitations

1. **Chưa chạy trên AWS hay TiDB thật.** Mới có: unit test (140), `terraform validate` (dev/stg/prd/bootstrap) và `terraform test` với mock provider. Integration test với TiDB và Spark test **bị skip** trên máy hiện tại vì không có Docker, không có pyspark (Python 3.14, Java 22).
2. Một vài điểm cần xác minh khi triển khai DEV lần đầu ([docs/02 §8](docs/02_infrastructure_design.md)):
   - `glue_version` của Python Shell 3.9.
   - `--extra-py-files` dạng `.whl` trên Glue 6.0.
   - Danh sách interface endpoint tối thiểu.
   - Điều kiện IAM cho ENI.
3. Spark dùng logic Python row-by-row (`mapPartitions`) để có một implementation duy nhất. Ở mức Large (1 TB/ngày) cần benchmark; có thể chuyển sang native Spark expression hoặc `IMPORT INTO`.
4. Spark đọc delimited theo dòng: không hỗ trợ xuống dòng bên trong field có quote. Python Shell thì hỗ trợ.
5. Fixed width trên Spark chỉ hỗ trợ ASCII/UTF-8 (CP932 fixed width phải chạy trên Python Shell).
6. Python Shell đếm duplicate key trong bộ nhớ, chỉ phù hợp master. Dữ liệu lớn hãy dùng Spark.
7. `customer_ri` giữ tên và địa chỉ dạng rõ. Chính sách PII và việc rotate HMAC key cần business xác nhận.
8. Chưa có giá TiDB Cloud cho Tokyo đã xác minh (docs/07 §4).
9. Business SQL `POS_DM_DAY_*` (tuần, cùng kỳ…) chưa được port; chỉ có aggregate đại diện `dm_sales_day`.
10. Chưa có CI pipeline (GitLab CI có thể chạy `build.sh`/`test.sh`) và chưa có watchdog tự động cho file bị bỏ sót.
