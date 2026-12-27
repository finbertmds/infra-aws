# data-platform-network — nối riêng tư giữa TiDB, Airbyte, Airflow, Dremio, Glue

Mỗi hệ thống nằm trong VPC của mình (sau này có thể ở account riêng). Stack này sở hữu **mọi thứ nằm giữa** các VPC: VPC peering, route hai chiều, rule Security Group, và việc gắn tên DNS nội bộ vào VPC bên gọi. Các stack ứng dụng không biết gì về peering.

```mermaid
flowchart LR
  AF["Airflow 10.45.0.0/16"] -->|8000| AB["Airbyte 10.44.0.0/16"]
  AF -->|4000| TI["TiDB 10.42.0.0/16"]
  AF -->|9047, 32010| DR["Dremio 10.43.0.0/16"]
  AB -->|4000| TI
  DR -->|4000| TI
  GL["Glue 10.40.0.0/16"] -->|4000| TI
```

Peering không bắc cầu, nên mỗi mũi tên là một peering. Airbyte và Dremio trao đổi qua S3 nên không cần. Rule chỉ mở đúng port, nguồn là SG của bên gọi, không mở theo CIDR. SG của Glue giới hạn cả chiều ra, nên link `glue-tidb` mở thêm egress từ SG Glue tới SG TiDB.

## Dùng

Cần: các stack muốn nối đã `apply`, cùng region, CIDR không trùng, `existing_subnet_id = null`.

```bash
cp -n terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
```

Điền `subnet_id` và `security_group_id` từ output của từng stack. Hệ thống chưa deploy thì để comment; deploy xong thì điền thêm rồi apply lại.

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform plan -out=lab.tfplan
```

```bash
terraform -chdir=terraform apply lab.tfplan
```

```bash
terraform -chdir=terraform output links
```

| Biến | Ý nghĩa |
|---|---|
| `tidb`, `airbyte`, `airflow`, `dremio`, `glue` | `account_id`, `subnet_id`, `security_group_id`; tùy chọn `private_dns_zone_id`; `profile` hoặc `assume_role_arn` khi khác account |
| `links` | Các link được tạo; bỏ bớt link không dùng |
| `ports` | Port phía đích; `tidb_sql = 6000` nếu đi qua TiProxy |

Khi stack ứng dụng tạo lại VPC, subnet hoặc SG: điền ID mới và apply lại stack này. ID cũ hoặc lệch VPC bị chặn ngay ở `plan`.

**Destroy stack này trước**, rồi mới destroy các stack ứng dụng.

## Nối Glue với TiDB

Hai stack `glue` và `tidb` độc lập, không stack nào khai báo gì về bên kia. Sau khi cả hai đã `apply`, lấy ID (chạy trong `data-platform-network`):

```bash
terraform -chdir=../glue/infra/environments/dev output
```

```bash
terraform -chdir=../tidb/terraform output
```

Điền `subnet_id`, `security_group_id` vào `glue` và `tidb`, thêm `private_dns_zone_id` cho `tidb`, rồi `plan` và `apply` như trên. Trong secret TiDB của Glue đặt `host` là `tidb.data-platform.internal`, `port` là `4000`.

- **Route table:** route chỉ thêm vào route table của `subnet_id`. VPC do stack glue tạo dùng chung một route table nên đủ. Với VPC có sẵn mà mỗi subnet một route table, phải tự thêm route cho các subnet còn lại.
- **TLS:** Glue mặc định bắt buộc TLS và kiểm tra hostname. TiDB cần cert có SAN `tidb.data-platform.internal`, và CA khai báo ở `tidb_ca_s3_uri`. Peering chỉ lo phần mạng. Riêng Glue dev với TiDB lab chưa có cert: đặt `tidb_tls = false` trong tfvars của Glue dev.

## Gọi bằng tên

Airbyte, TiDB và Dremio mỗi stack có một private zone (`airbyte.data-platform.internal`, `tidb...`, `dremio...`), bản ghi đi theo private IP của EC2. Điền output `private_dns_zone_id` của chúng vào đây thì bên gọi phân giải được tên. EC2 bị tạo lại không cần sửa gì ở bên gọi. Tùy chọn DNS trên trang Peering connections để Disabled là đúng.

## Khác account

Xem [`examples/cross-account.tfvars.example`](terraform/examples/cross-account.tfvars.example) và [hướng dẫn chuyển đổi](../data-platform-docs/vpc-split-migration.md#b-chuyển-một-hệ-thống-sang-account-khác). Danh tính dùng ở mỗi account cần quyền đọc VPC/subnet/route table/SG, và quản lý peering, route, rule SG, gắn hosted zone (Route 53).

Hệ thống để `null` vẫn có provider dùng credential mặc định; nếu chỉ đăng nhập bằng profile, hãy đặt `AWS_PROFILE`.

## Test (không cần AWS)

```bash
terraform -chdir=terraform init -backend=false && terraform -chdir=terraform test
```

```bash
terraform -chdir=terraform/modules/peering init -backend=false && terraform -chdir=terraform/modules/peering test
```
