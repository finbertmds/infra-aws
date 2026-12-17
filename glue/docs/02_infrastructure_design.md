# 02. Infrastructure design

## 1. Kiến trúc tổng thể

```mermaid
flowchart LR
  EXT[External systems] -->|PutObject raw/&lt;dataset&gt;/| S3D[(S3 data bucket<br/>versioned, SSE-KMS)]
  S3D -->|Object Created| EB[EventBridge rule<br/>per dataset]
  SCH[EventBridge Scheduler<br/>Asia/Tokyo] --> SFN
  EB -->|input transformer| SFN[Step Functions<br/>generic ingest]
  EB -. delivery failure .-> DLQ[(SQS DLQ)]
  SCH -. delivery failure .-> DLQ
  SFN -->|startJobRun.sync| GJ[Glue job per dataset<br/>Python Shell / Spark 6.0]
  GJ -->|GetObjectVersion| S3D
  GJ -->|scripts, wheels, config| S3E[(S3 etl bucket)]
  GJ -->|GetSecretValue| SM[Secrets Manager]
  GJ -->|TLS 4000, private| TIDB[(TiDB<br/>stg_* → target<br/>etl_* history)]
  SFN -->|Catch| SNS[SNS alerts]
  GJ -. Glue Job State Change .-> SNS
  CW[CloudWatch alarms] --> SNS
```

Bản editable: `docs/diagrams/architecture.drawio` và `docs/diagrams/architecture.mmd`.

### Nguyên tắc

1. **Serverless.** Không dùng EC2/EKS/Airflow. Mọi thành phần đều trả tiền theo lần chạy, chỉ trừ VPC endpoint (tính theo giờ) và TiDB.
2. **Một workflow, một script, nhiều config.** Mỗi dataset chỉ là một file JSON. Terraform đọc thư mục config và tự sinh Glue job, trigger cùng IAM prefix tương ứng.
3. **Nghiệp vụ nằm trong Glue và có thể test.** Gồm validate, check history, register batch, stage, đối soát và publish. Step Functions chỉ lo điều phối, retry và notify. Nhờ vậy không cần Lambda.
4. **Idempotent ở mọi bước.** Retry, rerun hay event trùng đều cho cùng một kết quả (xem `05_database_design.md`).

## 2. Lựa chọn service

| Service | Dùng | Vai trò / lý do | Không dùng vì |
|---|---|---|---|
| Amazon S3 | ✅ | 2 bucket (data, etl). Versioning là điều kiện bắt buộc: job đọc đúng `version-id`, và history chống trùng theo version. | |
| EventBridge (S3 events) | ✅ | Filter prefix/suffix theo dataset, có retry 24h và DLQ | S3 Event Notification → SQS/Lambda: phải viết thêm consumer |
| EventBridge Scheduler | ✅ | cron theo `Asia/Tokyo`, có retry và DLQ | EventBridge rule `cron` chỉ chạy theo UTC |
| Step Functions Standard | ✅ | `glue:startJobRun.sync`, Retry/Catch, lịch sử 90 ngày, chạy exactly-once | Express không hỗ trợ `.sync` lâu |
| AWS Glue Python Shell | ✅ | Master nhỏ, 0.0625 DPU | |
| AWS Glue Spark 6.0 | ✅ | ZIP, PII ở quy mô lớn, transaction nhiều file | Glue Ray: không cần |
| Glue Connection (NETWORK) | ✅ | ENI trong private subnet (mỗi AZ một connection) | JDBC connection chứa password |
| Glue Data Catalog | ❌ | | Không có query layer (Athena) nào trên S3 |
| AWS Lambda | ❌ | | Việc pre-check đã nằm trong Glue và SFN, thêm Lambda chỉ tăng chi phí vận hành |
| Amazon SQS | ✅ (DLQ) | Giữ trigger không gửi được trong 14 ngày để replay | Không dùng làm buffer: Glue `max_concurrent_runs` + SFN retry là đủ |
| Secrets Manager | ✅ | TiDB credential, HMAC key | SSM Parameter: không có rotation |
| KMS (CMK) | ✅ | S3, Secrets, Logs, SNS, Glue security configuration | |
| CloudWatch Logs/Alarms | ✅ | Log group riêng của project, alarm SFN/EventBridge/DLQ | |
| SNS | ✅ | Kênh alert duy nhất (email, có thể thêm Chatbot) | |
| VPC, Gateway/Interface Endpoint | ✅ | Glue chạy private, không có NAT | |
| PrivateLink (TiDB Cloud) | ✅ option | Kết nối private tới TiDB Cloud Dedicated | |
| NAT Gateway | ❌ mặc định | Có biến bật được | Đắt hơn và mở đường ra internet |

