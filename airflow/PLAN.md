# Kế hoạch: Airflow lab trên AWS bằng Terraform

Ngày lập: 2026-12-17. Phạm vi: thiết kế, mã nguồn, tài liệu, kiểm tra cục bộ. Không deploy. Kế hoạch tổng: [../data-platform-docs/MASTER_PLAN.md](../data-platform-docs/MASTER_PLAN.md).

## 1. Executive summary

Dựng **Apache Airflow 3.2.2** (cùng minor DEV 3.2.0) bằng **Docker Compose** theo file Compose chính thức 3.2 (CeleryExecutor + Redis + Postgres 16, FAB auth) trên **1 EC2 m6i.large**; image ghim digest + providers ghim theo constraints; DAG từ S3, log lên S3; secret sinh trên node (SSM SecureString), không bao giờ sinh lại; không ingress. DAG mẫu `airbyte_sync` dùng provider Airbyte chính thức để trigger, chờ và kiểm tra đích. Tái sử dụng cơ chế phiên 4 giờ. Chi phí ≈ $16.3/tháng (4h × 20 ngày).

## 2. Document analysis

[../data-platform-docs/requirements-traceability.md §3](../data-platform-docs/requirements-traceability.md#3-yêu-cầu-tìm-được--airflow): vai trò điều phối (HLD §5), Airflow 3.2.0 CeleryExecutor + Redis, apiServer :8080, scheduler, triggerer (レポート), DAG từ S3, remote logging S3 (レポート C15-C16), RDS PostgreSQL (LLD §6.4), S3 versioning/lifecycle (LLD §6.5), DAG gọi Airbyte API với credential từ secret store (レポート C24). Không có: Python, providers, concurrency, retry.

## 3. Requirements traceability

[docs/requirements.md](docs/requirements.md) (AF-01…AF-15); bảng chung: [../data-platform-docs/requirements-traceability.md](../data-platform-docs/requirements-traceability.md).

## 4. Existing Terraform analysis

Bảng so sánh TiDB/Dremio/Airbyte/Airflow: [../airbyte/PLAN.md §4](../airbyte/PLAN.md#4-existing-terraform-analysis). Riêng Airflow: dùng lại network/lifecycle/CLI của Dremio; mới: build image trên node, secret management, timer sync DAG, DAG mẫu, rule SG vào ba stack khác (pattern “consumer thêm rule” của Dremio → TiDB).

## 5. Architecture options

| Tiêu chí | **Compose trên EC2** | venv + systemd | Kubernetes (Helm) | MWAA |
|---|---|---|---|---|
| Đúng tài liệu (Celery, nhiều component) | Có, theo file chính thức | Có nhưng tự viết 6 unit | Có (như DEV) | Có |
| Chi phí 4h×20 | $16.3 | ~như Compose | EKS $73/tháng + node | Tính phí liên tục, không stop được |
| Vận hành | Thấp | Trung bình (Python env, upgrade) | Cao | Thấp nhưng ít kiểm soát |
| Persistence | EBS | EBS | PVC/RDS | Managed |
| Start/stop | Có | Có | Phức tạp | Không |

Executor: LocalExecutor ít thành phần hơn nhưng khác DEV; **CeleryExecutor** chọn để khớp DEV/HLD và mở rộng worker. KubernetesExecutor cần cluster. DB: **Postgres container** (SQLite không chạy song song; RDS đắt). Log: **S3 remote + local**. DAG: **S3 + sync**. Giới hạn production: [docs/architecture.md §2](docs/architecture.md#2-lựa-chọn-trong-stack). Option A/B/C toàn hệ thống: chọn A ([../data-platform-docs/architecture.md §5](../data-platform-docs/architecture.md#5-so-sánh-phương-án-triển-khai-option-abc)).

## 6. Selected architecture

1 EC2 AL2023 + Docker (data-root EBS) + Compose v5.8.1 (sha256) + image local; unit `airflow-lab.service` + timer sync DAG; lifecycle như TiDB/Dremio.

## 7. Architecture diagram

[infra.md](infra.md).

## 8. AWS resource list

VPC/subnet/IGW/route/default SG/S3 GW endpoint (khi không có subnet sẵn); SG + egress; tối đa 4 rule trên SG Airbyte/TiDB/Dremio; IAM role + profile + policy; EC2; EBS + attachment; 2 bucket (versioning, SSE, chặn public, ownership, lifecycle, TLS-only policy) + object DAG mẫu; 2 SSM document; Scheduler group; 2 role/policy lifecycle.

## 9. EC2 sizing

m6i.large 2 vCPU / 8 GiB: Compose chính thức cần ≥ 4 GB; ước lượng api-server ~1 GiB, scheduler ~0.5-1, dag-processor ~0.5, triggerer ~0.3, worker (8 slot, DAG chỉ gọi API) ~1-2, Postgres ~0.3, Redis < 0.1 → ~4-5 GiB. Precondition ≥ 2 vCPU, ≥ 8 GiB, x86_64. Nặng hơn: `larger-worker` (m6i.xlarge, như Worker t3a.xlarge của LLD). Đĩa data 30 GiB (image ~3 GB, Postgres, log).

## 10. Software version matrix

| Thành phần | Version |
|---|---|
| Airflow / Task SDK / Python | 3.2.2 / 1.2.2 / 3.12 |
| Image | `apache/airflow:3.2.2-python3.12@sha256:bbe58e32…` |
| providers-airbyte / airbyte-api | 5.4.2 / 0.53.0 |
| providers-amazon / mysql / fab / celery / standard | 9.29.0 / 6.6.0 / 3.6.4 / 3.20.0 / 1.13.1 |
| Postgres / Redis | 16.11-bookworm / 7.2.17-bookworm (digest) |
| Docker Compose | v5.8.1 |
| Airbyte platform (đích API) | 2.1.1, public API v1 |
Toàn hệ thống: [MASTER_PLAN §8](../data-platform-docs/MASTER_PLAN.md#8-version-compatibility-matrix). Không trộn cấu hình 2.x: dùng `api-server` (không `webserver`), `dag-processor`, `AIRFLOW__API_AUTH__JWT_SECRET`, `airflow.sdk`.

## 11. Network design

VPC riêng, nối bằng `data-platform-network/` (từ 2026-12-26). Tùy chọn cũ: subnet chung TiDB lab; rule SG→SG tới Airbyte 8000 (bắt buộc cho DAG mẫu), TiDB 4000 và Dremio 9047/32010 (tùy chọn); precondition cùng VPC. [../data-platform-docs/network-design.md](../data-platform-docs/network-design.md).

## 12. Security design

Không ingress; api-server `127.0.0.1`; Postgres/Redis không publish; IMDSv2 hop 2; EBS/S3 mã hóa; secret: Fernet key, JWT secret, API secret key, Postgres password, admin password — sinh bằng `openssl rand` trên node, file 0600 trên EBS + SSM SecureString, không trong state/user data/.env/log; credential Airbyte đọc từ SSM; TiDB credential nhập trong Airflow Connection (mã hóa bằng Fernet); AWS access bằng instance profile.

## 13. IAM permissions

Node: SSM core; `s3:ListBucket/GetBucketLocation` (dags, logs), `s3:GetObject` (dags), `s3:Get/Put/DeleteObject` (logs), read bucket validate; `ssm:Get/PutParameter` `/airflow-lab/<name>/secrets/*`; `ssm:GetParameter` client-id/client-secret của Airbyte. Operator: `operator_policy_json` + đọc `admin-password`.

## 14. Storage và persistence

[docs/architecture.md §3](docs/architecture.md#3-persistence).

## 15. Bootstrap sequence

[docs/installation.md](docs/installation.md).

## 16. Integration design

- **Airflow → Airbyte**: provider chính thức `apache-airflow-providers-airbyte` 5.4.2 (bản trong constraints 3.2.2) dùng SDK `airbyte-api` 0.53.0 → public API v1: token `POST /applications/token` (client credentials), `GET /health`, `POST /jobs`, `GET /jobs/{id}`, `GET /jobs?connectionId&status`, `DELETE /jobs/{id}` (đã đọc mã hook và SDK). Connection `airbyte_default` từ biến môi trường: host `http://<ip>:8000/api/public/v1`, schema `/api/public/v1/applications/token`, login/password = client id/secret.
- Trigger: `ProviderJobsClient.trigger_or_reuse` — liệt kê job pending/running/incomplete của connection, tái sử dụng nếu có (retry không trùng), nếu không `submit_sync_connection`. Chờ: `AirbyteJobSensor` (reschedule, timeout 2 giờ), callback hủy job khi fail. Validate: `S3Hook.list_keys`.
- **Airflow → TiDB/Dremio/S3**: provider mysql + amazon trong image; rule SG tùy chọn; quyền S3 đọc bucket validate. Không có DAG mẫu ghi TiDB (không có yêu cầu).
- Compatibility: provider 6.x đòi `airbyte-api` 1.x; giữ 5.4.2 theo constraints để không phá cây phụ thuộc đã test của Airflow 3.2.2.

## 17. Start/Stop/Auto shutdown

[docs/architecture.md §4](docs/architecture.md#4-start--stop-và-graceful-shutdown); thứ tự toàn hệ thống và rủi ro timer: [../data-platform-docs/operation-guide.md](../data-platform-docs/operation-guide.md).

## 18. Cost estimation

[docs/cost-estimation.md](docs/cost-estimation.md): $16.3 / $26.3 / $97.6 / $6.1.

## 19. Terraform directory structure

```
airflow/
├── README.md  PLAN.md  infra.md  .gitignore
├── docs/        requirements, architecture, installation, dag-development, cost-estimation, troubleshooting
├── terraform/   terraform.tf providers.tf variables.tf locals.tf network.tf security.tf iam_nodes.tf
│                nodes.tf storage.tf airflow.tf lifecycle.tf lab_config.tf outputs.tf
│                lab.auto.tfvars.example  templates/  examples/  tests/
├── dags/        airbyte_sync.py  health_check.py  lab_common/  .airflowignore
├── scripts/     lab.py  airflowlab/  remote/{airflow-lab-services.sh, docker-compose.yaml, Dockerfile}
└── tests/       test_lifecycle test_ops_cli test_remote_scripts test_airbyte_jobs test_dags test_examples render_bootstrap
```

## 20. Implementation checklist

- [x] Version, image digest, constraints, provider/SDK source xác minh
- [x] Terraform, bootstrap, Compose, script, CLI, DAG
- [x] Test Terraform/Python/bash/Compose/DAG (stub)
- [x] Tài liệu
- [ ] Import DAG bằng Airflow thật; chạy trên AWS

## 21. Testing strategy

[../data-platform-docs/integration-test.md](../data-platform-docs/integration-test.md).

## 22. Risks và limitations

| Rủi ro | Giảm thiểu |
|---|---|
| DAG chưa import bằng Airflow thật | Import đã đối chiếu với Task SDK 1.2.2 / provider 5.4.2 (đọc mã); test stub; `RealAirflowImportTests` khi có Airflow |
| Compose v5 (mới) với file Compose chính thức viết cho v2 | Cú pháp chuẩn compose-spec; kiểm chứng `docker compose config` trên node |
| Build image cần PyPI/GitHub | Chỉ khi tag đổi; image giữ trên EBS |
| 2 vCPU có thể chậm khi nhiều task | `larger-worker` |
| Mất cả EBS lẫn SSM secret → DB cũ không mở được | Không xóa tham số SSM; snapshot |
| Timer tự tắt độc lập với Airbyte | Thứ tự và độ dài phiên trong operation-guide |
| Không HA, không alarm, không backup tự động | Ghi nhận; snapshot |

## 23. Assumptions và open questions

Assumptions: ap-northeast-1; Airflow 3.2.2; CeleryExecutor 1 worker; FAB auth; Postgres container; DAG chỉ điều phối Airbyte; Airflow là bộ lập lịch duy nhất của sync.

Open questions: DAG thật của DEV (tên, lịch, số task — cost sheet ghi “40 task ~30 phút/task”); có cần SimpleAuthManager như DEV; có cần SSO/OIDC; Airflow có cần truy vấn TiDB/Dremio trực tiếp; chính sách retry/SLA của pipeline.
