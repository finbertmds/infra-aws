# Yêu cầu Airbyte — tóm tắt

Phân tích đầy đủ (tài liệu nguồn, cách đọc, bảng truy vết AB-01…AB-19, mâu thuẫn X-1…X-7): [../../data-platform-docs/requirements-traceability.md](../../data-platform-docs/requirements-traceability.md). Bảng dưới chỉ nêu cách stack này đáp ứng từng mục.

| ID | Yêu cầu | Nguồn | Triển khai | Trạng thái |
|---|---|---|---|---|
| AB-02 | Airbyte 2.1.x community, auth | レポート `3. Airbyte` C9 | chart 2.1.1, `global.auth.enabled = true` | Done |
| AB-03 | Mô hình triển khai | LLD §7.1 ↔ レポート C6 | abctl trên 1 EC2 | Resolved |
| AB-04 | Worker 4 vCPU / 16 GiB | LLD §7.1 | m6i.xlarge; precondition ≥ 4 vCPU (hoặc 2 + low-resource) và ≥ 8 GiB | Done |
| AB-05 | AL2023, gp3 mã hóa, IMDSv2 | LLD §7.1 | Có | Done |
| AB-06 | Metadata DB | LLD §7.4 | Postgres nội bộ trên EBS | Deviation |
| AB-07 | Logs/state S3, instanceProfile | レポート C19-C20 | `global.storage` s3 + instanceProfile | Done |
| AB-08/09 | Destination S3 + lifecycle | LLD §7.5 | 2 bucket + lifecycle | Done |
| AB-10 | TiDB :4000 | レポート C25 | rule SG tùy chọn | Done |
| AB-11 | API cho Airflow | LLD §7.3 / レポート C23 | `/api/public/v1` :8000 private | Done |
| AB-12/13 | Không public, không access key | HLD §9; レポート C20 | Không ingress, instance profile | Done |
| AB-14 | Secrets Manager | LLD §12.3 | SSM SecureString | Partial |
| AB-15 | Destination TiDB | レポート `6.` | Không có destination-tidb trong registry | Open |
| AB-16 | Sync mode / CDC / tần suất | — | Không cấu hình bằng Terraform; xem connectors.md | Assumption |
| AB-17 | 50 GB/giờ | HLD §3.2 | Lab không nhắm mục tiêu này | Not met |
| AB-18/19 | Alarm, backup | LLD §10-11 | Không tạo; snapshot thủ công | Partial |
