# Airbyte lab trên AWS

Region mặc định: **Tokyo (`ap-northeast-1`)**. Nếu đã có `lab.auto.tfvars`, kiểm tra giá trị `region` ghi đè. Đổi region không di chuyển tài nguyên/dữ liệu đang có; dùng state riêng cho triển khai mới tại Tokyo. Khi dùng subnet hoặc tích hợp stack khác, các tài nguyên phải cùng region.

**Người mới bắt đầu:** đọc [Hướng dẫn sử dụng và bài lab cơ bản](docs/beginner-lab.md). Nên thực hành **Airbyte (Sample Data → S3) → Airflow (DAG ba task) → Airflow điều khiển Airbyte**.

Chạy các lệnh từ thư mục `airbyte/` (zsh/bash trên macOS hoặc Linux; `cd airbyte` từ gốc repository). Cần `python3` 3.9+.

Stack Terraform độc lập này dựng **Airbyte 2.1.1 (Community, auth bật) bằng abctl trên 1 EC2**, logs/state lưu trên S3, destination S3 riêng, quản trị và UI qua **SSM**, mặc định không mở cổng ra Internet; tùy chọn HTTPS tại `airbyte.finbert.ngo` ([docs/public-https.md](docs/public-https.md)). Airbyte chỉ chạy theo phiên: một lệnh bật, **tự tắt sau 4 giờ**, có lệnh tắt thủ công. Thiết kế: [PLAN.md](PLAN.md), [infra.md](infra.md), [docs/](docs/); tích hợp với TiDB/Airflow/Dremio: [../data-platform-docs/MASTER_PLAN.md](../data-platform-docs/MASTER_PLAN.md).

