# Phân tích tài liệu và truy vết yêu cầu — Airbyte & Airflow

Ngày phân tích: 2026-12-17. Nguồn: `C:\Users\RIKKEI\Documents\projects\35Airbyte_AirFlow` (6 file, không có file khác; không chỉnh sửa). Cách đọc: `openpyxl` (mọi sheet, cả công thức `data_only=False` và giá trị đã tính `data_only=True`), `PyMuPDF` (text từng trang + render trang có hình), giải nén và parse XML từng page của drawio. Phân tích Dremio: [../dremio/docs/requirements.md](../dremio/docs/requirements.md).

Không đọc được / thiếu: HLD trang 3, 11 và phần đầu trang 12 chỉ có tiêu đề (khoảng trắng lớn); trang 10 có một hình — đã render và đối chiếu với drawio `Multiple-VPC` (cùng nội dung). Sheet `アカウント＆ログイン` có cột mật khẩu trống trong bản đọc được; không chép bất kỳ thông tin đăng nhập nào.

## 1. Thời điểm và độ tin cậy của tài liệu

| Tài liệu | Ngày | Bản chất |
|---|---|---|
| 基本設計書 (HLD) ver1.0 | 2026-05-06 | Thiết kế mục tiêu (production) |
| 詳細設計書 (LLD) version1.0 | 2026-05-06 | Thiết kế mục tiêu; ghi rõ ID/IP là giá trị mẫu (§1.3) |
| drawio (Multiple-VPC, ORG) | — | Sơ đồ trùng hình HLD trang 10 |
| running_cost.xlsx | — | Ước tính chi phí production (24/7) |
| レポート.xlsx | 2026-06-02 | Trích xuất môi trường DEV **đang chạy** (Terraform state + TiUP) |
| Dremio PoC 報告書 | 2026-10-19 | Báo cáo PoC Dremio |

Khi mâu thuẫn, ưu tiên `レポート.xlsx` (mới hơn, phản ánh hệ thống thật) về version; ưu tiên HLD/LLD về nguyên tắc bảo mật và luồng dữ liệu.

## 2. Yêu cầu tìm được — Airbyte

| Hạng mục | Nội dung | Nguồn |
|---|---|---|
| Vai trò | ELT: đọc SaaS/RDBMS/file, ghi S3 và TiDB; Airflow gọi | HLD §2.1, §6.1; F-03, F-04, F-05 |
| Version / edition | 2.1.0, Helm chart 2.1.0, community, auth bật | レポート `3. Airbyte` C9; `1. 概要` C14 |
| Mô hình triển khai | HLD/LLD: EC2 Docker Compose (ECS tương lai); DEV: EKS 1.31 Helm | LLD §7.1; レポート `3. Airbyte` C6 |
| Sizing | LLD: Webserver/API t3a.large, Scheduler t3a.large, Worker m5.xlarge, gp3 100/100/30 GiB; DEV: static m5.xlarge ×2, jobs m5.2xlarge 2-10; cost: 2×t3a.large + m5.xlarge 20h/ngày (“40 task ~30min/task”) | LLD §7.1-7.2; レポート C10-C11; cost `Airbyte Cost` B41-D52 |
| OS | Amazon Linux 2023 | LLD §7.1 |
| Metadata DB | RDS PostgreSQL (LLD 15.x db.t3.large Multi-AZ 200 GiB; DEV 17.10, db.t3.large, internal DB tắt) | LLD §7.4; レポート C14-C16 |
| Log/state | S3 Logs & State; DEV `abt-dev-s3-state-logs`; lifecycle 90d→IA, 365d xóa | HLD §6.2; LLD §7.5; レポート C19 |
| Destination | S3 bucket (DEV `abt-dev-s3-destination`), lifecycle 30d→IA; TiDB | LLD §7.5; レポート C18 |
| Xác thực S3 | instanceProfile (IRSA), không access key | レポート C20 |
| API | LLD: ALB HTTPS:443 UI + :8001 API nội bộ, health `/api/v1/health`; DEV: CloudFront `/api/v1` | LLD §7.3; レポート C23 |
| Kết nối TiDB | host=NLB tdb-dev, port 4000, user airbyte (GRANT ALL) | レポート C25; `アカウント＆ログイン` D8 |
| Luồng đã test | TiDB → CSV(S3), TiDB → MySQL, TiDB → TiDB, S3 → MySQL, S3 → TiDB đều OK; đích TiDB tạo bảng raw (`_airbyte_ab_id`, `_airbyte_emitted_at`, `_airbyte_data` JSON) | レポート `6. テスト済みフロー` D8-E12 |
| Sync mode / CDC / tần suất / retry | **Không ghi** (chỉ ví dụ lịch hằng ngày 00:05) | HLD §8.2 |
| Hiệu năng | ELT ≥ 50 GB/giờ (production) | HLD §3.2 |
| Giám sát | CloudWatch; `abt-worker-job-fail` > 3/giờ; log ứng dụng 30 ngày | LLD §10.1-10.2 |
| Backup | RDS snapshot 7 ngày; EBS AWS Backup 30 ngày | LLD §11.1 |
| IAM | Worker: S3 state/dest R/W, Secrets Manager read, KMS, CloudWatch Logs | LLD §9.1-9.2 |

