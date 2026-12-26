# Master plan — Data Platform lab (TiDB · Airbyte · Airflow · Dremio)

Ngày lập: 2026-12-17. Phạm vi: thiết kế, mã nguồn, tài liệu và kiểm tra cục bộ cho hai stack mới `airbyte/` và `airflow/`, tích hợp với `tidb/` và `dremio/` có sẵn. **Chưa deploy lên AWS**; không chạy `terraform plan/apply/destroy` với AWS thật.

**Cập nhật 2026-12-26:** mỗi hệ thống nằm trong VPC riêng, nối bằng VPC peering do stack [`data-platform-network/`](../data-platform-network/README.md) quản lý, sẵn sàng tách account. Cách chuyển từ mô hình chung VPC: [vpc-split-migration.md](vpc-split-migration.md).

Tài liệu chi tiết: [architecture.md](architecture.md) · [requirements-traceability.md](requirements-traceability.md) · [network-design.md](network-design.md) · [integration-guide.md](integration-guide.md) · [deployment-guide.md](deployment-guide.md) · [operation-guide.md](operation-guide.md) · [cost-estimation.md](cost-estimation.md) · [integration-test.md](integration-test.md). Kế hoạch từng stack: [../airbyte/PLAN.md](../airbyte/PLAN.md), [../airflow/PLAN.md](../airflow/PLAN.md), [../dremio/PLAN.md](../dremio/PLAN.md), [../tidb/PLAN.md](../tidb/PLAN.md).

## 1. Tổng quan bốn hệ thống

| Hệ thống | Vai trò theo tài liệu | Lab (stack) | Triển khai lab |
|---|---|---|---|
| Airflow | Lớp điều phối: lập lịch DAG, gọi Airbyte API (HLD §2.1, §5) | `airflow/` | 1 EC2 m6i.large, Docker Compose, Airflow 3.2.2 CeleryExecutor |
| Airbyte | Lớp tích hợp (ELT): đọc nguồn, ghi S3/TiDB (HLD §2.1, §6) | `airbyte/` | 1 EC2 m6i.xlarge, abctl (kind), Airbyte 2.1.1 |
| TiDB | DB phân tán phân tích, nhận dữ liệu từ Airbyte (HLD §2.1, §7) | `tidb/` (có sẵn) | 3 EC2 PD/TiKV/TiDB, TiDB v8.5.0 |
| Dremio | Môi trường kiểm SQL trên TiDB và S3 (PoC 2026-10-19) | `dremio/` (có sẵn) | 1 EC2 r6i.2xlarge, Dremio OSS 26.0.5 |
| Amazon S3 | Đích dữ liệu, log/state, DAG, log Airflow | mỗi stack sở hữu bucket của mình | SSE-S3, chặn public |

Mỗi stack có Terraform state riêng, start/stop/destroy độc lập, tự tắt sau 4 giờ, quản trị qua SSM.

## 2. Overall architecture

```mermaid
flowchart TB
    OP["Người vận hành<br/>lab.py start/stop/status/tunnel (từng stack)"]

    subgraph AWS["AWS — một region, một hoặc nhiều account"]
        SSM["SSM Session Manager / Port forwarding"]
        SCHED["EventBridge Scheduler + SSM Automation<br/>(một bộ cho mỗi stack)"]
        PS["SSM Parameter Store<br/>session/lock · SecureString credentials"]

        subgraph VAF["VPC Airflow 10.45.0.0/16"]
            AF["airflow-1 · m6i.large<br/>api-server · scheduler · dag-processor<br/>triggerer · Celery worker · Postgres · Redis"]
        end
        subgraph VAB["VPC Airbyte 10.44.0.0/16"]
            AB["airbyte-1 · m6i.xlarge<br/>abctl / kind: server, worker,<br/>workload-launcher, Temporal, Postgres"]
        end
        subgraph VTI["VPC TiDB 10.42.0.0/16"]
            TIDB["TiDB lab: pd-1 · tikv-1 · tidb-1<br/>SQL :4000"]
        end
        subgraph VDR["VPC Dremio 10.43.0.0/16"]
            DR["dremio-1 · r6i.2xlarge<br/>Dremio OSS :9047 / :32010"]
        end

        S3D["S3 airbyte destination"]
        S3L["S3 airbyte state/logs"]
        S3G["S3 airflow dags / logs"]
    end

    OP --> SSM
    OP --> SCHED
    SSM --> AF & AB & TIDB & DR
    AF -->|"HTTP :8000 /api/public/v1"| AB
    AB -->|"MySQL :4000"| TIDB
    AB --> S3D & S3L
    AF --> S3G
    DR -->|"MySQL :4000"| TIDB
    DR -->|"S3 read"| S3D
```

