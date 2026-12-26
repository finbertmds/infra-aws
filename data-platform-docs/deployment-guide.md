# Hướng dẫn triển khai Data Platform lab (zsh/bash)

Thứ tự: **TiDB → Airbyte → Dremio → Airflow** (Airflow cần ID của Airbyte/Dremio). Mỗi stack có state riêng trong `<stack>/terraform/`. Chạy từ gốc repository `infra-aws`.

## 0. Chuẩn bị

Công cụ: Terraform ≥ 1.14, AWS CLI v2, Session Manager plugin, Python 3.9+.

```bash
export AWS_PROFILE="<profile-cua-ban>"
```

```bash
aws sts get-caller-identity
```

Trong mỗi stack: `cp -n terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars` rồi điền `account_id` (cùng một tài khoản cho cả bốn stack).

## 1. TiDB

```bash
cd tidb
```

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform apply
```

```bash
python3 scripts/lab.py start
```

```bash
python3 scripts/lab.py deploy
```

Ghi lại ID dùng chung:

```bash
tidb_subnet="$(terraform -chdir=terraform output -raw subnet_id)"
```

```bash
tidb_sg="$(terraform -chdir=terraform output -raw security_group_id)"
```

```bash
cd ..
```

## 2. Airbyte (subnet TiDB lab)

Thêm vào `airbyte/terraform/lab.auto.tfvars` (giá trị của `$tidb_subnet`, `$tidb_sg`):

```hcl
existing_subnet_id     = "subnet-..."
tidb_security_group_id = "sg-..."
```

```bash
cd airbyte
```

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform apply
```

```bash
python3 scripts/lab.py start
```

Lần đầu `abctl local install` chạy nền (tới 30 phút); `start` chờ đến khi API trả lời. Ghi lại:

```bash
airbyte_sg="$(terraform -chdir=terraform output -raw security_group_id)"
```

```bash
airbyte_api="$(terraform -chdir=terraform output -raw airbyte_api_url)"
```

```bash
airbyte_creds="$(terraform -chdir=terraform output -raw credentials_parameter_prefix)"
```

```bash
airbyte_dest="$(terraform -chdir=terraform output -raw destination_bucket_name)"
```

```bash
cd ..
```

## 3. Dremio (subnet TiDB lab, tùy chọn)

Theo `dremio/README.md` mục "Kết nối TiDB lab" (`existing_subnet_id`, `tidb_security_group_id`), rồi:

```bash
dremio_sg="$(terraform -chdir=dremio/terraform output -raw security_group_id)"
```

## 4. Airflow (subnet TiDB lab + tích hợp)

Thêm vào `airflow/terraform/lab.auto.tfvars` (xem `airflow/terraform/examples/integrated-data-platform.tfvars.example`):

```hcl
existing_subnet_id                   = "subnet-..."        # $tidb_subnet
airbyte_security_group_id            = "sg-..."            # $airbyte_sg
airbyte_api_url                      = "http://10.42.1.x:8000/api/public/v1"  # $airbyte_api
airbyte_credentials_parameter_prefix = "/airbyte-lab/airbyte-lab/credentials" # $airbyte_creds
tidb_security_group_id               = "sg-..."            # $tidb_sg (tùy chọn)
dremio_security_group_id             = "sg-..."            # $dremio_sg (tùy chọn)
validation_s3_bucket_names           = ["airbyte-lab-destination-..."]       # $airbyte_dest
```

```bash
cd airflow
```

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform apply
```

```bash
python3 scripts/lab.py start
```

Airflow đọc client-id/client-secret của Airbyte từ SSM mỗi lần start, nên Airbyte phải đã cài xong (bước 2) trước khi Airflow start lần đầu. Nếu Airbyte cài xong sau, chạy `python3 scripts/lab.py configure` trong `airflow/`.

## 5. Kiểm chứng

[integration-guide.md](integration-guide.md).

## 6. Destroy (ngược thứ tự)

```bash
for s in airflow dremio airbyte; do (cd "$s" && { python3 scripts/lab.py stop; terraform -chdir=terraform destroy; }); done
```

```bash
(cd tidb && { python3 scripts/lab.py stop; terraform -chdir=terraform destroy; })
```

Bucket còn object làm destroy lỗi (trừ khi `bucket_force_destroy = true`); tham số SSM do node tạo (`/airbyte-lab/...`, `/airflow-lab/...`) không thuộc state, xóa thủ công nếu muốn ([operation-guide.md](operation-guide.md#dọn-dẹp-tham-số-ssm)).