## 3. Yêu cầu tìm được — Airflow

| Hạng mục | Nội dung | Nguồn |
|---|---|---|
| Vai trò | Lập lịch/điều phối, gọi Airbyte API để đồng bộ | HLD §2.1, §5.1; F-01, F-02 |
| Version | LLD: Airflow 2.9 (user data); DEV: **3.2.0** | LLD §6.1; レポート `4. Airflow` C9, `1. 概要` C15 |
| Executor | HLD: Celery hoặc KubernetesExecutor; DEV: CeleryExecutor + Redis (KEDA) | HLD §5.2; レポート C9, C11 |
| Thành phần | Webserver (Airflow 3: apiServer port 8080), Scheduler (DEV 2 replica), Worker, Triggerer, Redis | HLD §5.2; レポート C10-C13 |
| Sizing | LLD: Web/Scheduler t3a.large, Worker t3a.xlarge; ASG 2/2/4, 2/2/2, 2/2/10; cost: 2×t3a.large + t3a.large 20h/ngày | LLD §6.1-6.2; cost `AirFlow Cost` |
| Metadata DB | RDS PostgreSQL (LLD 15.x db.t3.medium; DEV 17.10 db.t3.large Multi-AZ) | LLD §6.4; レポート C18-C20 |
| DAG | S3 (DEV `afl-dev-s3-dag`, gitSync tắt); EC2 sync từ S3 | HLD §5.2; LLD §6.5; レポート C15 |
| Log | Remote logging S3 `remote_log_conn_id=aws_s3`; lifecycle 90d→Glacier, 365d xóa | レポート C16; LLD §6.5 |
| Xác thực | DEV: SimpleAuthManager (admin); HLD: OIDC SSO khuyến nghị | レポート `アカウント＆ログイン` G10; HLD §9.3 |
| Tích hợp Airbyte | DAG gọi Airbyte API, credential từ Secrets Manager | レポート C24; HLD §6.3 |
| Python / providers | **Không ghi** | — |
| Task concurrency / retry | **Không ghi** | — |
| Giám sát | `afl-ec2-cpu-high` CPU > 80% 10 phút; `afl-alb-5xx-high` | LLD §10.1 |
| Backup | RDS 7 ngày; S3 versioning | LLD §6.5, §11.1 |

## 4. Bảng truy vết

Loại: **C** Confirmed · **A** Assumption · **R** Recommendation · **X** Conflict · **Q** Open question.

