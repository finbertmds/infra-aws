# 07. Cost estimation (ap-northeast-1)

Ngày tính: **2026-12-17**. Model tính toán: `docs/cost/cost_model.py` (có thể chạy lại khi đổi giả định hoặc đơn giá).

## 1. Nguồn đơn giá và tỷ giá

| Nguồn | URL | Ngày lấy | publicationDate |
|---|---|---|---|
| AWS Price List (bulk API), region `ap-northeast-1` | `https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/ap-northeast-1/index.json`, với `<service>` ∈ AWSGlue, AmazonS3, AmazonStates, AWSEvents, AWSSecretsManager, AmazonVPC, AmazonCloudWatch, AmazonSNS, AWSQueueService, awskms, AWSLambda, AmazonEC2 | 2026-12-17 | 2026-12-10 … 2026-12-17 |
| TiDB Cloud Dedicated | https://www.pingcap.com/tidb-cloud-dedicated-pricing-details/ | 2026-12-17 | — |
| Tỷ giá | ECB reference rate qua `https://api.frankfurter.dev/v1/latest?base=USD&symbols=JPY` | 2026-12-16 | **1 USD = 162.01 JPY** |

Đơn giá AWS đã dùng (Tokyo, USD):

| Service | Unit price | Usage type |
|---|---|---|
| Glue ETL / Python Shell (Glue ≤ 5.x) | 0.44 / DPU-hour | `APN1-ETL-DPU-Hour` |
| Glue ETL **Glue 6.0+** | **0.308** / DPU-hour | `APN1-ETL-DPU-Hour-Gen2` |
| Glue Flex Glue 6.0+ | 0.203 / DPU-hour | `APN1-ETL-Flex-DPU-Hour-Gen2` |
| S3 Standard | 0.025 / GB-month (50 TB đầu), 0.024 (450 TB tiếp) | `APN1-TimedStorage-ByteHrs` |
| S3 Standard-IA | 0.0138 / GB-month | `APN1-TimedStorage-SIA-ByteHrs` |
| S3 PUT/COPY/POST/LIST | 0.0047 / 1,000 | `APN1-Requests-Tier1` |
| S3 GET | 0.0037 / 10,000 | `APN1-Requests-Tier2` |
| Step Functions Standard | 0.000025 / state transition | `APN1-StateTransition` |
| EventBridge events | 1.00 / triệu (custom/partner, dùng làm cận trên) | `APN1-Event-64K-Chunks` |
| EventBridge Scheduler | 1.25 / triệu invocation (sau 14 triệu miễn phí) | `APN1-ScheduledInvocation` |
| Secrets Manager | 0.40 / secret-month; 0.05 / 10,000 API | |
| VPC interface endpoint | 0.014 / giờ / AZ; 0.01 / GB (1 PB đầu) | `APN1-VpcEndpoint-Hours`, `-Bytes` |
| NAT Gateway | 0.062 / giờ; 0.062 / GB | `APN1-NatGateway-Hours`, `-Bytes` |
| Regional data transfer (inter-AZ) | 0.01 / GB | `APN1-DataTransfer-Regional-Bytes` |
| CloudWatch Logs | 0.76 / GB ingest; 0.033 / GB-month lưu trữ | |
| CloudWatch alarm | 0.10 / alarm-month | |
| SNS | 0.50 / triệu request (sau 1 triệu) | |
| SQS standard | 0.40 / triệu request | |
| KMS | 1.00 / CMK-month; 0.03 / 10,000 request | |
| Lambda | không sử dụng | |

> Chưa áp dụng free tier (nếu áp dụng thì Small sẽ thấp hơn). Chưa có thuế.

## 2. Giả định workload

| Item | Small | Medium | Large |
|---|---|---|---|
| Files/day | 10 | 100 | 1,000 |
| Average file size | 10 MB | 100 MB | 1 GB |
| Batch executions/day | 10 | 50 | 100 |
| Python Shell runs/day × DPU × phút | 8 × 0.0625 × 5 | 40 × 0.0625 × 10 | 50 × 1 × 10 |
| Spark runs/day × DPU × phút (Glue 6.0) | 2 × 2 × 5 | 10 × 4 × 15 | 50 × 10 × 30 |
| Log/run | 2 MB | 5 MB | 10 MB |
| S3 requests/file | 5 PUT + 20 GET | ← | ← |
| State transitions/execution | 5 | ← | ← |
| Storage | 1 tháng dữ liệu × 2 (raw + archive) ở Standard | ← | ← |
| Network | 2 interface endpoint × 2 AZ, TiDB PrivateLink 2 AZ, không NAT | ← | ← |

Thời gian chạy của Large là **giả định chưa được benchmark**: khoảng 20 GB mỗi lần Spark chạy với 10 G.1X trong 30 phút.

## 3. Chi phí AWS hằng tháng (USD)

Công thức:

- Glue = runs/day × 30 × DPU × max(phút, 1)/60 × đơn giá.
- S3 = GB × 0.025 + PUT/1000 × 0.0047 + GET/10000 × 0.0037.
- Endpoint = số endpoint × AZ × 730 h × 0.014 + GB × 0.01.

