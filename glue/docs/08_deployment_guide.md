# 08. Deployment guide

> Không có bước nào trong repository tự chạy `terraform apply`. `scripts/deploy.sh` chỉ apply khi có `--apply` **và** người chạy gõ lại tên environment để xác nhận.

Các lệnh dùng cú pháp zsh/bash (macOS/Linux), chạy từ thư mục `glue/`. Trên Windows, dùng script `.ps1` cùng tên trong `scripts/`.

## 1. Prerequisites

| Tool | Version | Dùng cho |
|---|---|---|
| Python | 3.10+ (local; Glue Python Shell chạy 3.9, code đã kiểm tra grammar 3.9) | test, package |
| Terraform | ≥ 1.10 (đã kiểm tra với 1.17.3), AWS provider 6.x (lock: 6.75.0) | infra |
| AWS CLI v2 + SSO/profile | | deploy, upload secret/CA |
| Docker (optional) | | TiDB local, Glue image |
| MySQL client (optional) | | chạy SQL migration |

Quyền deploy: quyền tạo S3/KMS/IAM/Glue/States/Events/Scheduler/SQS/SNS/Logs/EC2 VPC endpoint trong account đích.

## 2. Bootstrap remote state (1 lần mỗi account)

```bash
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap apply -var "state_bucket_name=<org>-tfstate-dataint"
```

Bucket state có versioning, SSE-KMS, chặn public, chỉ cho phép TLS. Locking dùng S3 lockfile (`use_lockfile = true`), không cần DynamoDB.

## 3. Chuẩn bị environment

```bash
cp -n infra/environments/dev/backend.hcl.example infra/environments/dev/backend.hcl
cp -n infra/environments/dev/terraform.tfvars.example infra/environments/dev/terraform.tfvars
```

Điền tên state bucket vào `backend.hcl`; account id, suffix, VPC, TiDB... vào `terraform.tfvars`.

`terraform.tfvars` đã có trong `.gitignore`. Không ghi credential vào đây.

## 4. Build và deploy

```bash
./scripts/setup.sh
./scripts/package-library.sh
./scripts/test.sh --terraform
```

Build và plan (lưu `tfplan`):

```bash
./scripts/deploy.sh --environment dev
```

Plan, xác nhận rồi apply:

```bash
./scripts/deploy.sh --environment dev --apply
```

Terraform upload `src/jobs/*.py`, `dist/*.whl`, `src/config/datasets/*.json`, `sql/**/*.sql` lên bucket `-etl` và tạo một Glue job cho mỗi dataset. Trigger để **DISABLED** cho tới khi bật `enable_triggers`.

## 5. Sau khi apply

**Dev dùng TiDB lab (`infra-aws/tidb`)**: thay bước 1–3 bên dưới bằng một script, bỏ qua bước 4–5. Mở tunnel ở terminal riêng, dùng cổng local 14000 vì 4000 thường đã bị TiDB Docker chiếm:

```bash
aws ssm start-session --region ap-northeast-1 --target <instance id của tidb-1> --document-name AWS-StartPortForwardingSession --parameters 'portNumber=["4000"],localPortNumber=["14000"]'
```

Script tạo database `dataint`, bảng, role, user `etl_loader` (mật khẩu sinh ngẫu nhiên, không in ra) và ghi secret TiDB + HMAC. Chạy lại được; mỗi lần chạy sẽ đổi mật khẩu `etl_loader`:

```bash
.venv/bin/python scripts/init_tidb_dev.py --port 14000 --tidb-secret-id "$(terraform -chdir=infra/environments/dev output -raw tidb_secret_arn)" --hmac-secret-id "$(terraform -chdir=infra/environments/dev output -raw hmac_secret_arn)"
```

1. **TiDB**:
   - Tạo database, chạy lần lượt `sql/management/001_*.sql`, `sql/ddl/*.sql`, `sql/staging/*.sql` bằng tài khoản migrator.
   - Tạo role và user theo `sql/grants/001_roles.sql` (`REQUIRE SSL`).
