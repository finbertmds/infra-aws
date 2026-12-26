# Kế hoạch: Airbyte lab trên AWS bằng Terraform

Ngày lập: 2026-12-17. Phạm vi: thiết kế, mã nguồn, tài liệu, kiểm tra cục bộ. Không deploy. Kế hoạch tổng: [../data-platform-docs/MASTER_PLAN.md](../data-platform-docs/MASTER_PLAN.md).

## 1. Executive summary

Dựng **Airbyte 2.1.1 Community** (cùng minor với DEV 2.1.0) bằng **abctl** trên **1 EC2 m6i.xlarge**, toàn bộ dữ liệu ứng dụng trên EBS riêng (Docker data-root + abctl home), logs/state và destination trên S3 với **instance profile** như thiết kế, không ingress, UI/API qua SSM. Tái sử dụng nguyên cơ chế phiên 4 giờ của TiDB/Dremio lab. Airflow gọi Airbyte qua public API v1 trong VPC; credential do Airbyte sinh, node chép vào SSM SecureString. Chi phí ≈ $32.8/tháng (4h × 20 ngày, Sydney).

## 2. Document analysis

Chi tiết: [../data-platform-docs/requirements-traceability.md §2](../data-platform-docs/requirements-traceability.md#2-yêu-cầu-tìm-được--airbyte). Điểm chính: vai trò ELT (HLD §6), version 2.1.0 community + auth (レポート), worker m5.xlarge (LLD §7.1), S3 logs/state + destination với instanceProfile (レポート C18-C20, LLD §7.5), API cho Airflow (LLD §7.3), TiDB :4000 (レポート C25), các luồng đã test (TiDB/S3 → S3/MySQL/TiDB). Không có: sync mode, CDC, tần suất, concurrency, retry.

## 3. Requirements traceability

[docs/requirements.md](docs/requirements.md) (AB-01…AB-19, nguồn, trạng thái); bảng chung và mâu thuẫn: [../data-platform-docs/requirements-traceability.md §4-§5](../data-platform-docs/requirements-traceability.md#4-bảng-truy-vết).

## 4. Existing Terraform analysis

| Component | TiDB | Dremio | Airbyte | Airflow | Reuse strategy |
|---|---|---|---|---|---|
| Cấu trúc | terraform/, scripts/lab.py, remote/, tests/, docs/ | giống | giống | giống + dags/ | Reuse |
| Terraform / provider | ≥1.14 / aws 6.46.0 | giống | giống | giống | Reuse |
| State | local | local riêng | local riêng | local riêng | Reuse (không chung state) |
| Region | ap-northeast-1 (Tokyo) | ap-southeast-2 | ap-northeast-1 (Tokyo) | ap-northeast-1 (Tokyo) | Dremio cần cấu hình cùng region khi tích hợp |
| Tag | Project, ManagedBy, TidbLabCluster | + SubSystem, Environment, DremioLabCluster | AirbyteLabCluster | AirflowLabCluster | Modify (tag riêng cho IAM) |
| VPC | 10.42/16, public subnet, IGW, không NAT | 10.43/16 + S3 GW endpoint, subnet có sẵn | 10.44/16, như Dremio | 10.45/16, như Dremio | Reuse pattern Dremio |
| SG | self-ref cổng TiDB | không ingress; rule vào SG TiDB | không ingress; rule 4000 vào SG TiDB | không ingress; rule vào SG Airbyte/TiDB/Dremio | Reuse pattern “consumer thêm rule” |
| IAM | SSM core | + S3 read | + S3 RW 2 bucket, SSM credentials path | + S3 dags/logs, SSM secrets | Modify |
| AMI | Ubuntu 22.04 | AL2023 | AL2023 | AL2023 | Reuse Dremio (theo LLD) |
| EBS | ebs_block_device | `aws_ebs_volume` + attachment | giống Dremio, 100 GiB | giống, 30 GiB | Reuse |
| Mount | dò NVMe, format nếu trống | giống, xfs, chờ 600 s | giống | giống | Reuse |
| User data | hostname, SSM, mount | + Docker, unit, gzip, guard, SSM configure doc | + daemon.json data-root, abctl sha256 | + Compose sha256, image build, timer | Reuse + New |
| SSM port forward | 4000 | 9047/31010/32010 | 8000 | 8080 | Modify |
| Parameter Store | session/lock | giống | + credentials | + secrets | Reuse + New |
| Automation / Scheduler | stop có timeout/fallback, `SessionId` | giống | giống, lệnh `airbyte-lab-services stop` | giống | Reuse |
| CLI Python | tidblab | dremiolab | airbytelab | airflowlab | Reuse (đổi tên) |
| Test | mock provider + unittest | giống + bash fakes | giống | giống + DAG/Compose | Reuse |

## 5. Architecture options

| Tiêu chí | **abctl trên EC2** | Helm trên k3s/kind tự dựng | Helm trên EKS (như DEV) | Docker Compose (LLD) |
|---|---|---|---|---|
| Còn được hỗ trợ | Có (cách single-node chính thức, chart V2) | Có (Helm chính thức) | Có | Không còn là cách triển khai được hỗ trợ |
| Chi phí 4h×20 | $32.8 | ~như abctl | EKS $73 + node 24/7 trừ khi scale về 0 | — |
| Vận hành | Thấp (1 lệnh install/update) | Trung bình | Cao | — |
| Persistence | PV local-path trong abctl home | tự cấu hình | EBS CSI / RDS | — |
| Start/stop | 1 instance | 1 instance | node group + control plane | — |

Chọn **abctl trên EC2**. Option A/B/C (tách hay gộp với Airflow, managed): [../data-platform-docs/architecture.md §5](../data-platform-docs/architecture.md#5-so-sánh-phương-án-triển-khai-option-abc) → chọn A (EC2 riêng).

## 6. Selected architecture

1 EC2 AL2023 + Docker (data-root trên EBS) + abctl v0.30.4 → kind → chart 2.1.1; S3 storage instanceProfile; unit systemd `airbyte-lab.service`; lifecycle như TiDB/Dremio.

## 7. Architecture diagram

[infra.md](infra.md#hạ-tầng-airbyte-lab-trên-aws).

## 8. AWS resource list

VPC/subnet/IGW/route/default SG/S3 GW endpoint (khi không có `existing_subnet_id`); SG + egress rule; rule client (tùy chọn); rule trên SG TiDB (tùy chọn); IAM role + profile + SSM core + inline policy; EC2; EBS + attachment; 2 S3 bucket + public access block + ownership + SSE + lifecycle + policy; 2 SSM document (configure, stop); Scheduler group; 2 IAM role + policy (automation, scheduler). Không: NAT, LB, EIP, RDS, EKS, KMS, CloudWatch.

## 9. EC2 sizing

| Lựa chọn | vCPU / RAM | Lý do |
|---|---|---|
| m6i.xlarge (mặc định) | 4 / 16 GiB | Bằng worker m5.xlarge của LLD; abctl khuyến nghị ≥ 4 CPU / 8 GB; kind + Temporal + Postgres + server ~6-8 GiB, còn chỗ cho 2 sync (`maxSyncWorkers=2`) |
| m6i.large + low_resource_mode | 2 / 8 GiB | Tối thiểu theo docs, không Connector Builder |
| Precondition | ≥ 8 GiB, ≥ 4 vCPU (2 với low-resource), x86_64 | Chặn cấu hình không chạy được |
| Đĩa | root 30 + data 100 GiB | Image Airbyte + connector hàng chục GB; PG nhỏ |

## 10. Software version matrix

| Thành phần | Version | Xác minh |
|---|---|---|
| Airbyte platform / chart V2 | 2.1.1 | index chart, sha256 chart khớp index |
| abctl | v0.30.4 | GitHub release, sha256 asset `bcd46d55…` |
| Docker | gói `docker` của AL2023 | dnf |
| Public API | v1 `/api/public/v1` | SDK `airbyte-api` 0.53.0 |
| Connector | source-tidb 0.3.5, source-mysql 3.53.13, destination-s3 1.10.2, destination-mysql 1.1.4 | registry OSS |
Ma trận toàn hệ thống: [MASTER_PLAN §8](../data-platform-docs/MASTER_PLAN.md#8-version-compatibility-matrix).

## 11. Network design

VPC riêng 10.44.0.0/16; :8000 chỉ mở cho SG Airflow và CIDR riêng tùy chọn; 4000 tới TiDB. Peering và rule liên VPC thuộc `data-platform-network/` (chung VPC là tùy chọn cũ). [../data-platform-docs/network-design.md](../data-platform-docs/network-design.md).

## 12. Security design

Không ingress, không SSH, `/0` bị từ chối; IMDSv2 (hop 3, đánh đổi có ghi chú); EBS/S3 mã hóa; S3 TLS-only, chặn public; credential sinh bởi Airbyte, lưu SecureString, không qua state/user data/log; `--insecure-cookies` chỉ an toàn sau tunnel localhost.

## 13. IAM permissions

Node: `AmazonSSMManagedInstanceCore`; S3 `ListBucket/GetBucketLocation/ListBucketMultipartUploads` + `Get/Put/DeleteObject/AbortMultipartUpload/ListMultipartUploadParts` trên 2 bucket lab; S3 read bucket nguồn; `ssm:PutParameter/GetParameter/AddTagsToResource` trên `/airbyte-lab/<name>/credentials/*`. Automation: stop instance theo tag, SendCommand tới instance này. Scheduler: chạy document stop. Operator: `operator_policy_json` (+ đọc credentials).

## 14. Storage và persistence

[docs/architecture.md §2](docs/architecture.md#2-persistence).

## 15. Bootstrap sequence

[docs/installation.md](docs/installation.md#trình-tự).

## 16. Integration design

- Airflow → Airbyte: public API v1, OAuth client credentials (client-id/secret từ `abctl local credentials` → SSM → Airflow connection `airbyte_default`). [../airflow/PLAN.md §16](../airflow/PLAN.md#16-integration-design).
- Airbyte → TiDB: source-tidb/source-mysql :4000; destination TiDB là câu hỏi mở. [docs/connectors.md](docs/connectors.md).
- Airbyte → S3: destination-s3, instance profile, bucket destination.

## 17. Start/Stop/Auto shutdown

[docs/architecture.md §3](docs/architecture.md#3-start--stop); thứ tự toàn hệ thống: [../data-platform-docs/operation-guide.md](../data-platform-docs/operation-guide.md).

## 18. Cost estimation

[docs/cost-estimation.md](docs/cost-estimation.md): $32.8 / $52.4 / $192.1 / $13.0 (4h, 8h, 24/7, stopped).

## 19. Terraform directory structure

```
airbyte/
├── README.md  PLAN.md  infra.md  .gitignore
├── docs/        requirements, architecture, installation, connectors, cost-estimation, troubleshooting
├── terraform/   terraform.tf providers.tf variables.tf locals.tf network.tf security.tf iam_nodes.tf
│                nodes.tf storage.tf airbyte.tf lifecycle.tf lab_config.tf outputs.tf
│                lab.auto.tfvars.example  templates/  examples/  tests/
├── scripts/     lab.py  airbytelab/  remote/airbyte-lab-services.sh
└── tests/       test_lifecycle test_ops_cli test_remote_scripts test_examples render_bootstrap
```

## 20. Implementation checklist

- [x] Phân tích tài liệu, TiDB/Dremio
- [x] Xác minh abctl, chart, connector, API (SDK)
- [x] Terraform, bootstrap, script node, CLI
- [x] Test Terraform/Python/bash, ShellCheck
- [x] Tài liệu
- [ ] Chạy thật trên AWS

## 21. Testing strategy

[../data-platform-docs/integration-test.md](../data-platform-docs/integration-test.md).

## 22. Risks và limitations

| Rủi ro | Giảm thiểu |
|---|---|
| Chưa chạy trên AWS; hành vi kind sau reboot chưa kiểm chứng | `up` tự `docker start` / cài lại; hướng dẫn kiểm chứng |
| Docker Hub rate limit khi cài | Retry; tùy chọn đăng nhập registry |
| Tên pod sync dùng để drain chưa kiểm chứng | Drain có timeout; vẫn `docker stop` graceful |
| Hop limit 3 cho phép mọi pod dùng role | Role tối thiểu |
| Destination TiDB không có trong registry | Câu hỏi mở; dùng S3/MySQL |
| Một node, không HA, không backup tự động | Snapshot; final snapshot |
| Chart 2.1.1 không có các bản vá mới hơn (2.6.x) | Đổi `airbyte_chart_version` sau khi kiểm tra |
| Ingress của abctl có thể chỉ nhận một số host → Airflow gọi bằng IP bị 404 (chưa kiểm chứng) | Biến `airbyte_ingress_host` (truyền `--host`, cài lại khi đổi) + dùng `private_dns_name` trong `airbyte_api_url` |
| S3 storage `instanceProfile` của chart 2.1.1 có thể cần thêm khóa (ví dụ `secretName`) — chỉ đối chiếu docs + values, chưa render chart | Kiểm tra `abctl-install.log`; tạm dùng `use_s3_storage = false` (MinIO trên EBS) |

## 23. Assumptions và open questions

Assumptions: ap-northeast-1; chart 2.1.1 (cùng minor DEV); 1 node m6i.xlarge; Postgres nội bộ thay RDS; S3 storage instanceProfile; `maxSyncWorkers=2`; Airflow là bộ lập lịch duy nhất.

Open questions: connector đích TiDB DEV đang dùng là gì; sync mode/CDC/tần suất thật; dữ liệu nguồn thật (SaaS/RDBMS nào); có cần nâng lên chart mới nhất (2.6.1) không; có cần RDS ngoài như thiết kế.