## 3. So sánh phương án xử lý / load

| Tiêu chí | Python Shell + PyMySQL | Spark + batch insert (staging) | TiDB `IMPORT INTO` | Staging + merge (upsert) | Snapshot (pointer) | Full refresh (RENAME swap) |
|---|---|---|---|---|---|---|
| Performance | Tốt đến khoảng 1 triệu dòng/file | Scale ngang, bị giới hạn bởi số connection | Nhanh nhất cho GB–TB | Phụ thuộc chunk | Insert nhanh, đọc qua view | Copy toàn bảng |
| Running cost | Thấp nhất (0.0625 DPU) | ≥ 2 worker, Flex rẻ hơn | Tốn tài nguyên TiDB | n/a | Tốn storage N snapshot | Tạm thời 2× storage |
| Development cost | Thấp | Trung bình | Cao (role cross-account, bảng phải rỗng, không transaction) | Trung bình | Thấp | Thấp |
| Maintainability | Cao | Trung bình | Trung bình | Cao | Cao | Cao |
| Scalability | Giới hạn bởi 1 process | Cao | Rất cao | Cao | Phù hợp master | Phù hợp master |
| Consistency | Transaction | Staging + đối soát | Không rollback, cần staging rỗng | Out-of-order guard `source_ts` | Atomic pointer | Atomic RENAME |
| Recovery | Rerun | Rerun (idempotent) | Rerun vào staging mới | Rerun | Đổi pointer về batch cũ | Phải giữ bảng `__old` |
| Quyết định | Job 01, 02 | Job 03, 04 | Hạng mục tối ưu khi ở mức Large | UPSERT: Job 02, 03 | SNAPSHOT: Job 01 | Có trong framework, không dataset mẫu nào dùng |

Đã verify trên docs ngày 2026-12-17:

- `IMPORT INTO` chỉ nạp được vào bảng **rỗng**, không có transaction/rollback. Nguồn S3 dùng được trên TiDB Cloud Dedicated.
- TiDB hỗ trợ `RENAME TABLE t1 TO t2, t3 TO t4` (đổi tên nhiều bảng trong một lệnh). Docs có ví dụ swap không có khoảnh khắc nào bảng biến mất.
- `txn-total-size-limit` mặc định là 100 MiB, row tối đa 6 MB. Vì vậy publish chia chunk theo hash (`chunk_rows`).

## 4. Runtime Glue

| | Python Shell | Spark |
|---|---|---|
| Version | Python 3.9 (`glue_version` 3.0)¹ | **Glue 6.0**: Spark 4.1.1, Python 3.13, Java 17 |
| Capacity | 0.0625 DPU (mặc định) hoặc 1 DPU | G.1X × 2 (dev), Flex cho job theo schedule |
| Thư viện | `--extra-py-files`: wheel `etl_framework` + `PyMySQL` (không cần internet) | như Python Shell |
| Log | `/aws-glue/python-jobs/*` | log group riêng `/aws-glue/jobs/<prefix>` (continuous logging) |
| Timeout / retry | timeout lấy từ config, `max_retries = 0` (SFN quyết định) | như Python Shell |

¹ Thuộc tính `glue_version` của Python Shell 3.9 cần kiểm tra lại trên console khi tạo môi trường đầu tiên (biến `python_shell_glue_version`).

Glue 6.0 được chọn vì đơn giá Tokyo là $0.308/DPU-h, so với $0.44 của Glue ≤ 5.x (xem `07_cost_estimation.md`). Nếu thư viện chưa tương thích Spark 4, chỉ cần đặt `glue_version = "5.1"`.

## 5. Trigger

| Loại | Dataset mẫu | Cơ chế |
|---|---|---|
| Event-driven | ms_line_col, ms_calendar_tenpo, customer_ri | Rule `aws.s3 / Object Created`, `bucket.name = data bucket`, `object.key wildcard raw/<ds>/*<suffix>` → SFN (input transformer: dataset, job_name, key, version-id). Retry 24h/20 lần, sau đó vào DLQ. |
| Schedule-driven | pos_transaction (mỗi giờ phút 15 JST) | Scheduler → SFN với `trigger=schedule`. Job liệt kê `raw/pos_transaction/`, bỏ qua các version đã SUCCESS, xử lý tối đa `MAX_FILES` file theo thứ tự `source_ts`. |
| Manual / rerun | tất cả | `aws stepfunctions start-execution` với cùng input, thêm `force_rerun=true` nếu muốn nạp lại file đã SUCCESS |

