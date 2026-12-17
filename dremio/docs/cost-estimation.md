# Ước tính chi phí AWS — Dremio lab

Ngày tra cứu giá: **2026-12-17**. Đơn vị USD, giá on-demand, Linux, chưa gồm thuế. 1 tháng = 730 giờ.

## Nguồn giá

| Hạng mục | Nguồn | Ghi chú |
|---|---|---|
| EC2 on-demand | Bảng giá công khai AWS dùng cho trang pricing: `https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ec2-ondemand-without-sec-sel/Asia%20Pacific%20(Sydney)/Linux/index.json` (và `(Tokyo)`) | Đọc trực tiếp từng region |
| EBS gp3, snapshot | `https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ebs.json` | Lọc theo region |
| S3 Standard, request | `https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/s3/USD/current/s3.json` | Lọc theo region |
| Public IPv4 | https://aws.amazon.com/vpc/pricing/ | $0.005/giờ, áp dụng mọi region thương mại |
| SSM Automation, Parameter Store | https://aws.amazon.com/systems-manager/pricing/ | $0.002/step; Parameter Store Standard miễn phí. Trang không ghi theo region |
| EventBridge Scheduler | https://aws.amazon.com/eventbridge/pricing/ | Free tier 14 triệu lần gọi/tháng |

Một nguồn bên thứ ba (instances.vantage.sh) trả về cùng một giá cho Sydney và Tokyo, trùng giá us-east-1; số liệu đó **không** được dùng.

## Đơn giá

| Hạng mục | ap-southeast-2 (Sydney) | ap-northeast-1 (Tokyo) |
|---|---:|---:|
| r6i.2xlarge (8 vCPU / 64 GiB) — mặc định | $0.6040/giờ | $0.6080/giờ |
| r6i.xlarge (4 vCPU / 32 GiB) — cấu hình tiết kiệm | $0.3020/giờ | $0.3040/giờ |
| r6a.2xlarge (8 vCPU / 64 GiB, AMD) | $0.5436/giờ | $0.5472/giờ |
| m6i.2xlarge (8 vCPU / 32 GiB) | $0.4800/giờ | $0.4960/giờ |
| t3.xlarge (4 vCPU / 16 GiB) — mức tối thiểu cho phép | $0.2112/giờ | $0.2176/giờ |
| EBS gp3 | $0.096/GB-tháng | $0.096/GB-tháng |
| gp3 IOPS > 3000 / throughput > 125 MiB/s | $0.006/IOPS-tháng; $0.048/MiBps-tháng (49.152/GiBps) | như Sydney |
| EBS snapshot | $0.055/GB-tháng | $0.050/GB-tháng |
| S3 Standard (50 TB đầu) | $0.025/GB-tháng | $0.025/GB-tháng |
| S3 GET / PUT (mỗi 1.000) | $0.00044 / $0.0055 | $0.00037 / $0.0047 |
| Public IPv4 (khi instance chạy) | $0.005/giờ | $0.005/giờ |

## Giả định

- Cấu hình mặc định: 1 × r6i.2xlarge, root gp3 30 GiB + data gp3 100 GiB (3000 IOPS / 125 MiB/s, không tính thêm).
- Public IPv4 tự cấp chỉ tính khi instance chạy (được giải phóng khi stop).
- Bucket lab 5 GB, vài nghìn request/tháng: < $0.20.
- Mỗi phiên tốn khoảng 6 step SSM Automation (~$0.012) và 1 lần gọi Scheduler (free tier); 20 phiên/tháng ≈ $0.24.
- Không có NAT Gateway, Load Balancer, VPC Interface Endpoint, CloudWatch Logs/Alarms, KMS CMK (stack không tạo các tài nguyên này). S3 gateway endpoint miễn phí.
- Data transfer: kéo image Docker (~1-2 GB) là traffic vào, miễn phí; đọc S3 trong cùng region miễn phí; dữ liệu qua SSM tunnel về laptop nhỏ (vài GB/tháng có thể phát sinh phí data transfer out, khoảng $0.1/GB, chưa đưa vào bảng).

## Chi phí theo kịch bản (cấu hình mặc định r6i.2xlarge)

| Kịch bản | Giờ chạy/tháng | EC2 | Public IPv4 | EBS 130 GB | S3 + SSM | **Tổng/tháng (Sydney)** | **Tổng/tháng (Tokyo)** |
|---|---:|---:|---:|---:|---:|---:|---:|
| 4 giờ/ngày × 20 ngày | 80 | $48.32 | $0.40 | $12.48 | ~$0.40 | **≈ $61.6** | **≈ $61.9** |
| 8 giờ/ngày × 20 ngày | 160 | $96.64 | $0.80 | $12.48 | ~$0.60 | **≈ $110.5** | **≈ $111.2** |
| 24/7 (không dùng lifecycle) | 730 | $440.92 | $3.65 | $12.48 | ~$0.20 | **≈ $457.3** | **≈ $460.2** |
| EC2 stopped, giữ dữ liệu | 0 | $0 | $0 | $12.48 | ~$0.13 | **≈ $12.6** | **≈ $12.6** |

Tokyo: EC2 $0.608/giờ (80 giờ = $48.64; 160 giờ = $97.28; 730 giờ = $443.84).

## Cấu hình tiết kiệm (r6i.xlarge, data 50 GiB — `examples/economy-32gb.tfvars.example`)

| Kịch bản | EC2 (Sydney) | EBS 80 GB | Tổng ≈ |
|---|---:|---:|---:|
| 4 giờ × 20 ngày | $24.16 | $7.68 | **$32.6** |
| 8 giờ × 20 ngày | $48.32 | $7.68 | **$57.2** |
| 24/7 | $220.46 | $7.68 | **$232.0** |
| Stopped | $0 | $7.68 | **$7.8** |

## Chi phí vẫn phát sinh khi EC2 stopped

- EBS root + data (gp3, theo dung lượng cấp phát, không theo dung lượng dùng): ~$12.5/tháng với cấu hình mặc định.
- Bucket S3 lab và mọi object trong đó.
- Snapshot EBS nếu đã tạo (`data_volume_final_snapshot = true` hoặc snapshot thủ công): tính theo dung lượng block đã dùng.
- Không phát sinh: EC2, public IPv4 (đã giải phóng), Scheduler, SSM Parameter Store Standard, security group, IAM, VPC, IGW, S3 gateway endpoint.

## So sánh với tài liệu dự án

`Airbyte_Airflow_TiDB_running_cost.xlsx` không có dòng Dremio. Ở cấu hình 4 giờ × 20 ngày, Dremio lab ≈ $62/tháng, nhỏ so với một EC2 chạy 24/7 trong bảng chi phí đó (ví dụ Airflow Worker t3a.large $61.95/tháng).

## Giảm chi phí thêm

- Dùng `r6a.2xlarge` (AMD, rẻ hơn ~10%) nếu chấp nhận khác CPU; Dremio chạy trên JVM x86_64 nên tương thích.
- Giảm `session_duration_minutes` hoặc chạy `lab.py stop` ngay khi xong việc.
- Không khuyến nghị Spot: Dremio giữ metadata trên EBS, gián đoạn giữa truy vấn làm mất job đang chạy, và tự tắt theo phiên đã giải quyết phần lớn chi phí.
- Xóa bucket lab / snapshot cũ khi không cần.
