# Dremio lab trên AWS

**Mới bắt đầu dùng Dremio?** Xem [Hướng dẫn sử dụng cơ bản](docs/getting-started.md): mở Web UI, kết nối S3, thực hành SQL và lưu view để dùng lại.

Chạy các lệnh trong hướng dẫn này từ thư mục `dremio/` (`cd dremio` từ gốc repository). Trên Windows, dùng `python` thay cho `python3` nếu cần.

Stack Terraform độc lập này dựng môi trường **Dremio OSS (bản miễn phí) chạy bằng Docker trên 1 EC2**, giống mô hình của Dremio PoC, để kiểm tra SQL trên dữ liệu TiDB và file S3. Dremio chỉ chạy theo phiên: một lệnh bật, **tự tắt sau 4 giờ** tính từ lúc bắt đầu phiên, có lệnh tắt thủ công. Web UI không mở ra Internet mặc định; truy cập qua **SSM port forwarding**. Có thể bật [HTTPS public với ACM + ALB + Cloudflare](docs/public-https.md) cho `dremio.finbert.ngo`. Thiết kế và lý do: [PLAN.md](PLAN.md), [infra.md](infra.md), [docs/](docs/).

> **Trạng thái kiểm chứng.** Mã đã qua kiểm tra cục bộ: `terraform validate`, `terraform test` với provider giả lập (30 run), 87 unit test Python (AWS CLI giả lập, script bash với binary giả), `bash -n` và ShellCheck trên script và bootstrap đã render. **Chưa chạy `terraform plan`/`apply` trên AWS và chưa có kiểm chứng thực tế.** Làm mục [Kiểm tra tự tắt](#kiểm-tra-tự-tắt-bằng-phiên-rút-ngắn) trước khi tin vào cơ chế tự tắt.

## Kiến trúc

| Thành phần | Mặc định |
|---|---|
| Node | 1 × `r6i.2xlarge` (8 vCPU / 64 GiB), Amazon Linux 2023, IMDSv2, không key pair |
| Dremio | `dremio/dremio-oss:26.0.5` ghim digest, Docker `--network host`, `dremio.service` (systemd, tự khởi động khi boot); heap/direct tự tính từ RAM |
| Dữ liệu | EBS gp3 100 GiB mã hóa, mount `/dremio-data` (metadata, reflection, job result, spill, log), giữ qua stop/start |
| Mạng | VPC riêng `10.43.0.0/16`, public subnet một AZ, IGW, S3 gateway endpoint, không NAT; hoặc subnet có sẵn (TiDB lab) |
| Truy cập | SSM Session Manager / port forwarding: 9047 Web UI, 31010 JDBC/ODBC, 32010 Arrow Flight. Security Group không có ingress |
| S3 | Bucket lab chỉ đọc `dremio-lab-src-<account>-<region>`; thêm bucket có sẵn qua `s3_read_bucket_names` |
| TiDB | Tùy chọn: VPC peering + rule TCP 4000, do [`data-platform-network/`](../data-platform-network/README.md) quản lý |
| Tự tắt | EventBridge Scheduler (lịch một lần/phiên) → SSM Automation `dremio-lab-stop`: dừng Dremio có timeout, rồi `StopInstances` kể cả khi bước trước lỗi |

Chi phí ước tính (Tokyo): ≈ **$62/tháng** khi chạy 4 giờ × 20 ngày, ≈ **$12.6/tháng** khi stopped. Chi tiết: [docs/cost-estimation.md](docs/cost-estimation.md).

## Cấu trúc thư mục

| Đường dẫn | Nội dung |
|---|---|
| `terraform/` | Root module: mạng, SG, IAM, EC2, EBS, S3, bootstrap, tự tắt |
| `terraform/lab.auto.tfvars.example`, `terraform/examples/` | Mẫu biến: TiDB lab, Tokyo, dev 16 GiB, cấu hình tiết kiệm 32 GiB |
| `terraform/https.tf`, `terraform/modules/public_https/` | HTTPS public tùy chọn: ACM, ALB, DNS Cloudflare; [hướng dẫn](docs/public-https.md) |
| `terraform/tests/` | `terraform test` với `mock_provider` |
| `scripts/lab.py`, `scripts/dremiolab/` | CLI: `start`, `stop`, `status`, `configure`, `health`, `logs`, `tunnel` |
| `scripts/remote/` | Script trên node: `dremio-lab-run` (ExecStart), `dremio-lab-services` |
| `tests/` | Unit test Python và script render bootstrap |
| `docs/` | Truy vết yêu cầu, kiến trúc, chi phí, xử lý sự cố |

## Yêu cầu

- Terraform 1.14+ (provider `hashicorp/aws` ghim 6.46.0), Python 3.9+ (chỉ thư viện chuẩn), AWS CLI v2.
- [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) cho `tunnel`.
- Người chạy `terraform apply` cần quyền tạo VPC, EC2, EBS, IAM role, S3, SSM document, Scheduler group. Người vận hành hằng ngày chỉ cần policy từ output `operator_policy_json`.

## Xác thực AWS

Dùng profile của tài khoản đích (SSO hoặc access key có MFA, theo `iam-mfa/` của repository):

```bash
export AWS_PROFILE=<profile-cua-ban>
```

```bash
aws sso login --profile "$AWS_PROFILE"
```

```bash
aws sts get-caller-identity
```

Terraform từ chối chạy nếu tài khoản khác `account_id` (`allowed_account_ids`); `lab.py` cũng kiểm tra tài khoản trước mọi lệnh.

## Cấu hình

```bash
cp terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
```

Mở `terraform/lab.auto.tfvars`, điền `account_id`. Các biến thường dùng:

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `region` | `ap-northeast-1` | Phải trùng region TiDB lab nếu muốn kết nối TiDB lab; PoC dùng `ap-northeast-1` |
| `instance_type` | `r6i.2xlarge` | ≥ 16 GiB RAM, x86_64 |
| `data_volume_gb` | `100` | Ổ `/dremio-data` |
| `session_duration_minutes` | `240` | Thời lượng phiên trước khi tự tắt |
| `existing_subnet_id`, `tidb_security_group_id` | `null` | Chỉ cho mô hình cũ chung VPC với TiDB (xem bên dưới) |
| `s3_read_bucket_names` | `[]` | Bucket có sẵn cho Dremio đọc |
| `dremio_image` | 26.0.5 ghim digest | Đổi khi nâng cấp ([docs/troubleshooting.md](docs/troubleshooting.md#nâng-cấp-dremio)) |

Ví dụ khác: `terraform/examples/*.tfvars.example`.

### Instance nhỏ hơn cho dev thử nghiệm

| Mẫu | Instance | RAM | Data EBS | Tự tắt mỗi phiên | Phù hợp |
|---|---|---|---|---|---|
| [dev-16gb](terraform/examples/dev-16gb.tfvars.example) | `t3.xlarge` (4 vCPU) | 16 GiB | 50 GiB | 60 phút | Thử Web UI, kết nối TiDB/S3, SQL trên dữ liệu nhỏ |
| [economy-32gb](terraform/examples/economy-32gb.tfvars.example) | `r6i.xlarge` (4 vCPU) | 32 GiB | 50 GiB | 240 phút | Thử SQL cần nhiều RAM hơn |

Để dùng mẫu dev cho stack mới:

```bash
cp terraform/examples/dev-16gb.tfvars.example terraform/lab.auto.tfvars
```

Sửa `account_id` trước khi chạy plan/apply. Nếu đã có `lab.auto.tfvars`, chép các biến cần đổi vào file hiện tại để giữ cấu hình tài khoản, mạng và nguồn S3. Cả hai mẫu kế thừa region mặc định Tokyo. Stack yêu cầu tối thiểu 16 GiB RAM và x86_64; mẫu 16 GiB chỉ dành cho thử nghiệm nhẹ. [T3 dùng CPU credit](https://aws.amazon.com/ec2/instance-types/t3/); chế độ Unlimited có thể phát sinh phí credit khi CPU cao kéo dài.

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

State lưu cục bộ trong `terraform/` (riêng với TiDB lab); `.gitignore` đã loại state và `*.tfvars`.

`apply` tạo EC2 và EC2 **chạy ngay**: bootstrap cài Docker, mount ổ dữ liệu, kéo image và khởi động Dremio (5-10 phút). Lúc này chưa có lịch tự tắt AWS; **first-boot guard** sẽ tắt máy sau 240 phút nếu bạn không chạy `start`. Chạy ngay:

```bash
python3 scripts/lab.py start
```

## Vận hành hằng ngày

| Việc | Lệnh |
|---|---|
| Bật (đặt lịch tự tắt trước, chờ Web UI sẵn sàng) | `python3 scripts/lab.py start` |
| Tắt ngay (Dremio dừng graceful, EBS giữ nguyên) | `python3 scripts/lab.py stop` |
| Trạng thái node, phiên, lịch, khóa | `python3 scripts/lab.py status` |
| Thêm trạng thái Dremio trên node | `python3 scripts/lab.py status --health` |
| Mở Web UI | `python3 scripts/lab.py tunnel` |
| Log Dremio / log bootstrap | `python3 scripts/lab.py logs` / `python3 scripts/lab.py logs --bootstrap` |
| Áp dụng thay đổi Terraform lên node đang chạy | `python3 scripts/lab.py configure` |

Start Dremio:

```bash
python3 scripts/lab.py start
```

Stop Dremio:

```bash
python3 scripts/lab.py stop
```

Kiểm tra trạng thái:

```bash
python3 scripts/lab.py status --health
```

- `start` gọi lại khi phiên đang chạy **không gia hạn** hạn tắt. `--duration-minutes N` chỉ rút ngắn phiên mới (5 đến `session_duration_minutes`).
- `stop` gọi lại khi đã stopped là an toàn; nếu hết `--timeout` mà máy chưa stopped, lịch tự tắt vẫn giữ.
- `start` không bật TiDB lab. Bật TiDB riêng bằng `python3 scripts/lab.py start` trong thư mục `tidb/`.
- Mã thoát: 0 OK, 1 lỗi, 2 sai tham số, 3 điều kiện tiên quyết (khóa, sai tài khoản, node chưa chạy), 4 hết thời gian chờ.

## Truy cập Dremio Web UI (SSM port forwarding)

```bash
python3 scripts/lab.py tunnel
```

Giữ cửa sổ này mở, rồi mở `http://localhost:9047`. Cổng khác: `--port jdbc` (31010), `--port flight` (32010), `--local-port N` nếu cổng local đã dùng. Lệnh `aws ssm start-session` tương đương có trong output `ssm_tunnel_command`.

Kết nối JDBC qua tunnel: `jdbc:dremio:direct=localhost:31010` (Dremio JDBC driver).

## Khởi tạo admin account

Lần đầu mở Web UI, Dremio hiện form tạo tài khoản quản trị (họ tên, username, email, mật khẩu). Tạo ngay sau lần `start` đầu tiên: trước khi có admin, bất kỳ ai có quyền port forwarding tới instance đều có thể tạo admin. Terraform và các script **không** tạo, lưu hay reset admin; tài khoản nằm trong KV store trên ổ `/dremio-data` và giữ qua stop/start. Lưu mật khẩu trong password manager của bạn.

Kiểm tra nhanh trong SQL Runner:

```sql
SELECT * FROM sys.version
```

## HTTPS public với domain riêng

Gộp [mẫu public-https](terraform/examples/public-https.tfvars.example) vào `terraform/lab.auto.tfvars`, đặt `CLOUDFLARE_API_TOKEN` rồi chạy cùng lệnh `terraform init/plan/apply` ở trên. Xem [hướng dẫn đầy đủ](docs/public-https.md) cho `dremio.finbert.ngo`, cấu hình token, chi phí ALB khi EC2 dừng và cách kiểm tra HTTPS.

## Kết nối S3

1. Tải file mẫu lên bucket lab (tên bucket trong output):

   ```bash
   terraform -chdir=terraform output -raw lab_bucket_name
   ```

   ```bash
   printf 'item,qty\nA,10\nB,20\n' > sample.csv && aws s3 cp sample.csv "s3://$(terraform -chdir=terraform output -raw lab_bucket_name)/sample/sales.csv"
   ```

2. Trong Dremio: **Add Source → Amazon S3**, tên `lab_s3`, Authentication **EC2 Metadata** (dùng instance role, không nhập key), Encrypt connection bật. Ở "Allowlisted buckets" điền tên bucket lab.
3. Mở `lab_s3 → <bucket> → sample → sales.csv`, chọn Format File → Text (delimited), bật "Extract Field Names".
4. Truy vấn (thay `<bucket>` bằng tên bucket lab):

   ```sql
   SELECT * FROM lab_s3."<bucket>".sample."sales.csv" LIMIT 10
   ```

Bucket chỉ đọc mặc định (như PoC). Bucket có sẵn khác: thêm tên vào `s3_read_bucket_names`, `terraform apply` (không cần restart Dremio).

## Kết nối TiDB lab

Điều kiện: TiDB lab (`tidb/`) và Dremio đã apply ở **cùng region**, mỗi stack trong VPC riêng.

1. Khai báo `tidb` và `dremio` trong stack [`data-platform-network/`](../data-platform-network/README.md) rồi apply. Stack đó tạo peering, route và rule TCP 4000 trên SG TiDB.

2. Kiểm tra link `dremio-tidb` đã có:

   ```bash
   terraform -chdir=../data-platform-network/terraform output links
   ```

   Tùy chọn cũ, chung VPC với TiDB: `terraform/examples/with-tidb-lab.tfvars.example` (user TiDB khi đó dùng `10.42.%`). Đổi subnet của một stack Dremio đã tạo sẽ thay instance, và thay cả ổ dữ liệu nếu AZ đổi; snapshot trước.

3. Bật TiDB lab (IP của `tidb-1` chỉ cần khi tắt `private_dns_name`):

   ```bash
   (cd ../tidb && python3 scripts/lab.py start)
   ```

   ```bash
   terraform -chdir=../tidb/terraform output nodes
   ```

4. Tạo user chỉ đọc cho Dremio trên TiDB (qua tunnel SQL của TiDB lab, xem `tidb/README.md`). Tự chọn mật khẩu, không ghi vào repository:

   ```sql
   CREATE USER 'dremio'@'10.43.%' IDENTIFIED BY '<mat-khau-ban-chon>';
   GRANT SELECT ON <database>.* TO 'dremio'@'10.43.%';
   ```

5. Trong Dremio: **Add Source → MySQL**, tên `tidb_lab`, Host = `tidb.data-platform.internal`, Port `4000`, Authentication Master Credentials (user `dremio`). Thử:

   ```sql
   SELECT * FROM tidb_lab.<database>.<table> LIMIT 10
   ```

TiDB không nằm trong danh sách hỗ trợ chính thức của connector MySQL của Dremio (MySQL ≥ 5.5.3); PoC đã truy vấn được bảng TiDB. Kiểm tra kỹ SQL mục tiêu (hàm, kiểu dữ liệu, pushdown). TiDB thật của hệ thống (tài khoản Data Lake, NLB 4000) cần peering cross-account; stack network hỗ trợ khác account nhưng chưa kiểm chứng với hệ thống thật ([docs/architecture.md §8](docs/architecture.md#8-tích-hợp-tidb)).

## Kiểm tra tự tắt bằng phiên rút ngắn

```bash
python3 scripts/lab.py start --duration-minutes 15
```

Tạo một space hoặc view trong Dremio. Sau khoảng 15-20 phút:

```bash
python3 scripts/lab.py status
```

Kỳ vọng: node `stopped`, deadline đã qua, lịch tự tắt `not found` (đã chạy và tự xóa). Bật lại, đăng nhập bằng admin cũ và thấy space/view vừa tạo:

```bash
python3 scripts/lab.py start
```

## Troubleshooting

Xem [docs/troubleshooting.md](docs/troubleshooting.md): Dremio không lên, ổ dữ liệu chưa mount, thiếu bộ nhớ, lỗi nguồn S3/TiDB, áp dụng thay đổi cấu hình, snapshot, nâng cấp, tăng dung lượng ổ.

## Quyền IAM

```bash
terraform -chdir=terraform output -raw operator_policy_json
```

Gắn policy này cho user/role vận hành (Terraform không tự gắn). Policy chỉ cho start/stop instance có tag `DremioLabCluster`, tạo/xóa lịch theo prefix, gửi lệnh/port forwarding tới đúng instance Dremio, đọc/ghi tham số phiên và khóa.

## Chi phí khi EC2 stopped

Khi stopped vẫn trả tiền cho: EBS root + data (~$12.5/tháng với 130 GB gp3), bucket S3 lab và object, snapshot nếu có. Không trả: EC2, public IPv4, Scheduler, Parameter Store Standard. Không có NAT Gateway hay Load Balancer.

## Terraform destroy

Destroy `data-platform-network/` trước. Nếu Dremio nằm trong subnet TiDB lab, destroy Dremio **trước** TiDB.

Nếu `lab.auto.tfvars` đã có `bucket_force_destroy = true` (có sẵn trong file mẫu) và đã apply thì bỏ qua lệnh bật cờ dưới đây.

Chạy lệnh này **khi EC2 đang chạy, trước `lab.py stop`**: EC2 đã stop không còn public IP, nên apply sẽ đòi tạo lại EC2.

Cho phép Terraform tự xóa sạch bucket (bucket lab và log ALB nếu bật HTTPS). Lệnh này chưa xóa gì, chỉ bật cờ `force_destroy`; object và mọi version cũ bị **xóa vĩnh viễn** ở bước destroy ngay sau. Cần giữ file nào thì tải về trước (`aws s3 sync`). Muốn giữ bucket thì bỏ qua lệnh này: destroy sẽ báo lỗi ở bucket còn object.

```bash
terraform -chdir=terraform apply -auto-approve -var bucket_force_destroy=true -target=aws_s3_bucket.lab -target='module.public_https[0].aws_s3_bucket.access_logs'
```

```bash
python3 scripts/lab.py stop
```

```bash
terraform -chdir=terraform destroy -auto-approve
```

`destroy` xóa ổ dữ liệu (metadata, admin, source). Giữ lại: đặt `data_volume_final_snapshot = true` và `apply` trước khi destroy, hoặc snapshot thủ công ([docs/troubleshooting.md](docs/troubleshooting.md#snapshot-và-khôi-phục-dữ-liệu)).

Sau khi destroy xong, xóa các tham số SSM còn sót (`/dremio-lab/<name>/session` và `lock`). Lệnh liệt kê, yêu cầu gõ tên lab để xác nhận, và từ chối nếu EC2 hoặc ổ EBS của lab còn tồn tại. **Không khôi phục được**; hai tham số này không chứa mật khẩu.

```bash
python3 scripts/lab.py purge-parameters
```

Chỉ xem, không xóa: thêm `--dry-run`.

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
python3 tests/render_bootstrap.py render && shellcheck -s bash scripts/remote/*.sh render/*.sh
```
