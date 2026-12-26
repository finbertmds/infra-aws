# Airflow lab trên AWS

Region mặc định: **Tokyo (`ap-northeast-1`)**. Nếu đã có `lab.auto.tfvars`, kiểm tra giá trị `region` ghi đè. Đổi region không di chuyển tài nguyên/dữ liệu đang có; dùng state riêng cho triển khai mới tại Tokyo. Khi dùng subnet hoặc tích hợp stack khác, các tài nguyên phải cùng region.

**Người mới bắt đầu:** đọc [Hướng dẫn sử dụng và bài lab cơ bản](docs/beginner-lab.md). Nếu học cả hai công cụ, làm [lab Airbyte](../airbyte/docs/beginner-lab.md) trước, rồi DAG ba task và cuối cùng tích hợp Airflow → Airbyte.

Chạy các lệnh từ thư mục `airflow/` (zsh/bash trên macOS hoặc Linux; `cd airflow` từ gốc repository). Cần `python3` 3.9+.

Stack Terraform độc lập này dựng **Apache Airflow 3.2.2 (CeleryExecutor) bằng Docker Compose trên 1 EC2**: api-server, scheduler, dag-processor, triggerer, Celery worker, Postgres 16, Redis 7.2. DAG lấy từ S3, log task đẩy lên S3, secret sinh trên node và lưu SSM SecureString, UI qua **SSM port forwarding**, hoặc [HTTPS public](docs/public-https.md) tại `https://airflow.finbert.ngo` khi bật `enable_public_https`. Tự tắt sau **4 giờ**. Thiết kế: [PLAN.md](PLAN.md), [infra.md](infra.md), [docs/](docs/); tích hợp: [../data-platform-docs/MASTER_PLAN.md](../data-platform-docs/MASTER_PLAN.md).

> **Trạng thái kiểm chứng.** Đã chạy cục bộ: `terraform validate`, `terraform test` (mock, 20 run), unit test Python (lifecycle, CLI, script node với binary giả, logic Airbyte job với API giả, cấu trúc DAG với stub Airflow), kiểm tra Compose bằng PyYAML, `bash -n`, ShellCheck. **Chưa chạy trên AWS; chưa import DAG bằng Airflow thật** (Airflow 3.2 không chạy trên Windows, máy không có Docker).

## Kiến trúc

| Thành phần | Mặc định |
|---|---|
| Node | 1 × `m6i.large` (2 vCPU / 8 GiB), AL2023, IMDSv2 hop 2, không key pair |
| Airflow | 3.2.2, Python 3.12, image `apache/airflow:3.2.2-python3.12@sha256:bbe58e32…` + providers airbyte 5.4.2, amazon 9.29.0, mysql 6.6.0 (theo constraints 3.2.2), build trên node |
| Executor | CeleryExecutor + Redis; auth manager FAB (user `admin`) |
| Dữ liệu | EBS gp3 30 GiB `/airflow-data`: Postgres, DAG, log, secret (0600), Docker data-root |
| S3 | `airflow-lab-dags-<account>-<region>` (DAG, versioning), `airflow-lab-logs-…` (remote log, 90d Glacier, 365d xóa) |
| Mạng | VPC riêng `10.45.0.0/16` (nối VPC khác bằng [`data-platform-network/`](../data-platform-network/README.md)); SG không ingress; api-server bind `127.0.0.1:8080` (khi bật HTTPS: mọi interface, SG chỉ nhận 8080 từ ALB) |
| Tích hợp | Connection `airbyte_default` tự tạo từ SSM (client Airbyte); rule SG tới Airbyte 8000, TiDB 4000, Dremio 9047/32010 (tùy chọn) |
| Tự tắt | Scheduler → Automation `airflow-lab-stop`: dừng scheduler → drain worker → api-server → Redis/Postgres → `StopInstances` |

Chi phí tham khảo cũ (Sydney, chưa cập nhật Tokyo): ≈ **$16.3/tháng** (4h × 20 ngày); ≈ **$6.1/tháng** khi stopped.

## Yêu cầu

Terraform ≥ 1.14, AWS CLI v2, Session Manager plugin, Python 3.9+. Người apply cần quyền VPC/EC2/EBS/IAM/S3/SSM/Scheduler; người vận hành: `operator_policy_json`.

## Xác thực AWS

```bash
export AWS_PROFILE="<profile-cua-ban>"
```

```bash
aws sts get-caller-identity
```

## Cấu hình

```bash
cp -n terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
```

Điền `account_id`. Tích hợp với Airbyte/TiDB/Dremio: xem `terraform/examples/integrated-data-platform.tfvars.example` và [../data-platform-docs/deployment-guide.md](../data-platform-docs/deployment-guide.md).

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

Apply cũng upload DAG mẫu (`dags/`) lên bucket DAG. EC2 chạy ngay; lần đầu node build image và migrate DB (~10-15 phút) trong unit `airflow-lab.service`. Chạy ngay:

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
| Log unit + container | `python3 scripts/lab.py logs --lines 200` |
| Log bootstrap | `python3 scripts/lab.py logs --bootstrap` |
| Health | `python3 scripts/lab.py health` |
| Áp thay đổi Terraform (image, providers, settings) | `python3 scripts/lab.py configure` |

## SSM port forwarding và Web UI

```bash
python3 scripts/lab.py tunnel
```

