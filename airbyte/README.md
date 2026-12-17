# Airbyte lab trên AWS

Chạy các lệnh từ thư mục `airbyte/` (PowerShell; `cd airbyte` từ gốc repository). Lệnh `python` là Python 3.9+.

Stack Terraform độc lập này dựng **Airbyte 2.1.1 (Community, auth bật) bằng abctl trên 1 EC2**, logs/state lưu trên S3, destination S3 riêng, quản trị và UI qua **SSM**, không mở cổng ra Internet. Airbyte chỉ chạy theo phiên: một lệnh bật, **tự tắt sau 4 giờ**, có lệnh tắt thủ công. Thiết kế: [PLAN.md](PLAN.md), [infra.md](infra.md), [docs/](docs/); tích hợp với TiDB/Airflow/Dremio: [../data-platform-docs/MASTER_PLAN.md](../data-platform-docs/MASTER_PLAN.md).

> **Trạng thái kiểm chứng.** Đã chạy cục bộ: `terraform validate`, `terraform test` (mock provider, 23 run), unit test Python (lifecycle, CLI, script node với binary giả), `bash -n` và ShellCheck trên script và bootstrap đã render. **Chưa chạy trên AWS**, chưa chạy `abctl local install` thật. Làm mục [Kiểm tra tự tắt](#kiểm-tra-tự-tắt) và [Kiểm tra persistence](#kiểm-tra-persistence) trước khi dùng thật.

## Kiến trúc

| Thành phần | Mặc định |
|---|---|
| Node | 1 × `m6i.xlarge` (4 vCPU / 16 GiB), Amazon Linux 2023, IMDSv2 (hop limit 3 cho pod trong kind), không key pair |
| Airbyte | abctl `v0.30.4` (sha256 kiểm tra) → kind cluster → Helm chart V2 `2.1.1`; `worker.maxSyncWorkers = 2` |
| Dữ liệu | EBS gp3 100 GiB mã hóa `/airbyte-data`: Docker data-root (kind node, images), abctl home (Postgres metadata DB) |
| S3 | `airbyte-lab-state-logs-<account>-<region>` (logs/state, instanceProfile), `airbyte-lab-destination-<account>-<region>` (S3 destination) |
| Mạng | VPC riêng `10.44.0.0/16` hoặc subnet TiDB lab (`existing_subnet_id`); không NAT; SG không ingress |
| Credential | Node chép `abctl local credentials` vào SSM SecureString `/airbyte-lab/<name>/credentials/*`; không có trong Terraform state |
| Tự tắt | EventBridge Scheduler → SSM Automation `airbyte-lab-stop`: drain sync, stop kind node, `StopInstances` |

Chi phí (Sydney): ≈ **$32.8/tháng** khi chạy 4 giờ × 20 ngày; ≈ **$13.0/tháng** khi stopped ([docs/cost-estimation.md](docs/cost-estimation.md)).

## Yêu cầu

- Terraform ≥ 1.14 (provider `hashicorp/aws` 6.46.0), AWS CLI v2, [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html), Python 3.9+.
- Quyền tạo VPC, EC2, EBS, IAM role, S3, SSM document, Scheduler group (người apply). Người vận hành: policy từ output `operator_policy_json`.

## Xác thực AWS

```powershell
$env:AWS_PROFILE = "<profile-cua-ban>"
```

```powershell
aws sso login --profile $env:AWS_PROFILE
```

```powershell
aws sts get-caller-identity
```

## Cấu hình

```powershell
Copy-Item terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
```

Điền `account_id`. Muốn kết nối TiDB/Airflow qua private IP: thêm `existing_subnet_id` và `tidb_security_group_id` (xem `terraform/examples/shared-tidb-lab-subnet.tfvars.example`). Các biến khác có mô tả trong `terraform/variables.tf`.

## Terraform init, plan, apply

```powershell
terraform -chdir=terraform init
```

```powershell
terraform -chdir=terraform plan -out=lab.tfplan
```

```powershell
terraform -chdir=terraform apply lab.tfplan
```

EC2 chạy ngay sau apply; bootstrap cài Docker, abctl và chạy `abctl local install` trong unit `airbyte-lab.service` (lần đầu tới 30 phút). Chưa có lịch tự tắt AWS cho tới khi `start`; first-boot guard tắt máy sau 240 phút nếu không có phiên. Chạy ngay:

```powershell
python scripts/lab.py start
```

## Vận hành hằng ngày

Start:

```powershell
python scripts/lab.py start
```

Stop:

```powershell
python scripts/lab.py stop
```

Check status:

```powershell
python scripts/lab.py status --health
```

| Việc | Lệnh |
|---|---|
| Phiên ngắn để thử | `python scripts/lab.py start --duration-minutes 30` |
| Log Airbyte / log cài đặt | `python scripts/lab.py logs` / `python scripts/lab.py logs --bootstrap` |
| Health trên node | `python scripts/lab.py health` |
| Áp thay đổi Terraform (chart, values, abctl) | `python scripts/lab.py configure` |

`start` lặp lại không gia hạn phiên; `stop` lặp lại an toàn. Mã thoát: 0 OK, 1 lỗi, 2 sai tham số, 3 điều kiện tiên quyết, 4 hết thời gian chờ.

## SSM port forwarding và Web UI

```powershell
python scripts/lab.py tunnel
```

Giữ cửa sổ mở, vào `http://localhost:8000`. API: `http://localhost:8000/api/public/v1`.

## Lấy thông tin đăng nhập ban đầu an toàn

Sau lần cài đầu, node ghi credential vào SSM SecureString (không in ra log). Đọc trên máy của bạn:

```powershell
aws ssm get-parameter --name /airbyte-lab/airbyte-lab/credentials/password --with-decryption --query Parameter.Value --output text
```

Email đăng nhập: `/airbyte-lab/airbyte-lab/credentials/email` nếu đã đặt; nếu `abctl` báo email chưa đặt, đặt bằng `abctl local credentials --email` trên node ([docs/installation.md](docs/installation.md#đổi-mật-khẩu-admin)) — hành vi màn hình đăng nhập khi chưa có email chưa được kiểm chứng. API client: `.../client-id`, `.../client-secret`. Đổi mật khẩu: [docs/installation.md](docs/installation.md#đổi-mật-khẩu-admin).

## Kiểm tra application health

```powershell
python scripts/lab.py health
```

Kỳ vọng `health: OK`, `kind node: airbyte-abctl-control-plane running=true`, `installed: chart=2.1.1 ...`.

## Source, Destination, Connection, sync

Hướng dẫn chi tiết (TiDB, MySQL, S3, Connection ID, API token, log sync): [docs/connectors.md](docs/connectors.md).

## Kiểm tra persistence

1. Tạo một source + destination + connection, chạy một sync.
2. `python scripts/lab.py stop`, rồi `python scripts/lab.py start`.
3. Kỳ vọng: đăng nhập bằng mật khẩu cũ, connection và lịch sử job còn nguyên, `logs` không có `abctl local install` mới (chỉ `starting existing kind node`).

## Kiểm tra tự tắt

```powershell
python scripts/lab.py start --duration-minutes 15
```

Sau 15-20 phút `python scripts/lab.py status`: node `stopped`, lịch `not found`. Lịch sử: SSM console → Automation → `airbyte-lab-stop`.

## Backup và recovery

Snapshot ổ data khi đã stop:

```powershell
aws ec2 create-snapshot --volume-id (terraform -chdir=terraform output -raw data_volume_id) --description "airbyte-lab before change"
```

Log/state nằm trên S3 bucket state/logs. Khôi phục, nâng cấp: [docs/troubleshooting.md](docs/troubleshooting.md).

## Troubleshooting

[docs/troubleshooting.md](docs/troubleshooting.md).

## Terraform destroy

Nếu Airflow đang dùng Airbyte (rule SG trên SG Airbyte), destroy Airflow trước. Nếu Airbyte nằm trong subnet TiDB lab, destroy Airbyte trước TiDB.

```powershell
python scripts/lab.py stop
```

```powershell
terraform -chdir=terraform destroy
```

Destroy xóa ổ dữ liệu (metadata DB, connection). Giữ lại: `data_volume_final_snapshot = true` + apply trước. Bucket còn object làm destroy lỗi trừ khi `bucket_force_destroy = true`. Tham số SSM `/airbyte-lab/<name>/*` do node/CLI tạo, xóa thủ công.

## Kiểm tra chi phí sau khi stop

```powershell
aws ec2 describe-instances --instance-ids (terraform -chdir=terraform output -raw instance_id) --query "Reservations[].Instances[].State.Name" --output text
```

```powershell
aws ec2 describe-volumes --filters Name=tag:AirbyteLabCluster,Values=airbyte-lab --query "Volumes[].[VolumeId,Size,State]" --output table
```

Khi stopped chỉ còn EBS (130 GB ≈ $12.5/tháng) và S3.

## Kiểm tra cục bộ (không gọi AWS)

```powershell
terraform -chdir=terraform fmt -check -recursive
```

```powershell
terraform -chdir=terraform init -backend=false
```

```powershell
terraform -chdir=terraform validate
```

```powershell
terraform -chdir=terraform test
```

```powershell
python -m unittest discover -s tests -t .
```

```powershell
python tests/render_bootstrap.py render
```
