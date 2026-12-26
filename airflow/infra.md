# Hạ tầng Airflow lab trên AWS

1 EC2 chạy Airflow 3.2.2 bằng Docker Compose (CeleryExecutor), dữ liệu trên EBS riêng, DAG và log trên S3, truy cập qua SSM, tự tắt sau 4 giờ. Region mặc định `ap-northeast-1`. **Chưa có tài nguyên nào được triển khai.** Chi tiết: [docs/architecture.md](docs/architecture.md).

```mermaid
flowchart TB
    USER["Máy của bạn<br/>python3 scripts/lab.py start / stop / status / tunnel<br/>http://localhost:8080"]

    subgraph AWS["AWS — ap-northeast-1"]
        SSM["Systems Manager<br/>Session Manager · Run Command · port forwarding"]
        PARAM["Parameter Store<br/>session · lock · secrets (SecureString)<br/>đọc: client Airbyte"]
        TIMER["EventBridge Scheduler"]
        AUTO["SSM Automation airflow-lab-stop"]
        S3DAG["S3 dags (versioning)"]
        S3LOG["S3 logs (90d Glacier · 365d)"]

        subgraph VPC["VPC riêng 10.45.0.0/16 — hoặc subnet chung TiDB lab 10.42.1.0/24"]
            subgraph NODE["EC2 airflow-1 · m6i.large · AL2023 · SG không ingress"]
                UNIT["systemd airflow-lab.service · airflow-lab-dag-sync.timer"]
                COMPOSE["Docker Compose<br/>api-server 127.0.0.1:8080 · scheduler · dag-processor<br/>triggerer · Celery worker · Redis · Postgres 16"]
                EBS[("EBS gp3 30 GiB /airflow-data<br/>postgres · dags · logs · secrets · docker")]
            end
            AB["Airbyte airbyte-1 :8000"]
            TIDB["TiDB tidb-1 :4000"]
            DR["Dremio dremio-1 :9047 / :32010"]
        end
    end

    USER -->|"SSM tunnel 8080"| SSM --> NODE
    USER --> TIMER
    TIMER -->|"hết phiên"| AUTO
    AUTO -->|"1. scheduler → worker drain → api → redis/postgres"| NODE
    AUTO -->|"2. StopInstances"| NODE
    UNIT --> COMPOSE
    COMPOSE --- EBS
    S3DAG -->|"aws s3 sync mỗi phút"| COMPOSE
    COMPOSE -->|"remote logging (instance role, hop 2)"| S3LOG
    COMPOSE -->|"HTTP 8000 /api/public/v1"| AB
    COMPOSE -.->|"MySQL 4000 (tùy chọn)"| TIDB
    COMPOSE -.->|"REST / Flight (tùy chọn)"| DR
    PARAM -->|"secrets, client Airbyte"| NODE
```

## Cấu hình mặc định

| Thành phần | Giá trị |
|---|---|
| EC2 | m6i.large (2 vCPU / 8 GiB), AL2023, IMDSv2 hop 2 |
| Airflow | 3.2.2 / Python 3.12, image local `airflow-lab:3.2.2-<hash>` |
| Đĩa | root gp3 30 GiB + data gp3 30 GiB (mã hóa) |
| Tự tắt | 240 phút; drain worker 120 s; tổng 600 s trước `StopInstances` |
| Chi phí | ≈ $16.3/tháng (4h × 20 ngày); ≈ $6.1/tháng stopped |

## Luồng mạng

| Luồng | Port |
|---|---|
| Laptop → SSM → airflow-1 | 8080 (localhost trên node) |
| airflow-1 → airbyte-1 | 8000 (rule do stack này thêm vào SG Airbyte) |
| airflow-1 → tidb-1 / dremio-1 | 4000 / 9047, 32010 (tùy chọn) |
| airflow-1 → S3, Docker Hub, GitHub, PyPI, SSM | 443 egress |

## Vòng đời

| Thao tác | Luồng |
|---|---|
| `terraform apply` | Upload DAG mẫu; EC2 chạy, bootstrap; first-boot guard 240 phút |
| `start` | Lịch trước → EC2 → SSM → unit → health |
| Reboot | Unit tự chạy `up` (không build/migrate lại) |
| Hết phiên / `stop` | Graceful theo thứ tự → `StopInstances` |
| `configure` | Chạy lại bootstrap; build lại image chỉ khi tag đổi |
| `terraform destroy` | Xóa mọi thứ kể cả EBS data; giữ bucket có object, tham số SSM |
