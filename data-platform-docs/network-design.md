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

Không có chồng lấn, nên vẫn có thể peering các VPC lab với nhau hoặc với VPC hệ thống sau này.

## 2. Phương án kết nối

| # | Phương án | Ưu | Nhược | Kết luận |
|---|---|---|---|---|
| 1 | Dùng chung VPC/subnet của TiDB lab | Private IP trực tiếp, SG tham chiếu SG, không peering, không tạo route/NAT; chỉ cần ID làm biến | Phụ thuộc vòng đời VPC TiDB (destroy các stack khác trước); một AZ | **Chọn cho chế độ tích hợp** |
| 2 | Shared VPC có sẵn độc lập | Tách vòng đời | Không có VPC như vậy trong repo; phải tạo thêm stack | Không cần |
| 3 | Mỗi stack VPC riêng + VPC peering | Tách vòng đời | Route vào route table của stack khác (sửa tài nguyên TiDB), SG theo CIDR, 4 peering | Không chọn |
| 4 | Stack network dùng chung mới | Sạch nhất về ownership | Thêm một stack, phải thay đổi TiDB lab (đang tự tạo VPC) | Không cần cho lab |

Mặc định mỗi stack vẫn tạo VPC riêng (dùng độc lập được); chế độ tích hợp bật bằng `existing_subnet_id`.

## 3. Kiểm tra theo yêu cầu

| Mục | Kết quả |
|---|---|
| CIDR overlap | Không (bảng trên) |
| Private IP connectivity | Cùng subnet 10.42.1.0/24 → local route; SG quyết định |
| DNS | VPC TiDB lab bật `enable_dns_support`/`enable_dns_hostnames`; lab dùng private IP từ output (ổn định qua stop/start) |
| Routing | Một route table của TiDB lab (`0.0.0.0/0 → IGW`); không thêm route |
| SG references | Rule SG→SG (không CIDR); mỗi rule thuộc stack nguồn (bảng ownership ở MASTER_PLAN §9) |
| Internet cho package/image | Public IPv4 tự cấp, chỉ egress: Docker Hub, GitHub (abctl, Compose), PyPI, raw.githubusercontent.com (constraints), dnf AL2023, SSM |
| ECR | Không dùng (image public Docker Hub; có thể chuyển sang ECR pull-through cache nếu bị rate limit) |
| NAT Gateway | Không dùng (NAT tính phí theo giờ suốt tháng + phí xử lý dữ liệu; giá Sydney chưa tra cứu trong lần này) |
| Public IPv4 | $0.005/giờ/IP khi instance chạy (đã tính vào chi phí) |
| VPC Endpoint | Chỉ S3 Gateway (miễn phí) trong VPC riêng; ở chế độ tích hợp, TiDB lab không có endpoint → S3 đi qua IGW (không tính phí data transfer trong cùng region) |
| Cross-stack dependency | Một chiều qua biến (MASTER_PLAN §7), không remote state, không vòng |
| Vòng đời | VPC thuộc TiDB: destroy Airflow → Dremio → Airbyte → TiDB |

## 4. Security Group và ownership

| SG | Owner | Ingress | Rule do stack khác thêm |
|---|---|---|---|
| `tidb-lab-cluster` | tidb | self (cổng TiDB) | 4000 từ `airbyte-lab-airbyte` (airbyte), từ `dremio-lab-dremio` (dremio), từ `airflow-lab-airflow` (airflow, tùy chọn) |
| `airbyte-lab-airbyte` | airbyte | không (+`client_ingress_cidrs` tùy chọn, port 8000) | 8000 từ `airflow-lab-airflow` (airflow) |
| `airflow-lab-airflow` | airflow | không (api-server bind 127.0.0.1) | — |
| `dremio-lab-dremio` | dremio | không | 9047, 32010 từ `airflow-lab-airflow` (airflow, tùy chọn) |

Phân tích xung đột: các SG đích đều chỉ dùng resource `aws_vpc_security_group_ingress_rule` riêng lẻ (không có `ingress {}` inline, không `aws_security_group_rule` quản lý toàn bộ) nên Terraform của stack chủ không xóa rule do stack khác thêm. Mỗi rule có source SG khác nhau, nên không trùng `(protocol, port, source)`. Nếu stack chủ thay SG (`create_before_destroy`), rule của stack khác biến mất cùng SG cũ → chạy lại `terraform apply` ở stack tiêu dùng.

## 5. Port forwarding (SSM)

| Lệnh | Cổng local → node |
|---|---|
| `python3 scripts/lab.py tunnel` trong `airflow/` | 8080 → airflow-1:8080 (bind 127.0.0.1 trên node) |
| `python3 scripts/lab.py tunnel` trong `airbyte/` | 8000 → airbyte-1:8000 |
| `python3 scripts/lab.py tunnel` trong `dremio/` | 9047 → dremio-1:9047 |
| `python3 scripts/lab.py tunnel` trong `tidb/` | 4000 → tidb-1:4000 |
