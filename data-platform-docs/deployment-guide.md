# Hướng dẫn triển khai Data Platform lab (zsh/bash)

Thứ tự: **TiDB → Airbyte → Dremio → Airflow → data-platform-network**. Mỗi stack ứng dụng tự tạo VPC riêng; stack cuối nối các VPC bằng peering. Tất cả cùng một region (mặc định `ap-northeast-1`). Đang chạy mô hình chung VPC thì xem [vpc-split-migration.md](vpc-split-migration.md). Mỗi stack có state riêng trong `<stack>/terraform/`. Chạy từ gốc repository `infra-aws`.

## 0. Chuẩn bị

Công cụ: Terraform ≥ 1.14, AWS CLI v2, Session Manager plugin, Python 3.9+.

```bash
export AWS_PROFILE="<profile-cua-ban>"
```

```bash
aws sts get-caller-identity
```

Trong mỗi stack: `cp -n terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars` rồi điền `account_id` (khác tài khoản: xem [vpc-split-migration.md](vpc-split-migration.md#b-chuyển-một-hệ-thống-sang-account-khác)).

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

```bash
cd ..
```

## 2. Airbyte

Để trống `existing_subnet_id` và `tidb_security_group_id` (mặc định): Airbyte tạo VPC 10.44.0.0/16.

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

## 3. Dremio (tùy chọn)

Triển khai theo `dremio/README.md` với VPC mặc định 10.43.0.0/16. Muốn đọc file của Airbyte: thêm `$airbyte_dest` vào `s3_read_bucket_names`.

## 4. Airflow

Thêm vào `airflow/terraform/lab.auto.tfvars` (xem `airflow/terraform/examples/integrated-data-platform.tfvars.example`):

```hcl
airbyte_api_url                      = "http://10.44.1.x:8000/api/public/v1"  # $airbyte_api
airbyte_credentials_parameter_prefix = "/airbyte-lab/airbyte-lab/credentials" # $airbyte_creds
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

## 5. Nối các VPC

```bash
cp -n data-platform-network/terraform/lab.auto.tfvars.example data-platform-network/terraform/lab.auto.tfvars
```

Điền `account_id`, `subnet_id`, `security_group_id` của từng stack đã deploy. In các ID:

```bash
for s in tidb airbyte dremio airflow; do echo "$s $(terraform -chdir=$s/terraform output -raw subnet_id) $(terraform -chdir=$s/terraform output -raw security_group_id)"; done
```

```bash
terraform -chdir=data-platform-network/terraform init
```

```bash
terraform -chdir=data-platform-network/terraform apply
```

Trước bước này các hệ thống chưa gọi được nhau; `lab.py start` của từng stack không phụ thuộc vào nó.

## 6. Kiểm chứng

Từng port: [vpc-split-migration.md, mục C](vpc-split-migration.md#c-kiểm-tra-kết-nối). Toàn luồng: [integration-guide.md](integration-guide.md).

## 7. Destroy (ngược thứ tự)

```bash
terraform -chdir=data-platform-network/terraform destroy
```

```bash
for s in airflow dremio airbyte; do (cd "$s" && { python3 scripts/lab.py stop; terraform -chdir=terraform destroy; }); done
```

```bash
(cd tidb && { python3 scripts/lab.py stop; terraform -chdir=terraform destroy; })
```

Bucket còn object làm destroy lỗi (trừ khi `bucket_force_destroy = true`); tham số SSM do node tạo (`/airbyte-lab/...`, `/airflow-lab/...`) không thuộc state, xóa thủ công nếu muốn ([operation-guide.md](operation-guide.md#dọn-dẹp-tham-số-ssm)).
