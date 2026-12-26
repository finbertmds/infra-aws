# Thiết kế mạng — Data Platform lab

## 1. Hiện trạng CIDR

| Mạng | CIDR | Nguồn |
|---|---|---|
| Airflow (hệ thống) | 10.10.0.0/16 | LLD §4.2; レポート `5.` C7 |
| Airbyte (hệ thống) | 10.20.0.0/16 | LLD §4.3; C8 |
| TiDB (hệ thống) | 10.30.0.0/16 | LLD §4.4; C9 |
| TiDB lab | 10.42.0.0/16 (subnet 10.42.1.0/24, một AZ) | `tidb/terraform/variables.tf` |
| Dremio lab (VPC riêng, mặc định) | 10.43.0.0/16 | `dremio/` |
| Airbyte lab (VPC riêng, mặc định) | 10.44.0.0/16 | `airbyte/` |
| Airflow lab (VPC riêng, mặc định) | 10.45.0.0/16 | `airflow/` |

Không có chồng lấn. Đây là điều kiện bắt buộc của peering: VPC mới phải chọn CIDR ngoài các dải trên.

## 2. Phương án kết nối

Yêu cầu (2026-12-26): mỗi hệ thống một VPC, sau này có thể khác account, vẫn gọi nhau được.

| # | Phương án | Ưu | Nhược | Kết luận |
|---|---|---|---|---|
| 1 | VPC riêng + **VPC peering**, sở hữu bởi stack `data-platform-network/` | Tách vòng đời; dùng được khác account; SG vẫn tham chiếu SG (cùng region); không phí theo giờ | Mỗi cặp một peering (5 cặp), không bắc cầu, CIDR không được trùng | **Chọn** |
| 2 | VPC riêng + Transit Gateway | Một hub, dễ thêm nhiều VPC/account, nối on-premises | Phí theo giờ cho mỗi VPC, kể cả khi lab tắt | Khi số VPC tăng nhiều |
| 3 | VPC riêng + PrivateLink | Chỉ lộ từng service, chịu được CIDR trùng | Mỗi service cần NLB và endpoint, phí theo giờ | Khi bên kia là tổ chức khác hoặc CIDR trùng |
| 4 | Dùng chung VPC/subnet của TiDB | Đơn giản nhất | Buộc vòng đời vào TiDB, không tách account được | Tùy chọn cũ, vẫn chạy (`existing_subnet_id`) |

```mermaid
flowchart LR
  AF["Airflow 10.45.0.0/16"] -->|8000| AB["Airbyte 10.44.0.0/16"]
  AF -->|4000| TI["TiDB 10.42.0.0/16"]
  AF -->|9047, 32010| DR["Dremio 10.43.0.0/16"]
  AB -->|4000| TI
  DR -->|4000| TI
  AB & AF & DR -.->|IAM, HTTPS| S3[("S3 / SSM")]
```

Đổi sang Transit Gateway sau này chỉ thay stack network; bốn stack ứng dụng giữ nguyên.

## 3. Kiểm tra theo yêu cầu

| Mục | Kết quả |
|---|---|
| CIDR overlap | Không (bảng trên) |
| Private IP connectivity | Route qua peering tới CIDR của VPC kia; SG quyết định port nào mở |
| DNS | `airbyte`, `tidb`, `dremio` + `.data-platform.internal`: mỗi stack sở hữu một private hosted zone, bản ghi đi theo private IP của EC2. Stack network gắn zone vào VPC bên gọi. Tùy chọn DNS của peering để Disabled |
| Routing | Mỗi VPC một route table (`0.0.0.0/0 → IGW`); stack network thêm một route cho mỗi VPC được nối |
| SG references | Rule SG→SG (không CIDR), thuộc stack network. Khác account: `<account-id>/<sg-id>`. Bắt buộc cùng region |
| Internet cho package/image | Public IPv4 tự cấp, chỉ egress: Docker Hub, GitHub (abctl, Compose), PyPI, raw.githubusercontent.com (constraints), dnf AL2023, SSM |
| ECR | Không dùng (image public Docker Hub; có thể chuyển sang ECR pull-through cache nếu bị rate limit) |
| NAT Gateway | Không dùng (NAT tính phí theo giờ suốt tháng + phí xử lý dữ liệu; giá Sydney chưa tra cứu trong lần này) |
| Public IPv4 | $0.005/giờ/IP khi instance chạy (đã tính vào chi phí) |
| VPC Endpoint | S3 Gateway (miễn phí) trong VPC của Airbyte, Airflow, Dremio. Endpoint không dùng chung được qua peering |
| Cross-stack dependency | Stack network nhận ID của bốn stack qua biến; không remote state, không vòng |
| Vòng đời | Mỗi stack sở hữu VPC của mình. Destroy stack network trước, sau đó các stack còn lại độc lập nhau |

## 4. Security Group và ownership

| SG | Owner | Ingress của stack chủ | Rule do `data-platform-network` thêm |
|---|---|---|---|
| `tidb-lab-cluster` | tidb | self (cổng TiDB) | 4000 từ SG Airbyte, Dremio, Airflow |
| `airbyte-lab-airbyte` | airbyte | 8000 từ ALB nếu bật HTTPS; `client_ingress_cidrs` tùy chọn | 8000 từ SG Airflow |
| `dremio-lab-dremio` | dremio | 9047 từ ALB nếu bật HTTPS | 9047, 32010 từ SG Airflow |
| `airflow-lab-airflow` | airflow | 8080 từ ALB nếu bật HTTPS | — |

SG và route table của bốn stack chỉ dùng resource rời (không có rule/route inline), nên Terraform của stack chủ không xóa phần do stack network thêm. Khi stack chủ thay SG, subnet hoặc VPC, rule và route cũ mất theo: điền ID mới rồi apply lại stack network.

Chỉ chọn **một** cách cho mỗi cặp: `*_security_group_id` trong stack ứng dụng (chung VPC), hoặc stack network (VPC riêng). Precondition chặn dùng nhầm.

## 4b. Khác account

| Phần | Cách làm |
|---|---|
| DNS | Phía sở hữu zone cấp authorization, phía gọi gắn zone vào VPC; stack network làm cả hai |
| Mạng | Mỗi hệ thống một provider trong stack network (`profile` hoặc `assume_role_arn`); phía đích tự accept peering |
| Bucket destination của Airbyte | Bucket policy chỉ đọc cho role được liệt kê (`destination_reader_role_arns`) |
| Credential API Airbyte | Airflow assume role chỉ đọc client-id/client-secret (`credentials_reader_role_arns`, `airbyte_credentials_role_arn`) |

Tất cả tắt mặc định. Các bước: [vpc-split-migration.md](vpc-split-migration.md).

## 5. Port forwarding (SSM)

| Lệnh | Cổng local → node |
|---|---|
| `python3 scripts/lab.py tunnel` trong `airflow/` | 8080 → airflow-1:8080 (bind 127.0.0.1 trên node) |
| `python3 scripts/lab.py tunnel` trong `airbyte/` | 8000 → airbyte-1:8000 |
| `python3 scripts/lab.py tunnel` trong `dremio/` | 9047 → dremio-1:9047 |
| `python3 scripts/lab.py tunnel` trong `tidb/` | 4000 → tidb-1:4000 |