| ID | Component | Requirement | Loại | Source file | Page/Sheet/Cell | Implementation | Status |
|---|---|---|---|---|---|---|---|
| AB-01 | Airbyte | ELT nguồn → S3/TiDB | C | HLD | §2.1, §6.1, F-03/F-04 | Stack `airbyte/`, connector cấu hình trên UI | Done (hạ tầng) |
| AB-02 | Airbyte | Version 2.1.x community, auth bật | C | レポート | `3. Airbyte` C9 | `airbyte_chart_version = 2.1.1`, `global.auth.enabled = true` | Done |
| AB-03 | Airbyte | Triển khai Docker Compose (LLD) ↔ EKS (DEV) | X | LLD; レポート | §7.1; C6 | abctl (kind) trên 1 EC2 | Resolved (D-6) |
| AB-04 | Airbyte | Worker m5.xlarge 4 vCPU/16 GiB | C | LLD; cost | §7.1; `Airbyte Cost` D50 | `m6i.xlarge` (cùng 4/16, thế hệ mới, cùng giá) | Done |
| AB-05 | Airbyte | AL2023, gp3 mã hóa, IMDSv2 | C | LLD | §7.1 (bảng EC2) | AMI AL2023 SSM, gp3 encrypted, `http_tokens = required` | Done |
| AB-06 | Airbyte | Metadata RDS PostgreSQL | C/X | LLD; レポート | §7.4; C14 | Postgres nội bộ của chart trên EBS (lab) | Deviation (D-3) |
| AB-07 | Airbyte | Logs/state trên S3, instance profile | C | レポート; LLD | C19-C20; §7.5 | `global.storage.type = s3`, `authenticationType = instanceProfile`, bucket state/logs | Done |
| AB-08 | Airbyte | Destination bucket S3 | C | レポート; LLD | C18; §7.5 | Bucket destination + IAM; connector dùng instance profile | Done |
| AB-09 | Airbyte | Lifecycle state 90d IA / 365d; dest 30d IA | C | LLD | §7.5 | `aws_s3_bucket_lifecycle_configuration` | Done |
| AB-10 | Airbyte | Kết nối TiDB TCP 4000 | C | レポート; LLD | C25; §5.2 | `tidb_security_group_id` → rule 4000 | Done (TiDB lab) |
| AB-11 | Airbyte | API cho Airflow | C/X | LLD; レポート | §7.3; C23 | Public API `/api/public/v1` trên :8000 private, rule SG do Airflow stack | Done (D-7) |
| AB-12 | Airbyte | Không public UI; quản trị IP + MFA | C | HLD | §3.2, §9 | Không ingress; SSM tunnel | Done |
| AB-13 | Airbyte | Không dùng access key | C | レポート | C20 | Instance profile, hop limit 3 | Done |
| AB-14 | Airbyte | Secrets Manager cho credential | C | LLD | §12.3 | SSM SecureString (miễn phí), ghi bởi node | Partial (D-8) |
| AB-15 | Airbyte | Destination TiDB | C/Q | レポート | `6.` D10, D12 | Registry hiện không có destination-tidb; thử destination-mysql với TiDB | Open |
| AB-16 | Airbyte | Sync mode, CDC, tần suất, concurrency | Q→A | — | — | `max_sync_workers = 2`; CDC không cấu hình | Assumption |
| AB-17 | Airbyte | 50 GB/giờ | C | HLD | §3.2 | Không đạt mục tiêu này ở lab (1 node) | Not met (lab) |
| AB-18 | Airbyte | CloudWatch alarm job-fail | C | LLD | §10.1 | Không tạo; `lab.py logs`, UI | Not done (R) |
| AB-19 | Airbyte | Backup RDS/EBS | C | LLD | §11.1 | Snapshot thủ công / `data_volume_final_snapshot` | Partial |
| AF-01 | Airflow | Lập lịch DAG, gọi Airbyte | C | HLD | §2.1, §5.1, F-01 | DAG `airbyte_sync` (provider chính thức) | Done |
| AF-02 | Airflow | Version 2.9 (LLD) ↔ 3.2.0 (DEV) | X | LLD; レポート | §6.1; C9 | Airflow 3.2.2 | Resolved (D-5) |
| AF-03 | Airflow | CeleryExecutor + Redis | C | レポート; HLD | C9; §5.2 | Compose: Celery worker + Redis 7.2 | Done |
| AF-04 | Airflow | apiServer 8080, Scheduler, Worker, Triggerer | C | レポート | C10-C13 | Service api-server, scheduler, dag-processor, worker, triggerer | Done |
| AF-05 | Airflow | Web/Scheduler t3a.large, Worker t3a.xlarge | C/A | LLD | §6.1 | 1 × m6i.large (gộp); tùy chọn `larger-worker` m6i.xlarge | Deviation (lab) |
| AF-06 | Airflow | Metadata RDS PostgreSQL | C/X | LLD; レポート | §6.4; C18 | Postgres 16 container trên EBS | Deviation (D-3) |
| AF-07 | Airflow | DAG từ S3 | C | レポート; HLD | C15; §5.2 | Bucket dags + timer `aws s3 sync` mỗi phút | Done |
| AF-08 | Airflow | Remote logging S3 | C | レポート | C16 | `remote_logging = true`, `aws_default` (instance role) | Done |
| AF-09 | Airflow | S3 versioning, lifecycle logs 90d Glacier/365d | C | LLD | §6.5 | Versioning + lifecycle | Done |
| AF-10 | Airflow | Auth SimpleAuthManager (DEV) | C/X | レポート | `アカウント＆ログイン` G10 | FAB auth manager (Compose chính thức) | Resolved (D-10) |
| AF-11 | Airflow | IMDSv2, gp3 mã hóa, AL2023 | C | LLD | §6.1 | `http_tokens = required` hop 2, gp3 encrypted | Done |
| AF-12 | Airflow | Credential Airbyte từ Secrets Manager | C | レポート | C24 | SSM SecureString → connection env `AIRFLOW_CONN_AIRBYTE_DEFAULT` | Partial (D-8) |
| AF-13 | Airflow | Python, providers, concurrency, retry | Q→A | — | — | Python 3.12; providers theo constraints; concurrency 8; retry trong DAG | Assumption |
| AF-14 | Airflow | CloudWatch CPU alarm | C | LLD | §10.1 | Không tạo | Not done (R) |
| AF-15 | Airflow | Tích hợp TiDB/Dremio | — | — | Không có trong tài liệu | Rule SG tùy chọn, provider mysql | Optional |
| CM-01 | Chung | Tag Project/SubSystem/Environment/ManagedBy | C | LLD | §2.2 | `common_tags` | Done |
| CM-02 | Chung | Đặt tên `{system}-{env}-{service}` | C/X | LLD | §1.3, §2.1 | Quy ước repo lab (`<name>-<resource>`) | Resolved |
| CM-03 | Chung | Region ap-northeast-1 | C/X | HLD | §4.1, §12.1 | ap-southeast-2 (cùng TiDB lab; đã xác nhận cho Dremio) | Resolved (D-11) |
| CM-04 | Chung | Tài khoản/VPC riêng + peering | C/X | HLD; LLD | §4.1; §3, §4.5 | 1 VPC chung TiDB lab | Resolved (D-1) |
| CM-05 | Chung | NAT chỉ ở Airflow/Airbyte | C | HLD | §9.2 | Không NAT (public IP chỉ egress) | Deviation (chi phí) |
| CM-06 | Chung | Terraform ≥ 1.7, state S3 + DynamoDB | C | LLD | §12.1 | Terraform ≥ 1.14 (repo), state local riêng từng stack | Partial |
| CM-07 | Chung | Không hardcode ID/IP/credential | C (đề bài) | — | — | Mọi ID là biến có validation; secret sinh trên node | Done |
| CM-08 | Chung | Tự tắt 4 giờ, start/stop 1 lệnh | C (đề bài) | `tidb/` | `lifecycle.tf` | Tái sử dụng pattern TiDB/Dremio | Done |

