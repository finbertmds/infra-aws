# Chi phí — Airflow lab

> Region triển khai mặc định đã đổi sang Tokyo (`ap-northeast-1`). Bảng dưới giữ giá tham khảo Sydney, chưa cập nhật giá Tokyo; không dùng làm dự toán Tokyo.

Region ap-southeast-2, USD, on-demand, giá 2026-12-17. Nguồn và tổng toàn hệ thống: [../../data-platform-docs/cost-estimation.md](../../data-platform-docs/cost-estimation.md).

| Resource | Specification | Đơn giá | 4h × 20 ngày | 8h × 20 ngày | 24/7 | Stopped |
|---|---|---:|---:|---:|---:|---:|
| EC2 | m6i.large | $0.12/giờ | $9.60 | $19.20 | $87.60 | $0 |
| EBS | gp3 30 + 30 GiB | $0.096/GB-tháng | $5.76 | $5.76 | $5.76 | $5.76 |
| Public IPv4 | 1 IP khi chạy | $0.005/giờ | $0.40 | $0.80 | $3.65 | $0 |
| S3 | dags + logs (versioning) ~5 GB | $0.025/GB | ~$0.30 | ~$0.30 | ~$0.30 | ~$0.30 |
| SSM Automation | ~6 step/phiên | $0.002/step | $0.24 | $0.24 | $0 | $0 |
| **Tổng** | | | **$16.3** | **$26.3** | **$97.6** | **$6.1** |

Cấu hình `larger-worker` (m6i.xlarge $0.24/giờ): 4h × 20 ngày ≈ $25.9. File chi phí gốc (production, EKS + RDS + ALB + CloudFront/WAF, 24/7): $555.42/tháng. Secrets lưu SSM Standard (miễn phí) thay Secrets Manager ($0.40/secret-tháng theo trang giá AWS; không tra cứu riêng cho Sydney).