## 3. Data flow

```mermaid
flowchart LR
    SRC["Nguồn: RDBMS / SaaS / file<br/>(TiDB, MySQL, S3)"] -->|"11. đọc nguồn (connector)"| AB["Airbyte worker / connector pods"]
    AB -->|"12. ghi đích"| TIDB[("TiDB")]
    AB -->|"12. ghi đích (CSV/Parquet)"| S3D[("S3 destination")]
    AB -->|"10. log + state"| S3L[("S3 state/logs")]
    TIDB -->|"SQL (MySQL source)"| DR["Dremio"]
    S3D -->|"đọc file"| DR
    DR -->|"SQL / export"| USER["Người phân tích / dashboard"]
```

## 4. Control flow

```mermaid
sequenceDiagram
    participant S as Airflow scheduler
    participant W as Celery worker
    participant AB as Airbyte API (:8000)
    participant J as Airbyte job (kind pods)
    participant S3 as S3 destination
    S->>W: chạy DAG airbyte_sync (thủ công hoặc theo lịch)
    W->>AB: POST /applications/token (client credentials)
    W->>AB: GET /health
    W->>AB: GET /jobs?connectionId&status (tránh trùng) → POST /jobs (sync)
    AB->>J: tạo replication job
    loop reschedule mỗi 60 s
        W->>AB: GET /jobs/{id}
    end
    J-->>S3: ghi dữ liệu
    W->>S3: list_keys (validate)
    Note over W,AB: Hết hạn: on_failure_callback → DELETE /jobs/{id}
```

Luồng điều khiển (Airflow → Airbyte API) tách biệt luồng dữ liệu (Airbyte → TiDB/S3). Airflow không đọc/ghi dữ liệu nghiệp vụ trong DAG mẫu, chỉ kiểm tra đích. Dremio không được Airflow điều khiển trong tài liệu (không có yêu cầu).

## 5. Network

```mermaid
flowchart LR
    subgraph V1["VPC Airflow 10.45.0.0/16"]
        AFSG["sg airflow-lab-airflow"]
    end
    subgraph V2["VPC Airbyte 10.44.0.0/16"]
        ABSG["sg airbyte-lab-airbyte"]
    end
    subgraph V3["VPC TiDB 10.42.0.0/16"]
        TSG["sg tidb-lab-cluster"]
    end
    subgraph V4["VPC Dremio 10.43.0.0/16"]
        DSG["sg dremio-lab-dremio"]
    end
    AFSG -->|8000| ABSG
    ABSG -->|4000| TSG
    AFSG -->|4000| TSG
    AFSG -->|9047, 32010| DSG
    DSG -->|4000| TSG
```

Mỗi mũi tên là một VPC peering. Chi tiết lựa chọn, CIDR, DNS, chi phí mạng: [network-design.md](network-design.md).

## 6. Connectivity matrix

