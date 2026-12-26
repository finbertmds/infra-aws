# Kiến trúc chi tiết — Airflow lab

Tổng quan: [../infra.md](../infra.md). Tích hợp: [../../data-platform-docs/architecture.md](../../data-platform-docs/architecture.md).

## 1. Thành phần

| Thành phần | Tài nguyên | File |
|---|---|---|
| Mạng | VPC 10.45.0.0/16 hoặc subnet có sẵn | `terraform/network.tf` |
| SG | `<name>-airflow`: không ingress; rule trên SG Airbyte (8000), TiDB (4000), Dremio (9047, 32010) tùy chọn, chỉ khi chung VPC; VPC riêng thì rule thuộc `data-platform-network/` | `terraform/security.tf` |
| HTTPS public (tùy chọn) | ACM, ALB, DNS Cloudflare, bucket access log; [hướng dẫn](public-https.md) | `terraform/https.tf`, `terraform/modules/public_https/` |
| IAM | SSM core; S3 đọc DAG, RW log, đọc bucket validate; SSM Get/Put `/airflow-lab/<name>/secrets/*`; SSM Get client-id/secret của Airbyte | `terraform/iam_nodes.tf` |
| EC2 + EBS | `airflow-1` m6i.large; root 30 GiB; data 30 GiB | `terraform/nodes.tf` |
| S3 | dags (versioning, bản cũ 30 ngày), logs (versioning, 90d Glacier, 365d xóa); DAG mẫu upload bằng `aws_s3_object` | `terraform/storage.tf` |
| Bootstrap | user data gzip + SSM `<name>-configure` | `terraform/airflow.tf`, `templates/bootstrap.sh.tftpl` |
| Compose | api-server, scheduler, dag-processor, worker, triggerer, postgres, redis, init (profile) | `scripts/remote/docker-compose.yaml` |
| Image | base digest + providers ghim (constraints) | `scripts/remote/Dockerfile` |
| Dịch vụ | `airflow-lab-services` (up/down/start/stop/secrets/build/init/sync-dags) | `scripts/remote/airflow-lab-services.sh` |
| DAG | `airbyte_sync.py`, `health_check.py`, `lab_common/airbyte_jobs.py` | `dags/` |

## 2. Lựa chọn trong stack

| Chủ đề | Phương án | Chọn | Lý do |
|---|---|---|---|
| Triển khai | Compose / venv+systemd / Kubernetes / MWAA | **Compose** | Theo Compose chính thức 3.2, dễ tái lập, nhiều thành phần (api-server, dag-processor…) trong một file; venv phải tự quản 6 unit; K8s/MWAA đắt và không stop được (MWAA) |
| Executor | Local / Celery / Kubernetes | **Celery** | Tài liệu (DEV CeleryExecutor + Redis; HLD Celery/K8s); thêm worker khi mở rộng |
| Metadata DB | Postgres local / container / RDS | **Container Postgres 16 trên EBS** | Chi phí; SQLite bị loại (không chạy song song) |
| DAG | Local / S3 | **S3 + sync** | Thiết kế/DEV dùng S3 |
| Log | Local / S3 | **S3 remote + bản local** | DEV: `remote_log_conn_id=aws_s3` |
| Auth | Simple / FAB | **FAB** | Compose chính thức 3.2; user trong DB |

Giới hạn khi lên production: Compose một máy không HA; Postgres container không có backup tự động/Multi-AZ; Redis không persist; không autoscale worker (DEV dùng KEDA); nên chuyển sang Helm chart chính thức trên EKS + RDS như DEV.

## 3. Persistence

| Component | Data | Storage path | AWS storage | Stop/Start | Destroy |
|---|---|---|---|---|---|
| Postgres | Metadata: DAG run, task instance, Connection, Variable, user, XCom | `/airflow-data/postgres` | EBS | Giữ | **Mất** |
| Secrets | Fernet key, JWT secret, API secret, DB/admin password | `/airflow-data/secrets` (0700/0600) + SSM | EBS + Parameter Store | Giữ | EBS mất; SSM giữ |
| DAG | DAG files | S3 `dags/` → `/airflow-data/dags` | S3 + EBS | Giữ | S3 giữ (bucket có object) |
| Log task | Log | `/airflow-data/logs` + S3 `logs/` | EBS + S3 | Giữ | S3 giữ |
| Image | Image build + base | `/airflow-data/docker` | EBS | Giữ (không build lại) | Mất (build lại) |
| Redis | Hàng đợi Celery (tạm) | trong container, không persist | — | Mất (task được lập lịch lại) | — |
| Cache | `__pycache__`, pip cache | container | — | Mất | — |

## 4. Start / stop và graceful shutdown

| Thao tác | Luồng |
|---|---|
| `start` | Lịch trước → EC2 → SSM → `airflow-lab-services start` (hủy guard, `systemctl start airflow-lab` → `up`, chờ health) |
| Boot | docker (sau mount) → `airflow-lab.service` → `up` |
| Hết phiên / `stop` | Automation `stop --timeout 600` → `systemctl stop` → `down`: (1) dừng scheduler, dag-processor, triggerer (`-t 60`) → không lập lịch task mới; (2) dừng worker `-t 120` (Celery warm shutdown chờ task đang chạy); (3) api-server; (4) Redis, Postgres cuối (Postgres shutdown sạch) → `StopInstances` |
| Fallback | Quá timeout: `docker compose kill`; Automation lỗi: CLI `StopInstances` |

DAG đang chạy: task chưa xong sau drain bị đánh dấu lỗi/retry theo `retries`; DAG run tiếp tục khi start lại. Sensor `reschedule` không giữ worker nên không chặn drain.

## 5. Bảo mật

- Mặc định không ingress; api-server chỉ `127.0.0.1:8080`; Postgres/Redis không publish.
- Khi bật `enable_public_https`: api-server nghe mọi interface, SG node chỉ nhận TCP 8080 từ SG của ALB; ALB chặn `/execution` (API nội bộ của worker).
- IMDSv2 hop 2 (container trên bridge dùng instance role).
- Secret sinh trên node, không vào state/user data/.env Compose/log; file 0600; SecureString.
- Airflow chỉ đọc `client-id`/`client-secret` của Airbyte (không đọc admin password Airbyte).

## 6. Contract `lab_config`

`schema_version`, `account_id`, `region`, `name`, `airflow_version`, `airflow_image` (tag local), `control_node` (`airflow-1`), `nodes`, `ports.web` (8080), `dags_bucket`, `secrets_parameter_prefix`, `lifecycle`. Tham số phiên `/airflow-lab/<name>/session`, khóa `/airflow-lab/<name>/lock`.
