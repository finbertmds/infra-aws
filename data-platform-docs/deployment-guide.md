# Hướng dẫn triển khai Data Platform lab (PowerShell)

Thứ tự: **TiDB → Airbyte → Dremio → Airflow** (Airflow cần ID của Airbyte/Dremio). Mỗi stack có state riêng trong `<stack>/terraform/`. Chạy từ gốc repository `infra-aws`.

## 0. Chuẩn bị

Công cụ: Terraform ≥ 1.14, AWS CLI v2, Session Manager plugin, Python 3.9+.

```powershell
$env:AWS_PROFILE = "<profile-cua-ban>"
```

```powershell
aws sts get-caller-identity
```

Trong mỗi stack: `Copy-Item terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars` rồi điền `account_id` (cùng một tài khoản cho cả bốn stack).

## 1. TiDB

```powershell
Set-Location tidb
```

```powershell
terraform -chdir=terraform init
```

```powershell
terraform -chdir=terraform apply
```

```powershell
python scripts/lab.py start
```

```powershell
python scripts/lab.py deploy
```

Ghi lại ID dùng chung:

```powershell
$TidbSubnet = terraform -chdir=terraform output -raw subnet_id
```

```powershell
$TidbSg = terraform -chdir=terraform output -raw security_group_id
```

```powershell
Set-Location ..
```

## 2. Airbyte (subnet TiDB lab)

Thêm vào `airbyte/terraform/lab.auto.tfvars` (giá trị của `$TidbSubnet`, `$TidbSg`):

```hcl
existing_subnet_id     = "subnet-..."
tidb_security_group_id = "sg-..."
```

```powershell
Set-Location airbyte
```

```powershell
terraform -chdir=terraform init
```

```powershell
terraform -chdir=terraform apply
```

```powershell
python scripts/lab.py start
```

Lần đầu `abctl local install` chạy nền (tới 30 phút); `start` chờ đến khi API trả lời. Ghi lại:

```powershell
$AirbyteSg = terraform -chdir=terraform output -raw security_group_id
```

```powershell
$AirbyteApi = terraform -chdir=terraform output -raw airbyte_api_url
```

```powershell
$AirbyteCreds = terraform -chdir=terraform output -raw credentials_parameter_prefix
```

```powershell
$AirbyteDest = terraform -chdir=terraform output -raw destination_bucket_name
```

```powershell
Set-Location ..
```

## 3. Dremio (subnet TiDB lab, tùy chọn)

Theo `dremio/README.md` mục "Kết nối TiDB lab" (`existing_subnet_id`, `tidb_security_group_id`), rồi:

```powershell
$DremioSg = terraform -chdir=dremio/terraform output -raw security_group_id
```

## 4. Airflow (subnet TiDB lab + tích hợp)

Thêm vào `airflow/terraform/lab.auto.tfvars` (xem `airflow/terraform/examples/integrated-data-platform.tfvars.example`):

```hcl
existing_subnet_id                   = "subnet-..."        # $TidbSubnet
airbyte_security_group_id            = "sg-..."            # $AirbyteSg
airbyte_api_url                      = "http://10.42.1.x:8000/api/public/v1"  # $AirbyteApi
airbyte_credentials_parameter_prefix = "/airbyte-lab/airbyte-lab/credentials" # $AirbyteCreds
tidb_security_group_id               = "sg-..."            # $TidbSg (tùy chọn)
dremio_security_group_id             = "sg-..."            # $DremioSg (tùy chọn)
validation_s3_bucket_names           = ["airbyte-lab-destination-..."]       # $AirbyteDest
```

```powershell
Set-Location airflow
```

```powershell
terraform -chdir=terraform init
```

```powershell
terraform -chdir=terraform apply
```

```powershell
python scripts/lab.py start
```

Airflow đọc client-id/client-secret của Airbyte từ SSM mỗi lần start, nên Airbyte phải đã cài xong (bước 2) trước khi Airflow start lần đầu. Nếu Airbyte cài xong sau, chạy `python scripts/lab.py configure` trong `airflow/`.

## 5. Kiểm chứng

[integration-guide.md](integration-guide.md).

## 6. Destroy (ngược thứ tự)

```powershell
foreach ($s in "airflow", "dremio", "airbyte") { Push-Location $s; python scripts/lab.py stop; terraform -chdir=terraform destroy; Pop-Location }
```

```powershell
Push-Location tidb; python scripts/lab.py stop; terraform -chdir=terraform destroy; Pop-Location
```

Bucket còn object làm destroy lỗi (trừ khi `bucket_force_destroy = true`); tham số SSM do node tạo (`/airbyte-lab/...`, `/airflow-lab/...`) không thuộc state, xóa thủ công nếu muốn ([operation-guide.md](operation-guide.md#dọn-dẹp-tham-số-ssm)).