| Source | Destination | Port | Protocol | Purpose | Required |
|---|---|---|---|---|---|
| Laptop (SSM) | airflow-1 | 8080 (localhost) | HTTP qua SSM tunnel | Airflow UI / REST API | Có |
| Laptop (SSM) | airbyte-1 | 8000 | HTTP qua SSM tunnel | Airbyte UI / API | Có |
| Laptop (SSM) | dremio-1 | 9047 | HTTP qua SSM tunnel | Dremio UI | Có (Dremio) |
| Laptop (SSM) | tidb-1 | 4000 | MySQL qua SSM tunnel | SQL kiểm tra | Tùy chọn |
| airflow-1 | airbyte-1 | 8000 | HTTP (VPC peering) | Trigger/monitor sync (public API v1) | Có |
| airbyte-1 (pods, SNAT node) | tidb-1 | 4000 | MySQL (VPC peering) | Source/destination TiDB | Có nếu dùng TiDB |
| airflow-1 | tidb-1 | 4000 | MySQL (VPC peering) | Task SQL (MySqlHook) | Tùy chọn |
| airflow-1 | dremio-1 | 9047 / 32010 | HTTP REST / Arrow Flight (VPC peering) | Truy vấn Dremio từ DAG | Tùy chọn |
| dremio-1 | tidb-1 | 4000 | MySQL (VPC peering) | MySQL source | Có (Dremio) |
| airbyte-1 | S3 | 443 | HTTPS (IGW) | State/logs, destination | Có |
| airflow-1 | S3 | 443 | HTTPS | DAG sync, remote logs, validate | Có |
| Mọi node | SSM endpoints | 443 | HTTPS | Session Manager, Run Command | Có |
| airbyte-1 | Docker Hub, GitHub | 443 | HTTPS | abctl, Airbyte/connector images | Có |
| airflow-1 | Docker Hub, GitHub, PyPI, raw.githubusercontent.com | 443 | HTTPS | Images, Compose, providers, constraints | Có (lần đầu/upgrade) |
| Internet | bất kỳ node | — | — | — | **Không có rule** |

## 7. Dependency matrix

| Stack ↓ cần → | TiDB | Airbyte | Airflow | Dremio |
|---|---|---|---|---|
| TiDB | — | không | không | không |
| Airbyte | không | — | không | không |
| Airflow | không | API URL, SSM prefix, tên bucket (biến, tùy chọn) | — | không |
| Dremio | không | tên bucket (biến, tùy chọn) | không | — |
| data-platform-network | subnet ID + SG ID | subnet ID + SG ID | subnet ID + SG ID | subnet ID + SG ID |

Phụ thuộc một chiều, chỉ qua giá trị đầu vào (không `terraform_remote_state`), nên không có vòng. Stack network bỏ qua hệ thống chưa khai báo. Thứ tự destroy ngược thứ tự deploy.

## 8. Version compatibility matrix

| Thành phần | Version ghim | Nguồn xác minh (2026-12-17) | Tương thích |
|---|---|---|---|
| Apache Airflow | 3.2.2 (image `apache/airflow:3.2.2-python3.12@sha256:bbe58e32…`) | Docker Hub tag/digest; release 2026-05-29 | Minor của DEV (3.2.0) |
| Python | 3.12 | tag image, constraints-3.12 | Airflow 3.2 |
| Task SDK | 1.2.2 | metadata `apache-airflow==3.2.2` | DAG dùng `airflow.sdk` |
| apache-airflow-providers-airbyte | 5.4.2 | constraints-3.2.2/constraints-3.12.txt | dùng `airbyte-api==0.53.0` |
| airbyte-api (SDK) | 0.53.0 | constraints; mã SDK: `/jobs`, `/jobs/{jobId}`, `/health`, token client credentials | Airbyte public API v1 |
| providers-amazon / mysql / fab / celery | 9.29.0 / 6.6.0 / 3.6.4 / 3.20.0 | constraints 3.2.2 | — |
| Postgres / Redis (Airflow) | 16.11 / 7.2.17 (digest) | Docker Hub | Airflow hỗ trợ PG 14-18 |
| Docker Compose | v5.8.1 (sha256) | GitHub release | Airflow cần ≥ v2.14 |
| Airbyte platform / chart V2 | 2.1.1 / 2.1.1 (digest chart khớp index) | `airbytehq.github.io/charts/index.yaml` | Minor của DEV (2.1.0) |
| abctl | v0.30.4 (sha256) | GitHub release API | chart V2 mặc định từ 0.30.0 |
| Connector | source-tidb 0.3.5 (community), source-mysql 3.53.13, destination-s3 1.10.2, destination-mysql 1.1.4 | `oss_registry.json` | **Không có destination-tidb** trong registry |
| TiDB lab | v8.5.0 | `tidb/` | DEV v8.5.6 |
| Dremio | OSS 26.0.5 | `dremio/` | MySQL source ≥ 5.5.3 |

