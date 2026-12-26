# Kiến trúc chi tiết — Airbyte lab

Tổng quan: [../infra.md](../infra.md). Tích hợp: [../../data-platform-docs/architecture.md](../../data-platform-docs/architecture.md).

## 1. Thành phần

| Thành phần | Tài nguyên | File |
|---|---|---|
| Mạng | VPC 10.44.0.0/16 (mặc định) hoặc subnet có sẵn | `terraform/network.tf`, `locals.tf` |
| SG | `<name>-airbyte`: không ingress; rule client CIDR tùy chọn (port 8000); rule 4000 trên SG TiDB tùy chọn | `terraform/security.tf` |
| IAM | Role node: SSM core, S3 RW 2 bucket lab, S3 read bucket nguồn, SSM Put/Get `/airbyte-lab/<name>/credentials/*` | `terraform/iam_nodes.tf` |
| EC2 + EBS | `airbyte-1` m6i.xlarge; root 30 GiB; data `aws_ebs_volume` 100 GiB + attachment `/dev/sdf` | `terraform/nodes.tf` |
| S3 | state/logs (90d IA, 365d xóa), destination (30d IA); SSE-S3, chặn public, TLS-only | `terraform/storage.tf` |
| Bootstrap | user data gzip (first-boot) + SSM Command `<name>-configure` (configure) | `terraform/airbyte.tf`, `templates/bootstrap.sh.tftpl` |
| Dịch vụ | `airbyte-lab.service` (oneshot) → `airbyte-lab-services up/down` → abctl / kind | `scripts/remote/airbyte-lab-services.sh` |
| Lifecycle | Scheduler group, Automation `<name>-stop`, role, `operator_policy_json` | `terraform/lifecycle.tf` |
| CLI | `scripts/lab.py` (`airbytelab`) | `scripts/airbytelab/` |

Bên trong kind (do chart 2.1.1 tạo, namespace `airbyte-abctl`): server (UI + API), worker, workload-launcher, workload-api, cron, Temporal, Postgres (`airbyte/db`), connector pod theo job. Với `use_s3_storage = true` MinIO không được dùng.

## 2. Persistence

| Component | Data | Storage path | AWS storage | Stop/Start | Destroy |
|---|---|---|---|---|---|
| Airbyte Postgres | Metadata: workspace, source/destination config (secret mã hóa), connection, sync state, job history | `/airbyte-data/abctl-home/.airbyte/abctl/data` (local-path PV) | EBS data | Giữ | **Mất** (trừ final snapshot) |
| Kind node | etcd (k8s secret `airbyte-auth-secrets`: admin password, client API), containerd images | `/airbyte-data/docker` | EBS data | Giữ | Mất |
| Log, state, workload output | Log sync, state | `s3://<state-logs>` | S3 | Giữ | Giữ (bucket không force destroy) |
| Dữ liệu sync | File đích | `s3://<destination>` | S3 | Giữ | Giữ |
| Credential copy | email, password, client-id/secret | SSM `/airbyte-lab/<name>/credentials/*` | Parameter Store | Giữ | Giữ (không thuộc state) |
| Cấu hình node | values.yaml, env, unit, abctl | `/airbyte-data/config`, `/etc/airbyte-lab`, `/usr/local/bin` | EBS | Giữ / tạo lại bằng `configure` | Tạo lại khi apply |
| Log cài đặt | abctl output | `/airbyte-data/logs` | EBS | Giữ | Mất |
| Temp | file credential tạm | `/run/airbyte-lab` (tmpfs) | RAM | Mất (cố ý) | — |

## 3. Start / stop

| Thao tác | Luồng |
|---|---|
| `lab.py start` | Lịch Scheduler trước → `StartInstances` → SSM online → `airbyte-lab-services start` (hủy guard, `systemctl start airbyte-lab`, chờ API) |
| Boot | `docker.service` (sau khi `/airbyte-data` mount) → `airbyte-lab.service` → `up`: `docker start` kind node (hoặc cài nếu chưa) → health → credential sync |
| Hết phiên / `lab.py stop` | Automation: `airbyte-lab-services stop --timeout 600` → `systemctl stop` → `down`: chờ pod `replication-job*` tối đa `sync_drain_seconds` (120 s) → `docker stop -t 180` kind node (systemd trong node dừng kubelet, Postgres nhận SIGTERM) → `StopInstances` (kể cả khi bước trước lỗi) |
| Fallback | Quá timeout: `docker kill`; Automation lỗi: CLI gọi `StopInstances` |

Job đang chạy và job pending: sync bị ngắt sau thời gian drain được Airbyte đánh dấu thất bại và retry ở lần sync sau; không mất cấu hình. Tên pod dùng để nhận biết sync (`replication-job`, `orchestrator-repl`) chưa được kiểm chứng trên 2.1.1 — nếu không khớp, drain kết thúc ngay và chỉ còn `docker stop` graceful.

## 4. Bảo mật

- Mặc định không ingress; UI/API qua SSM tunnel. Tùy chọn ALB HTTPS: [public-https.md](public-https.md). Airflow vào :8000 chỉ qua rule SG→SG do stack airflow tạo.
- IMDSv2 bắt buộc, hop limit 3 (pod trong kind cần 2 hop thêm). Đánh đổi: mọi pod trên node dùng được instance role → role chỉ có quyền tối thiểu.
- Không access key. Credential Airbyte do Airbyte sinh, chép sang SecureString (khóa `aws/ssm`), không vào state/user data/log.
- `--insecure-cookies`: UI chạy HTTP sau tunnel `localhost`. Khi bật HTTPS public, values đặt lại cookie `Secure`.

## 5. Contract `lab_config`

`schema_version`, `account_id`, `region`, `name`, `airbyte_chart`, `abctl_version`, `control_node` (`airbyte-1`), `nodes`, `ports.web` (8000), `credentials_parameter_prefix`, `lifecycle` (cùng khóa với Dremio/TiDB). Tham số phiên `/airbyte-lab/<name>/session`, khóa `/airbyte-lab/<name>/lock`.

## 6. Mở rộng

- Tăng `instance_type` (stopped), tăng `max_sync_workers`.
- External DB (RDS) theo thiết kế: values `global.database.*` + `postgresql.enabled=false` (chart V2) — chưa triển khai.
- Nhiều node / production: Helm chart V2 trên EKS như DEV.
