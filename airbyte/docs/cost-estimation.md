# Chi phí — Airbyte lab

> Region triển khai mặc định đã đổi sang Tokyo (`ap-northeast-1`). Bảng dưới giữ giá tham khảo Sydney, chưa cập nhật giá Tokyo; không dùng làm dự toán Tokyo.

Region ap-southeast-2, USD, on-demand, giá 2026-12-17. Nguồn, công thức và tổng toàn hệ thống: [../../data-platform-docs/cost-estimation.md](../../data-platform-docs/cost-estimation.md).

| Resource | Specification | Đơn giá | 4h × 20 ngày | 8h × 20 ngày | 24/7 | Stopped |
|---|---|---:|---:|---:|---:|---:|
| EC2 | m6i.xlarge | $0.24/giờ | $19.20 | $38.40 | $175.20 | $0 |
| EBS | gp3 30 + 100 GiB | $0.096/GB-tháng | $12.48 | $12.48 | $12.48 | $12.48 |
| Public IPv4 | 1 IP khi chạy | $0.005/giờ | $0.40 | $0.80 | $3.65 | $0 |
| S3 | state/logs + destination ~10 GB | $0.025/GB | ~$0.50 | ~$0.50 | ~$0.50 | ~$0.50 |
| SSM Automation | ~6 step/phiên | $0.002/step | $0.24 | $0.24 | $0 | $0 |
| **Tổng** | | | **$32.8** | **$52.4** | **$192.1** | **$13.0** |

Cấu hình `low-resource` (m6i.large, $0.12/giờ): 4h × 20 ngày ≈ $23.2. File chi phí gốc (production, EKS + RDS + ALB + CloudFront/WAF, 24/7): $598.59/tháng.

Tùy chọn HTTPS public (`enable_public_https`) thêm ALB theo giờ/LCU và public IPv4, tính phí cả khi EC2 stopped; chưa có trong bảng.

Không phát sinh ở cấu hình mặc định: NAT Gateway, ALB, EKS, RDS, CloudWatch Logs, Secrets Manager, KMS CMK (stack không tạo). Snapshot nếu dùng: $0.055/GB-tháng.