## 9. Shared resource ownership

| Tài nguyên | Chủ sở hữu (state) | Stack khác làm gì |
|---|---|---|
| VPC/subnet/IGW/route table của mỗi hệ thống | stack của hệ thống đó | `data-platform-network` thêm route tới VPC được nối |
| VPC peering, route và rule SG liên VPC, gắn private zone vào VPC bên gọi | `data-platform-network/` | Không đụng tới |
| Private zone và bản ghi `<hệ thống>.data-platform.internal` | `airbyte/`, `tidb/`, `dremio/` | Gọi bằng tên, không dùng IP |
| SG `tidb-lab-cluster` | `tidb/` | `data-platform-network` thêm rule 4000 từ SG Airbyte, Dremio, Airflow (resource rời; SG không có rule inline) |
| SG `airbyte-lab-airbyte` | `airbyte/` | `data-platform-network` thêm rule 8000 |
| SG `dremio-lab-dremio` | `dremio/` | `data-platform-network` thêm rule 9047, 32010 |
| SSM `/airbyte-lab/<name>/credentials/*` | node Airbyte (không thuộc state nào) | Airflow node chỉ đọc client-id/client-secret |
| SSM `/airflow-lab/<name>/secrets/*` | node Airflow | — |
| Bucket | stack tạo ra bucket | Airflow đọc bucket destination của Airbyte (biến `validation_s3_bucket_names`) |

Không có tài nguyên nào do hai stack cùng quản lý.

## 10. Deployment order

1. `tidb/` → 2. `airbyte/` → 3. `dremio/` → 4. `airflow/` (API URL của Airbyte) → 5. `data-platform-network/` (ID của các stack trên; chạy lại khi thêm hệ thống). Lệnh: [deployment-guide.md](deployment-guide.md). Destroy theo thứ tự ngược: network → Airflow → Dremio → Airbyte → TiDB.

## 11. Start/Stop order

| Bước | Start | Stop |
|---|---|---|
| 1 | TiDB (`tidb/`) | Airflow (ngừng lập lịch, drain worker) |
| 2 | Airbyte (API sẵn sàng, cần TiDB nếu sync đụng TiDB) | Airbyte (drain sync) |
| 3 | Dremio (tùy nhu cầu truy vấn) | Dremio |
| 4 | Airflow (sau cùng, để DAG không gọi Airbyte chưa lên) | TiDB |

Peering luôn sẵn sàng, không cần start/stop. Mỗi stack có lịch tự tắt riêng, tính từ lúc start stack đó. Rủi ro và cách giảm: [operation-guide.md](operation-guide.md).

## 12. Integration testing plan

Tóm tắt (chi tiết [integration-test.md](integration-test.md)):

1. Tĩnh/unit/mock (đã chạy cục bộ) — kết quả ở mục 14.
2. Trên AWS (chưa chạy): từng stack phiên rút ngắn; kiểm tra persistence sau stop/start; DAG `lab_health_check`; DAG `airbyte_sync` với connection TiDB → S3; Dremio đọc file S3 và bảng TiDB.

## 13. Total monthly cost

Region ap-southeast-2, USD, on-demand, giá 2026-12-17. Chi tiết, công thức, nguồn: [cost-estimation.md](cost-estimation.md).

| Component | 4h/day | 8h/day | 24/7 | Stopped |
|---|---:|---:|---:|---:|
| Airbyte | $32.8 | $52.4 | $192.1 | $13.0 |
| Airflow | $16.3 | $26.3 | $97.6 | $6.1 |
| TiDB (lab hiện có) | $50.2 | $81.0 | $300.2 | $19.2 |
| Dremio (lab hiện có) | $61.6 | $110.5 | $457.3 | $12.6 |
| Shared (VPC, IGW, S3 gateway endpoint, VPC peering) | $0 | $0 | $0 | $0 |
| **Total** | **$160.9** | **$270.2** | **$1,047.1** | **$50.8** |

