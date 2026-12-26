# Hạ tầng Airbyte lab trên AWS

1 EC2 chạy Airbyte bằng abctl (kind), dữ liệu trên EBS riêng, logs/state và destination trên S3, truy cập qua SSM, tự tắt sau 4 giờ. Region mặc định `ap-northeast-1`. **Chưa có tài nguyên nào được triển khai.** Chi tiết: [docs/architecture.md](docs/architecture.md).

```mermaid
flowchart TB
    USER["Máy của bạn<br/>python3 scripts/lab.py start / stop / status / tunnel<br/>http://localhost:8000"]

    subgraph AWS["AWS — ap-northeast-1"]
        SSM["Systems Manager<br/>Session Manager · Run Command · port forwarding"]
        PARAM["Parameter Store<br/>session · lock · credentials (SecureString)"]
        TIMER["EventBridge Scheduler<br/>lịch một lần / phiên"]
        AUTO["SSM Automation airbyte-lab-stop"]
        S3SL["S3 state-logs<br/>90d IA · 365d xóa"]
        S3D["S3 destination<br/>30d IA"]

        subgraph VPC["VPC riêng 10.44.0.0/16 — hoặc subnet TiDB lab 10.42.1.0/24"]
            subgraph NODE["EC2 airbyte-1 · m6i.xlarge · AL2023 · SG không ingress"]
                SYSD["systemd airbyte-lab.service"]
                KIND["Docker → kind node airbyte-abctl-control-plane<br/>server · worker · workload-launcher · Temporal · Postgres<br/>:8000 (ingress)"]
                EBS[("EBS gp3 100 GiB /airbyte-data<br/>Docker data-root · abctl home (Postgres PV)")]
            end
            TIDB["TiDB lab tidb-1 :4000 (tùy chọn)"]
            AF["Airflow airflow-1 (tùy chọn)<br/>rule SG :8000 do stack airflow tạo"]
        end
    end

    USER -->|"SSM tunnel 8000"| SSM --> NODE
    USER --> TIMER
    USER --> PARAM
    TIMER -->|"hết phiên"| AUTO
    AUTO -->|"1. drain sync, stop kind (timeout)"| NODE
    AUTO -->|"2. StopInstances"| NODE
    SYSD --> KIND
    KIND --- EBS
    KIND -->|"instanceProfile (IMDSv2 hop 3)"| S3SL
    KIND -->|"S3 destination connector"| S3D
    KIND -->|"MySQL 4000"| TIDB
    AF -->|"HTTP 8000 /api/public/v1"| KIND
    NODE -->|"credentials (một chiều)"| PARAM
```

## Cấu hình mặc định

| Thành phần | Giá trị |
|---|---|
| EC2 | m6i.xlarge (4 vCPU / 16 GiB), AL2023, IMDSv2 hop 3, không key pair |
| Airbyte | chart V2 2.1.1 qua abctl v0.30.4; auth bật; `maxSyncWorkers = 2` |
| Đĩa | root gp3 30 GiB + data gp3 100 GiB (`aws_ebs_volume`, mã hóa) |
| S3 | state/logs + destination, SSE-S3, chặn public, TLS-only |
| Mạng | VPC riêng hoặc subnet TiDB lab; public IPv4 chỉ egress; không NAT |
| Tự tắt | 240 phút; drain sync 120 s; stop kind 180 s; tổng 600 s trước `StopInstances` |
| Chi phí | ≈ $32.8/tháng (4h × 20 ngày); ≈ $13.0/tháng stopped |

## Luồng mạng

| Luồng | Port |
|---|---|
| Laptop → SSM → airbyte-1 (UI/API) | 8000 |
| Internet → ALB → airbyte-1 (tùy chọn, `enable_public_https`) | 443 → 8000 |
| airflow-1 → airbyte-1 (public API v1) | 8000 (rule SG→SG, tùy chọn) |
| airbyte-1 → tidb-1 | 4000 (rule trên SG TiDB, tùy chọn) |
| airbyte-1 → S3, Docker Hub, GitHub, SSM | 443 egress |

## Vòng đời

| Thao tác | Luồng |
|---|---|
| `terraform apply` | EC2 chạy, bootstrap cài Docker/abctl, `abctl local install` nền; first-boot guard 240 phút |
| `start` | Lịch trước → bật EC2 → SSM → start unit → chờ API |
| Reboot | Unit tự chạy: `docker start` kind node (không cài lại) |
| Hết phiên / `stop` | Drain sync → stop kind node → `StopInstances` |
| `configure` | Chạy lại bootstrap; cài lại chart chỉ khi version/values đổi |
| `terraform destroy` | Xóa mọi thứ kể cả EBS data; giữ bucket có object và tham số SSM |