## 5. Mâu thuẫn và lựa chọn

| # | Mâu thuẫn | Lựa chọn | Lý do |
|---|---|---|---|
| X-1 | Airflow 2.9 (LLD 2026-05-06) ↔ 3.2.0 (DEV 2026-06-02) | 3.2.2 | DEV mới hơn và đang chạy; không trộn cấu hình 2.x/3.x |
| X-2 | Airbyte Docker Compose (LLD) ↔ EKS Helm (DEV) | abctl | abctl là cài đặt single-node chính thức, dùng cùng chart V2 với DEV |
| X-3 | API Airbyte qua ALB :8001 (LLD) ↔ CloudFront `/api/v1` (DEV) ↔ HLD "private DNS qua peering" | `/api/public/v1` private IP | Đúng nguyên tắc private của HLD; là API mà provider Airbyte dùng |
| X-4 | SimpleAuthManager (DEV) ↔ FAB (Compose chính thức) | FAB | User nằm trong metadata DB, giữ qua restart; SimpleAuthManager chỉ cho dev |
| X-5 | PostgreSQL 15 (LLD) ↔ 17.10 (DEV) | 16.11 (container) | Version của Compose chính thức 3.2; nằm trong khoảng hỗ trợ 14-18 |
| X-6 | Đích TiDB đã test OK (DEV) ↔ registry không có destination-tidb | Câu hỏi mở | Có thể DEV dùng connector cũ/đã lưu trữ |
| X-7 | Bảng chi phí: Airbyte/Airflow chạy trên EKS nhưng vẫn tính EC2 riêng | Ghi nhận | Không ảnh hưởng lab |