2. **Secret TiDB** (không đi qua Terraform hay git):
   ```bash
   aws secretsmanager put-secret-value --secret-id "<output tidb_secret_arn>" --secret-string file://tidb-secret.json && rm tidb-secret.json
   ```
   Với `tidb-secret.json` = `{"host":"<private dns>","port":4000,"username":"etl_loader","password":"<generated>","dbname":"<db>"}`.
3. **HMAC key** (nếu dùng customer_ri): sinh 32 byte ngẫu nhiên và lưu `{"hmac_key":"<base64>"}` vào `hmac_secret_arn`.
4. **CA TiDB Cloud**: tải từ console, `aws s3 cp ca.pem s3://<etl-bucket>/certs/tidb-ca.pem`, rồi đặt `tidb_ca_s3_uri` và apply lại.
5. **PrivateLink**: accept trên TiDB Cloud console, sau đó đặt `tidb_private_dns_enabled = true` và apply.
6. **Smoke test** (trigger vẫn tắt; đủ 4 dataset mẫu: [09](09_run_jobs_dev.md)):
   ```bash
   aws s3 cp sample_data/ms_line_col/input/MS_LINE_COL_20261217090000.tsv "s3://<data-bucket>/raw/ms_line_col/"
   v="$(aws s3api head-object --bucket "<data-bucket>" --key raw/ms_line_col/MS_LINE_COL_20261217090000.tsv --query VersionId --output text)"
   aws stepfunctions start-execution --state-machine-arn "<arn>" --input '{"dataset":"ms_line_col","job_name":"dataint-dev-ms-line-col","s3_key":"raw/ms_line_col/MS_LINE_COL_20261217090000.tsv","s3_version_id":"'"$v"'","trigger":"event","force_rerun":"false"}'
   ```
   Kiểm tra: `SELECT * FROM ms_line_col;` và `SELECT * FROM etl_batch_history ORDER BY started_at DESC LIMIT 5;`.
7. Chạy lại cùng lệnh: batch phải là SKIPPED. Upload file lỗi `MS_LINE_COL_20261217100000.tsv`: phải FAILED và nhận được SNS.
8. Bật `enable_triggers = true`, sau đó apply.

## 6. Local development (không cần AWS)

```bash
./scripts/setup.sh
./scripts/test.sh
./scripts/build.sh
```

`test.sh` chạy unit test (framework, 4 dataset, SQL, workflow); `build.sh` kiểm tra syntax 3.9, SQL in sync, wheels, terraform fmt/validate. Nếu đổi generator hoặc config, chạy trước:

```bash
./scripts/generate-sample-data.sh
```

TiDB local (cần Docker):

```bash
docker compose -f docker/docker-compose.yml up -d tidb
TIDB_HOST=127.0.0.1 TIDB_TLS=false TIDB_DATABASE=etl_it ./scripts/test.sh --integration
```

Spark trong Glue image: `docker compose -f docker/docker-compose.yml --profile spark up glue`.

## 7. Promote STG → PRD

1. Merge vào nhánh chính, rồi chạy `build.sh` trong CI (fmt, validate, test).
2. `deploy.sh --environment stg` → smoke test → theo dõi 1 chu kỳ schedule.
3. Áp dụng migration SQL cho PRD (theo thứ tự số file) **trước** khi apply Terraform nếu dataset mới cần bảng.
4. `deploy.sh --environment prd --apply`.

## 8. Rollback

| Thành phần | Cách rollback |
|---|---|
| Code/config | Checkout tag trước, `deploy.sh` (S3 object được ghi đè; versioning giữ bản cũ) |
| Dữ liệu master SNAPSHOT | Cập nhật `current_batch_id` về batch trước |
| Dữ liệu UPSERT/APPEND | Nạp lại file đúng (`force_rerun`) hoặc restore TiDB (PITR) |
| Hạ tầng | `terraform apply` với commit trước. Bucket có `force_destroy = false` ở stg/prd |