Lý do POS dùng schedule: 1.000 file/ngày nếu chạy theo event sẽ tạo 1.000 lần Glue run (mỗi lần tối thiểu 1 phút × 2 worker). Micro-batch theo giờ gộp được file và giảm chi phí.

## 6. Step Functions workflow

```mermaid
stateDiagram-v2
  [*] --> Init
  Init --> RunGlueJob
  RunGlueJob --> Succeeded: SUCCEEDED
  RunGlueJob --> RunGlueJob: Retry ConcurrentRunsExceeded (60s x1.5, 12 lần)
  RunGlueJob --> IsLockConflict: Catch States.ALL
  IsLockConflict --> CountLockRetry: Cause ~ LOCK_NOT_ACQUIRED and retries < 6
  CountLockRetry --> WaitForLock
  WaitForLock --> RunGlueJob: 300s
  IsLockConflict --> NotifyFailure: otherwise
  NotifyFailure --> Failed
  Succeeded --> [*]
  Failed --> [*]
```

- **Validate input / check history / register batch / validate count / publish / update status** đều nằm trong Glue (gộp lại để đơn giản hóa). Việc này được phép theo yêu cầu: "Có thể gộp các bước vào Glue".
- **Duplicate execution control** gồm ba lớp: (1) Glue `max_concurrent_runs = 1`; (2) lease lock trong `etl_dataset_state`; (3) unique `(dataset,bucket,key,version_id)` trong `etl_file_history`.
- **Rerun** = chạy lại execution với cùng input. Việc này an toàn vì staging và publish đều idempotent.
- Timeout của workflow là 6h. Timeout của Glue lấy theo từng dataset.

## 7. Terraform

| Module | Resource chính |
|---|---|
| `network` | VPC/subnet/route table (optional), SG Glue (self-referencing), S3 gateway endpoint, interface endpoints, TiDB PrivateLink endpoint (optional), NAT (optional) |
| `storage` | 2 bucket: versioning, SSE-KMS + bucket key, public access block, ownership enforced, lifecycle, EventBridge notification, policy chỉ cho phép TLS |
| `security` | CMK (rotation), alias, secret containers (TiDB, HMAC) |
| `iam` | Role cho Glue, SFN, EventBridge, Scheduler theo least privilege |
| `glue` | Upload scripts/wheels/config/sql lên S3, security configuration, NETWORK connections, `aws_glue_job` `for_each` dataset |
| `orchestration` | State machine, rule + target theo dataset, schedule group + schedule |
| `monitoring` | SNS (KMS), log groups, DLQ, rule Glue failed → SNS, alarms |
| `platform` | Ghép các module trên; đọc `src/config/datasets/*.json` |
| `environments/{dev,stg,prd}` | Root module: S3 backend (`use_lockfile`), `allowed_account_ids`, `default_tags` |
| `bootstrap` | Bucket chứa remote state |

Naming: `<project>-<env>-<thành phần>`, ví dụ `dataint-dev-ms-line-col` hay `dataint-prd-ingest`. Tag mặc định gồm `Project`, `Environment`, `ManagedBy`, `Repository`; Glue job có thêm `Dataset` và `Runtime`.

Kết quả kiểm tra (2026-12-17):

- `terraform fmt -check`: OK.
- `init -backend=false` + `validate` cho dev/stg/prd/bootstrap: **Success**.
- `terraform test` (mock provider, plan): **3/3 pass**.
- **Chưa chạy** `terraform plan` hay `apply` trên AWS thật.

## 8. Hạng mục cần xác minh khi triển khai DEV lần đầu

1. `python_shell_glue_version = "3.0"` với Python 3.9.
2. Glue 6.0 đọc `--extra-py-files` dạng `.whl` (pure Python). Nếu không đọc được, chuyển sang `--additional-python-modules` với đường dẫn S3.
3. Danh sách interface endpoint tối thiểu cho Glue trong VPC không có NAT. Hiện tạo `secretsmanager` và `logs`. Glue 6.0 có thể cần thêm `glue`, `sts` hoặc `monitoring`; thêm vào `interface_endpoints` nếu job bị timeout khi gọi các API đó.
4. Điều kiện `ec2:Vpc` trong IAM policy cho phép tạo ENI. Nếu Glue báo lỗi quyền, đối chiếu với managed policy `AWSGlueServiceRole`.