Mở `http://localhost:8080`. REST API: `http://localhost:8080/api/v2`.

## HTTPS public với domain riêng

Terraform tạo ACM certificate, ALB và hai bản ghi Cloudflare (xác thực ACM và `airflow.finbert.ngo`). Gộp [mẫu public-https](terraform/examples/public-https.tfvars.example) vào `terraform/lab.auto.tfvars`, đặt `CLOUDFLARE_API_TOKEN` rồi chạy init/plan/apply như trên. Chi tiết: [docs/public-https.md](docs/public-https.md).

## Lấy thông tin đăng nhập ban đầu an toàn

User: `admin`. Mật khẩu sinh ngẫu nhiên trên node ở lần đầu, lưu SSM SecureString (không có trong state/log):

```bash
aws ssm get-parameter --name /airflow-lab/airflow-lab/secrets/admin-password --with-decryption --query Parameter.Value --output text
```

Đổi mật khẩu trong UI (Security → Users). Bootstrap không bao giờ ghi đè admin đã có.

## Kiểm tra application health

```bash
python3 scripts/lab.py health
```

Kỳ vọng `health: OK (metadatabase and scheduler healthy)` và mọi service `running (healthy)`. Trong UI: chạy DAG `lab_health_check`.

## Deploy DAG, Connection, Variables, trigger

[docs/dag-development.md](docs/dag-development.md): deploy DAG lên S3, cấu hình `airbyte_default`, Variables, trigger, xem log task, scheduler, thêm provider, chạy DAG tích hợp mẫu. Kiểm chứng end-to-end: [../data-platform-docs/integration-guide.md](../data-platform-docs/integration-guide.md).

## Kiểm tra persistence

1. Tạo một Variable, chạy `lab_health_check`.
2. `python3 scripts/lab.py stop` rồi `python3 scripts/lab.py start`.
3. Kỳ vọng: đăng nhập bằng mật khẩu cũ; Variable, Connection (UI) và lịch sử DAG run còn; log `logs --bootstrap` không có “secret … generated” hay migrate lại.

## Kiểm tra auto shutdown

```bash
python3 scripts/lab.py start --duration-minutes 15
```

Sau 15-20 phút: `python3 scripts/lab.py status` → `stopped`, lịch `not found`. Lịch sử Automation: `airflow-lab-stop`.

## Backup và recovery

- Snapshot EBS khi đã stop: `aws ec2 create-snapshot --volume-id "$(terraform -chdir=terraform output -raw data_volume_id)"`.
- Secrets có bản sao SSM (`/airflow-lab/<name>/secrets/*`): nếu mất file trên EBS, node khôi phục từ SSM (không sinh mới, nên Fernet key không đổi).
- DAG nằm trong S3 (versioning, bản cũ giữ 30 ngày); log task trong S3.

## Troubleshooting

[docs/troubleshooting.md](docs/troubleshooting.md).

## Terraform destroy

Destroy Airflow **trước** Airbyte/Dremio/TiDB (stack này thêm rule vào SG của chúng).

Nếu `lab.auto.tfvars` đã có `bucket_force_destroy = true` (có sẵn trong file mẫu) và đã apply thì bỏ qua lệnh bật cờ dưới đây.

Chạy lệnh này **khi EC2 đang chạy, trước `lab.py stop`**: EC2 đã stop không còn public IP, nên apply sẽ đòi tạo lại EC2.

Cho phép Terraform tự xóa sạch bucket (DAG, logs và log ALB nếu bật HTTPS). Lệnh này chưa xóa gì, chỉ bật cờ `force_destroy`; object và mọi version cũ bị **xóa vĩnh viễn** ở bước destroy ngay sau. Cần giữ file nào thì tải về trước (`aws s3 sync`). Muốn giữ bucket thì bỏ qua lệnh này: destroy sẽ báo lỗi ở bucket còn object.

```bash
terraform -chdir=terraform apply -auto-approve -var bucket_force_destroy=true -target=aws_s3_bucket.lab -target='module.public_https[0].aws_s3_bucket.access_logs'
```

```bash
python3 scripts/lab.py stop
```

```bash
terraform -chdir=terraform destroy -auto-approve
```

Destroy xóa EBS data (metadata DB, secret files).

Sau khi destroy xong, xóa các tham số SSM còn sót (`/airflow-lab/<name>/*`: secret, phiên, khóa). Lệnh liệt kê, yêu cầu gõ tên lab để xác nhận, và từ chối nếu EC2 hoặc ổ EBS của lab còn tồn tại. **Không khôi phục được**; bỏ qua nếu còn định dựng lại từ snapshot, vì trong đó có bản sao Fernet key.

```bash
python3 scripts/lab.py purge-parameters
```

Chỉ xem, không xóa: thêm `--dry-run`.

## Kiểm tra chi phí sau khi stop

```bash
aws ec2 describe-instances --instance-ids "$(terraform -chdir=terraform output -raw instance_id)" --query "Reservations[].Instances[].State.Name" --output text
```

```bash
aws ec2 describe-volumes --filters Name=tag:AirflowLabCluster,Values=airflow-lab --query "Volumes[].[VolumeId,Size,State]" --output table
```

Khi stopped chỉ còn EBS 60 GB (≈ $5.8/tháng) và S3; nếu bật HTTPS public, ALB và public IPv4 của nó vẫn tính phí.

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
