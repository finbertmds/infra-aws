# Ước tính chi phí — Data Platform lab

- Region: **ap-southeast-2** (cùng TiDB lab). Currency: **USD**, on-demand Linux, chưa gồm thuế.
- Pricing date: **2026-12-17**. 1 tháng = 730 giờ.
- Pricing source: bảng giá công khai AWS dùng cho trang pricing (`b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/...`: `ec2-ondemand-without-sec-sel/Asia Pacific (Sydney)/Linux`, `ebs.json`, `s3.json`), https://aws.amazon.com/vpc/pricing/ (public IPv4), https://aws.amazon.com/systems-manager/pricing/, https://aws.amazon.com/eventbridge/pricing/.

## 1. Đơn giá dùng trong tính toán (Sydney)

| Hạng mục | Đơn giá |
|---|---:|
| m6i.large (2 vCPU / 8 GiB) | $0.1200/giờ |
| m6i.xlarge (4 vCPU / 16 GiB) | $0.2400/giờ |
| t3.medium / t3.large / t3.xlarge (TiDB lab) | $0.0528 / $0.1056 / $0.2112 /giờ |
| r6i.2xlarge (Dremio) | $0.6040/giờ |
| EBS gp3 | $0.096/GB-tháng |
| EBS snapshot | $0.055/GB-tháng |
| S3 Standard | $0.025/GB-tháng; PUT $0.0055/1.000; GET $0.00044/1.000 |
| Public IPv4 (instance chạy) | $0.005/giờ |
| SSM Automation | $0.002/step; Parameter Store Standard (kể cả SecureString với khóa aws/ssm) miễn phí |
| EventBridge Scheduler | 14 triệu lần gọi/tháng miễn phí |

t3.medium = ½ t3.large theo bảng giá t3 (không đọc trực tiếp dòng t3.medium). Các t3 của TiDB lab chạy ở chế độ unlimited có thể phát sinh phí CPU credit khi tải cao — chưa tính.

## 2. Chi tiết theo tài nguyên (tháng, kịch bản 4 giờ × 20 ngày = 80 giờ)

| Resource | Specification | Quantity | Unit price | Monthly cost |
|---|---|---:|---:|---:|
| **Airbyte** EC2 | m6i.xlarge | 80 h | $0.24/h | $19.20 |
| Airbyte EBS | gp3 root 30 + data 100 GiB | 130 GB | $0.096 | $12.48 |
| Airbyte public IPv4 | 1 IP khi chạy | 80 h | $0.005 | $0.40 |
| Airbyte S3 | state/logs + destination ~10 GB + request | — | — | ~$0.50 |
| Airbyte SSM Automation | ~6 step × 20 phiên | 120 step | $0.002 | $0.24 |
| **Airbyte tổng** | | | | **$32.82** |
| **Airflow** EC2 | m6i.large | 80 h | $0.12/h | $9.60 |
| Airflow EBS | gp3 root 30 + data 30 GiB | 60 GB | $0.096 | $5.76 |
| Airflow public IPv4 | 1 IP | 80 h | $0.005 | $0.40 |
| Airflow S3 | dags + logs (versioning) ~5 GB | — | — | ~$0.30 |
| Airflow SSM Automation | | 120 step | $0.002 | $0.24 |
| **Airflow tổng** | | | | **$16.30** |
| **TiDB lab** EC2 | t3.medium + t3.xlarge + t3.large | 80 h | $0.3696/h | $29.57 |
| TiDB EBS | root 3×20 + data 20+100+20 | 200 GB | $0.096 | $19.20 |
| TiDB public IPv4 | 3 IP | 240 IP-h | $0.005 | $1.20 |
| TiDB SSM | | | | $0.24 |
| **TiDB tổng** | | | | **$50.21** |
| **Dremio lab** | theo [../dremio/docs/cost-estimation.md](../dremio/docs/cost-estimation.md) | | | **$61.60** |
| Shared | VPC, IGW, route, SG, S3 gateway endpoint, VPC peering | | $0 | $0 |
| Shared (thêm 2026-12-26, chưa cộng vào tổng) | Route 53 private zone | $0.50/zone/tháng, tối đa 3 zone | $1.50 | $1.50 |
| NAT Gateway, ALB, NLB, EKS, MWAA, RDS, CloudWatch Logs, Secrets Manager, KMS CMK | không tạo | 0 | — | $0 |

Công thức: `EC2 = giá/giờ × giờ chạy`; `IPv4 = 0.005 × số IP × giờ chạy`; `EBS = GB cấp phát × 0.096` (tính cả khi stopped); stopped = EBS + S3.

## 3. Tổng hợp

| Component | 4h/day | 8h/day | 24/7 | Stopped |
|---|---:|---:|---:|---:|
| Airbyte | $32.8 | $52.4 | $192.1 | $13.0 |
| Airflow | $16.3 | $26.3 | $97.6 | $6.1 |
| TiDB | $50.2 | $81.0 | $300.2 | $19.2 |
| Dremio | $61.6 | $110.5 | $457.3 | $12.6 |
| Shared | $0 | $0 | $0 | $0 |
| **Total** | **$160.9** | **$270.2** | **$1,047.1** | **$50.8** |

8h = 160 giờ/tháng, 24/7 = 730 giờ (không có phí SSM Automation vì không có phiên). Data transfer: kéo image/package là traffic vào (miễn phí); S3 cùng region miễn phí; traffic giữa các node cùng AZ, private IP miễn phí; tunnel SSM về laptop (vài GB) có thể tốn ~$0.1/GB — chưa tính.

## 4. Đối chiếu với file running cost gốc

`Airbyte_Airflow_TiDB_running_cost.xlsx` (công thức kiểm tra lại: `Airbyte Cost!D53 = SUM(E6:E52)`, `AirFlow Cost!D53 = SUM(E6:E52)`, `TiDB Cost!F43 = SUM(G6:G42)`, `Total Cost!B7 = SUM(B2:B6)`, JPY = USD × 159.01):

| Hệ thống | Gốc (24/7, production) | Lab 24/7 | Lab 4h×20 | Khác biệt chính |
|---|---:|---:|---:|---|
| Airbyte | $598.59 | $192.1 | $32.8 | Bỏ RDS ($223.23), EKS ($73), ALB ($18.13), WAF ($8.60), CloudFront, Route 53; 1 m6i.xlarge thay 2×t3a.large + m5.xlarge |
| Airflow | $555.42 | $97.6 | $16.3 | Bỏ RDS, EKS, ALB, WAF, CloudFront; 1 m6i.large thay 3×t3a.large |
| TiDB | $4,796.24 (After) / $3,381.44 (Before) | $300.2 | $50.2 | Lab 3 node t3 thay 3×r6g.2xlarge + 3×i3en.2xlarge + 2×i3.2xlarge + NLB |
| **Tổng** | **$5,950.25** (¥946,149) | $589.9 (không Dremio) | $99.3 (không Dremio) | Dremio không có trong file gốc |

Lưu ý file gốc: dòng EC2 Airbyte Worker và Airflow Worker giả định 20 giờ/ngày; các dòng khác 24/7.

## 5. Chi phí khi tất cả đã stop

≈ **$50.8/tháng**: EBS của 4 stack (≈ $49.9) + S3. Không phát sinh EC2, public IPv4, Scheduler, Parameter Store. Snapshot (nếu tạo) cộng thêm $0.055/GB-tháng dữ liệu đã dùng.