Bảng trên chưa gồm Route 53 private zone: khoảng $0.50/tháng cho mỗi hệ thống Airbyte, TiDB, Dremio đã deploy, kể cả khi tắt. VPC peering không có phí theo giờ; dữ liệu trong cùng AZ không tính phí, khác AZ tính phí truyền liên AZ.

File running cost gốc (24/7, kiến trúc production): Airbyte $598.59 + Airflow $555.42 + TiDB $4,796.24 = **$5,950.25/tháng** (¥946,149 với tỷ giá 159.01).

## 14. Kết quả kiểm tra cục bộ

| Stack | terraform fmt/validate | terraform test (mock) | Python unit | Bash/ShellCheck |
|---|---|---|---|---|
| airbyte | OK | 23/23 | lifecycle 38, ops/CLI 21, script 22, docs 4 | `bash -n` + ShellCheck 0.12.0 sạch (cả bootstrap đã render) |
| airflow | OK | 20/20 | lifecycle 38, ops/CLI 21, script + Compose 25, Airbyte job logic 15, DAG 13 (1 skip: cần Airflow thật), docs 4 | sạch |

Chưa kiểm chứng: chạy thật trên AWS, import DAG bằng Airflow thật (Airflow 3.2 không chạy trên Windows; máy local không có Docker/WSL), `docker compose config` thật.

## 15. Khác biệt so với tài liệu thiết kế gốc

| # | Thiết kế gốc | Lab | Lý do |
|---|---|---|---|
| D-1 | 3 tài khoản, 3 VPC (10.10/10.20/10.30) + peering cross-account | 1 tài khoản, 4 VPC (10.42–10.45) + peering; cross-account hỗ trợ sẵn, chưa bật | Khớp nguyên tắc tách của thiết kế gốc; đổi account bằng biến của stack network |
| D-2 | Multi-AZ, ASG 2-4 node mỗi vai trò, EKS (DEV) | 1 EC2/stack, 1 AZ | PoC/Lab; HA không được yêu cầu cho lab |
| D-3 | RDS PostgreSQL Multi-AZ (Airflow, Airbyte) | Postgres container trên EBS | RDS ≥ $50/tháng 24/7 mỗi DB; dừng RDS tối đa 7 ngày |
| D-4 | ALB + CloudFront + WAF + Route 53 + ACM | SSM port forwarding, không public | Ràng buộc bảo mật nhiệm vụ; tiết kiệm ~$28/tháng/stack |
| D-5 | Airflow 2.9 (LLD) | Airflow 3.2.2 | DEV đã chạy 3.2.0 (báo cáo 2026-06-02, mới hơn LLD 2026-05-06) |
| D-6 | Airbyte Docker Compose (LLD 7.1) | abctl (kind) | Docker Compose không còn là cách triển khai được hỗ trợ; abctl là cách single-node chính thức |
| D-7 | API Airbyte qua ALB nội bộ :8001 (LLD) / CloudFront `/api/v1` (DEV) | `http://<ip>:8000/api/public/v1` trong VPC | Public API v1 là API provider dùng; không đi ra Internet |
| D-8 | KMS CMK, Secrets Manager | SSE-S3 / EBS AWS-managed key, SSM SecureString (khóa aws/ssm) | Miễn phí; vẫn mã hóa, không secret trong state |
| D-9 | CloudWatch alarms, AWS Backup 30 ngày, RPO 24h | Không tạo; snapshot thủ công / final snapshot | Lab; ghi trong rủi ro |
| D-10 | SimpleAuthManager (DEV Airflow) | FAB auth manager | Theo Compose chính thức 3.2; user lưu trong DB, không mất khi restart |
| D-11 | Region ap-northeast-1 | ap-southeast-2 | Cùng TiDB lab (người dùng đã xác nhận cho Dremio 2026-12-17) |