| Item | Small | Medium | Large |
|---|---:|---:|---:|
| Glue Python Shell | 0.55 | 5.50 | 110.00 |
| Glue Spark 6.0 (Standard) | 3.08 | 92.40 | 2,310.00 |
| S3 storage (raw + archive, tháng đầu) | 0.15 | 14.65 | 1,491.20 |
| S3 requests | 0.01 | 0.09 | 0.93 |
| Step Functions | 0.04 | 0.19 | 0.38 |
| EventBridge + Scheduler | 0.00 | 0.00 | 0.03 |
| Lambda | — | — | — |
| SQS (DLQ) | 0.00 | 0.00 | 0.00 |
| CloudWatch Logs + 8 alarms | 1.30 | 7.09 | 25.97 |
| SNS | 0.00 | 0.00 | 0.00 |
| Secrets Manager (2 secrets) | 0.81 | 0.85 | 0.89 |
| KMS (1 CMK) | 1.15 | 1.15 | 1.15 |
| VPC interface endpoints (secretsmanager, logs × 2 AZ) | 40.89 | 40.95 | 41.17 |
| TiDB PrivateLink endpoint (2 AZ) + data processed | 20.47 | 23.37 | 320.44 |
| NAT Gateway | 0 (không dùng) | 0 | 0 |
| Data transfer (S3↔Glue cùng region, ENI cùng AZ) | ~0 | ~0 | ~0 |
| **Tổng / tháng (USD)** | **68.44** | **186.24** | **4,302.15** |
| **Tổng / tháng (JPY)** | **11,088** | **30,173** | **696,991** |
| **Tổng / năm (USD)** | 821 | 2,235 | 51,626 |
| **Tổng / năm (JPY)** | 133,058 | 362,075 | 8,363,898 |

Nhận xét:

- Ở mức Small, **phần lớn chi phí là endpoint cố định** (~$61/tháng). Bản thân compute không đáng kể.
- Ở mức Large, chi phí chủ yếu đến từ Spark, S3 (lưu 2 bản 30 TB) và phí data processed qua PrivateLink (30 TB × $0.01).
- Storage tăng dần theo thời gian: sau tháng đầu, `raw/` chuyển sang Standard-IA và `archive/` sang Glacier IR (đơn giá Glacier IR chưa lấy trong đợt này), rồi hết hạn sau 400 ngày / 7 năm.

### So sánh NAT và endpoints

| Phương án | Chi phí cố định/tháng | Biến đổi |
|---|---|---|
| 2 interface endpoint × 2 AZ | $40.88 | $0.01/GB |
| 1 NAT Gateway (1 AZ, không HA) | $45.26 | $0.062/GB, và TiDB phải mở endpoint public |
| 2 NAT (HA) | $90.52 | $0.062/GB |

Endpoint rẻ hơn hoặc ngang NAT, đồng thời giữ được toàn bộ traffic ở private. Vì vậy không tạo NAT mặc định.

## 4. Chi phí TiDB (tách riêng)

| Hạng mục | Giả định | USD/tháng |
|---|---|---|
| Compute | 2 TiDB + 3 TiKV node, 4 vCPU/16 GiB (size nhỏ nhất), 730 h, đơn giá $0.4416–$0.5731/node-hour | **1,612 – 2,092** |
| Storage TiKV Standard | 500 / 1,500 / 3,000 GiB × $0.000196–0.000236/GiB-hour × 730 | 72–86 / 215–258 / 429–517 |
| Data transfer, backup, PrivateLink phía TiDB | không tính | — |

- **Chưa xác minh được đơn giá của Tokyo**: trang pricing không cho biết bảng giá nào ứng với region nào khi trích xuất. Khoảng giá ở trên là min–max của các bảng 4 vCPU/16 GiB. Cần lấy giá Tokyo bằng region selector trên trang pricing hoặc trên console trước khi trình phê duyệt.
- Cấu hình node tối thiểu của TiDB Cloud Dedicated cũng cần xác nhận trên console.
- Với Small, TiDB chiếm hơn 95% tổng chi phí. Môi trường DEV nên cân nhắc TiDB Cloud Starter/Essential hoặc tắt cluster ngoài giờ.

## 5. Khuyến nghị tối ưu chi phí

1. **Python Shell 0.0625 DPU** cho các master nhỏ. Rẻ hơn Spark 6.0 tối thiểu (2 DPU) khoảng 22 lần mỗi phút (0.0625 × 0.44 so với 2 × 0.308).
2. **Glue 6.0**: rẻ hơn 30% so với Glue 5.x ($0.308 so với $0.44). **Flex** cho job theo schedule: $0.203 (Large: $1,522 so với $2,310).
3. **Micro-batch theo schedule** cho dữ liệu nhiều file nhỏ, tránh 1 Glue run cho mỗi file.
4. **Endpoint**: dev dùng 1 AZ (giảm một nửa), hoặc dùng chung endpoint của VPC hạ tầng.
5. **Storage**: với Large có thể bỏ bản archive (dùng S3 versioning + lifecycle của `raw/`), giúp tiết kiệm khoảng 50% S3. Nén file nguồn (gzip) cũng giảm cả S3 lẫn phí data processed.
6. **Logs**: dev giữ 30 ngày; Spark UI tắt mặc định.
7. **IMPORT INTO** (Large): ghi Parquet đã chuẩn hóa ra S3, rồi `IMPORT INTO` vào staging rỗng. Cách này giảm thời gian Spark ghi qua JDBC. Cần PoC.
8. Gắn tag `Project/Environment` và đặt AWS Budgets cho project theo [hướng dẫn trong repo](../../explore-aws/budgets/README.md).
