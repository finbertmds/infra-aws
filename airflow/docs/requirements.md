# Yêu cầu Airflow — tóm tắt

Phân tích đầy đủ và bảng chung: [../../data-platform-docs/requirements-traceability.md](../../data-platform-docs/requirements-traceability.md).

| ID | Yêu cầu | Nguồn | Triển khai | Trạng thái |
|---|---|---|---|---|
| AF-01 | Lập lịch DAG, gọi Airbyte | HLD §2.1, §5.1 | DAG `airbyte_sync` (provider chính thức) | Done |
| AF-02 | Version | LLD §6.1 (2.9) ↔ レポート C9 (3.2.0) | 3.2.2; precondition tag image = version | Resolved |
| AF-03 | CeleryExecutor + Redis | レポート C9 | Compose Celery + Redis 7.2.17 | Done |
| AF-04 | api-server 8080, scheduler, worker, triggerer | レポート C10-C13 | Có + dag-processor (bắt buộc ở Airflow 3) | Done |
| AF-05 | Sizing t3a.large / t3a.xlarge | LLD §6.1 | 1 × m6i.large (ví dụ `larger-worker`) | Deviation |
| AF-06 | RDS PostgreSQL | LLD §6.4 | Postgres 16 container trên EBS | Deviation |
| AF-07 | DAG từ S3 | レポート C15 | Bucket + timer sync | Done |
| AF-08 | Remote logging S3 | レポート C16 | `remote_logging`, `aws_default` instance role | Done |
| AF-09 | S3 versioning + lifecycle log | LLD §6.5 | Có | Done |
| AF-10 | Auth | レポート G10 (Simple) | FAB | Resolved |
| AF-11 | IMDSv2, gp3 mã hóa, AL2023 | LLD §6.1 | Có | Done |
| AF-12 | Credential Airbyte từ secret store | レポート C24 | SSM SecureString → `AIRFLOW_CONN_AIRBYTE_DEFAULT` | Partial |
| AF-13 | Python, providers, concurrency, retry | — | Python 3.12, constraints 3.2.2, concurrency 8, retry trong DAG | Assumption |
| AF-14 | CloudWatch alarm | LLD §10.1 | Không tạo | Not done |
| AF-15 | TiDB/Dremio | — | Rule SG tùy chọn, provider mysql | Optional |