> **Trạng thái kiểm chứng.** Đã chạy cục bộ: `terraform validate`, `terraform test` (mock provider, 42 run gồm module HTTPS), unit test Python (lifecycle, CLI, script node với binary giả), `bash -n` và ShellCheck trên script và bootstrap đã render. **Chưa chạy trên AWS**, chưa chạy `abctl local install` thật. Làm mục [Kiểm tra tự tắt](#kiểm-tra-tự-tắt) và [Kiểm tra persistence](#kiểm-tra-persistence) trước khi dùng thật.

## Kiến trúc

| Thành phần | Mặc định |
|---|---|
| Node | 1 × `m6i.xlarge` (4 vCPU / 16 GiB), Amazon Linux 2023, IMDSv2 (hop limit 3 cho pod trong kind), không key pair |
| Airbyte | abctl `v0.30.4` (sha256 kiểm tra) → kind cluster → Helm chart V2 `2.1.1`; `worker.maxSyncWorkers = 2` |
| Dữ liệu | EBS gp3 100 GiB mã hóa `/airbyte-data`: Docker data-root (kind node, images), abctl home (Postgres metadata DB) |
| S3 | `airbyte-lab-state-logs-<account>-<region>` (logs/state, instanceProfile), `airbyte-lab-destination-<account>-<region>` (S3 destination) |
| Mạng | VPC riêng `10.44.0.0/16` (nối VPC khác bằng [`data-platform-network/`](../data-platform-network/README.md)); không NAT; SG không ingress |
| Credential | Node chép `abctl local credentials` vào SSM SecureString `/airbyte-lab/<name>/credentials/*`; không có trong Terraform state |
| Tự tắt | EventBridge Scheduler → SSM Automation `airbyte-lab-stop`: drain sync, stop kind node, `StopInstances` |

Chi phí tham khảo cũ (Sydney, chưa cập nhật Tokyo): ≈ **$32.8/tháng** khi chạy 4 giờ × 20 ngày; ≈ **$13.0/tháng** khi stopped ([docs/cost-estimation.md](docs/cost-estimation.md)).

## Yêu cầu

- Terraform ≥ 1.14 (provider `hashicorp/aws` 6.46.0), AWS CLI v2, [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html), Python 3.9+.
- Quyền tạo VPC, EC2, EBS, IAM role, S3, SSM document, Scheduler group (người apply). Người vận hành: policy từ output `operator_policy_json`.

## Xác thực AWS

```bash
export AWS_PROFILE="<profile-cua-ban>"
```

```bash
aws sso login --profile "$AWS_PROFILE"
```

```bash
aws sts get-caller-identity
```

## Cấu hình

```bash
cp -n terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
```

Điền `account_id` và `admin_email`. Muốn kết nối TiDB/Airflow qua private IP: giữ VPC riêng và dùng stack [`data-platform-network/`](../data-platform-network/README.md). Tùy chọn cũ là chung VPC với TiDB (`terraform/examples/shared-tidb-lab-subnet.tfvars.example`). Các biến khác có mô tả trong `terraform/variables.tf`.

## Terraform init, plan, apply

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform plan -out=lab.tfplan
```

```bash
terraform -chdir=terraform apply lab.tfplan
```

EC2 chạy ngay sau apply; bootstrap cài Docker, abctl và chạy `abctl local install` trong unit `airbyte-lab.service` (lần đầu tới 30 phút). Chưa có lịch tự tắt AWS cho tới khi `start`; first-boot guard tắt máy sau 240 phút nếu không có phiên. Chạy ngay:

```bash
python3 scripts/lab.py start
```

## Vận hành hằng ngày

Start:

```bash
python3 scripts/lab.py start
```

Stop:

```bash
python3 scripts/lab.py stop
```

Check status:

```bash
python3 scripts/lab.py status --health
```

| Việc | Lệnh |
|---|---|
| Phiên ngắn để thử | `python3 scripts/lab.py start --duration-minutes 30` |
| Log Airbyte / log cài đặt | `python3 scripts/lab.py logs` / `python3 scripts/lab.py logs --bootstrap` |
| Health trên node | `python3 scripts/lab.py health` |
| Áp thay đổi Terraform (chart, values, abctl) | `python3 scripts/lab.py configure` |

`start` lặp lại không gia hạn phiên; `stop` lặp lại an toàn. Mã thoát: 0 OK, 1 lỗi, 2 sai tham số, 3 điều kiện tiên quyết, 4 hết thời gian chờ.

## SSM port forwarding và Web UI

```bash
python3 scripts/lab.py tunnel
```

Giữ cửa sổ mở, vào `http://localhost:8000`. API: `http://localhost:8000/api/public/v1`.

## Lấy thông tin đăng nhập ban đầu an toàn

Sau lần cài đầu, node ghi credential vào SSM SecureString (không in ra log). Đọc trên máy của bạn:

```bash
aws ssm get-parameter --name /airbyte-lab/airbyte-lab/credentials/password --with-decryption --query Parameter.Value --output text
```

Email đăng nhập là `admin_email` trong `lab.auto.tfvars`. Lần cài đầu node tự hoàn tất bước setup của Airbyte bằng email này (không hiện trang `/setup`) và lưu vào `/airbyte-lab/airbyte-lab/credentials/email`. Đổi email: sửa biến, `terraform apply`, rồi `python3 scripts/lab.py configure`. API client: `.../client-id`, `.../client-secret`. Đổi mật khẩu: [docs/installation.md](docs/installation.md#đổi-mật-khẩu-admin).

Muốn đổi Helm values trước lần cài đầu: sửa [terraform/templates/values.yml.tftpl](terraform/templates/values.yml.tftpl). Nếu UI vẫn lỗi khi đăng nhập: [docs/troubleshooting.md](docs/troubleshooting.md#lỗi-đăng-nhập-lần-đầu).

## Kiểm tra application health

```bash
python3 scripts/lab.py health
```

Kỳ vọng `health: OK`, `kind node: airbyte-abctl-control-plane running=true`, `installed: chart=2.1.1 ...`.

## Source, Destination, Connection, sync

Hướng dẫn chi tiết (TiDB, MySQL, S3, Connection ID, API token, log sync): [docs/connectors.md](docs/connectors.md).

## Kiểm tra persistence

1. Tạo một source + destination + connection, chạy một sync.
2. `python3 scripts/lab.py stop`, rồi `python3 scripts/lab.py start`.
3. Kỳ vọng: đăng nhập bằng mật khẩu cũ, connection và lịch sử job còn nguyên, `logs` không có `abctl local install` mới (chỉ `starting existing kind node`).

## Kiểm tra tự tắt

```bash
python3 scripts/lab.py start --duration-minutes 15
```

Sau 15-20 phút `python3 scripts/lab.py status`: node `stopped`, lịch `not found`. Lịch sử: SSM console → Automation → `airbyte-lab-stop`.

## Backup và recovery

Snapshot ổ data khi đã stop:

```bash
aws ec2 create-snapshot --volume-id "$(terraform -chdir=terraform output -raw data_volume_id)" --description "airbyte-lab before change"
```

Log/state nằm trên S3 bucket state/logs. Khôi phục, nâng cấp: [docs/troubleshooting.md](docs/troubleshooting.md).

## Troubleshooting

[docs/troubleshooting.md](docs/troubleshooting.md).

## Terraform destroy

Destroy `data-platform-network/` trước nếu đang dùng. Nếu Airflow nằm chung VPC hoặc thêm rule vào SG Airbyte, destroy Airflow trước. Nếu Airbyte nằm trong subnet TiDB lab, destroy Airbyte trước TiDB.

Nếu `lab.auto.tfvars` đã có `bucket_force_destroy = true` (có sẵn trong file mẫu) và đã apply thì bỏ qua lệnh bật cờ dưới đây.

Chạy lệnh này **khi EC2 đang chạy, trước `lab.py stop`**: EC2 đã stop không còn public IP, nên apply sẽ đòi tạo lại EC2.

Cho phép Terraform tự xóa sạch bucket (state/logs, destination và log ALB nếu bật HTTPS). Lệnh này chưa xóa gì, chỉ bật cờ `force_destroy`; object và mọi version cũ bị **xóa vĩnh viễn** ở bước destroy ngay sau. Cần giữ file nào thì tải về trước (`aws s3 sync`). Muốn giữ bucket thì bỏ qua lệnh này: destroy sẽ báo lỗi ở bucket còn object.

```bash
terraform -chdir=terraform apply -auto-approve -var bucket_force_destroy=true -target=aws_s3_bucket.lab -target='module.public_https[0].aws_s3_bucket.access_logs'
```

```bash
python3 scripts/lab.py stop
```

```bash
terraform -chdir=terraform destroy -auto-approve
```

Destroy xóa ổ dữ liệu (metadata DB, connection). Giữ lại: `data_volume_final_snapshot = true` + apply trước.

Sau khi destroy xong, xóa các tham số SSM còn sót (`/airbyte-lab/<name>/*`: credential, phiên, khóa). Lệnh liệt kê, yêu cầu gõ tên lab để xác nhận, và từ chối nếu EC2 hoặc ổ EBS của lab còn tồn tại. **Không khôi phục được**; bỏ qua nếu còn định dựng lại từ snapshot.

```bash
python3 scripts/lab.py purge-parameters
```

Chỉ xem, không xóa: thêm `--dry-run`.

## Kiểm tra chi phí sau khi stop

```bash
aws ec2 describe-instances --instance-ids "$(terraform -chdir=terraform output -raw instance_id)" --query "Reservations[].Instances[].State.Name" --output text
```

```bash
aws ec2 describe-volumes --filters Name=tag:AirbyteLabCluster,Values=airbyte-lab --query "Volumes[].[VolumeId,Size,State]" --output table
```

Khi stopped chỉ còn EBS (130 GB ≈ $12.5/tháng) và S3.

## Kiểm tra cục bộ (không gọi AWS)

```bash
terraform -chdir=terraform fmt -check -recursive
```

```bash
terraform -chdir=terraform init -backend=false
```

```bash
terraform -chdir=terraform validate
```

```bash
terraform -chdir=terraform test
```

```bash
python3 -m unittest discover -s tests -t .
```

```bash
python3 tests/render_bootstrap.py render
```
