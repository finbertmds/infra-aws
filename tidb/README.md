# TiDB lab trên AWS

Region mặc định: **Tokyo (`ap-northeast-1`)**. Nếu đã có `lab.auto.tfvars`, kiểm tra giá trị `region` ghi đè. Đổi region không di chuyển tài nguyên/dữ liệu đang có; dùng state riêng cho triển khai mới tại Tokyo. Tích hợp Airbyte/Airflow cần cùng region.

Chạy các lệnh trong hướng dẫn này từ thư mục `tidb/` (`cd tidb` từ gốc repository).

Stack Terraform độc lập này dựng một cụm TiDB lab gồm **3 EC2: 1 PD + 1 TiKV + 1 TiDB** trong VPC riêng tại `ap-northeast-1`. Cụm chỉ chạy theo phiên: một lệnh bật cả cụm, cụm tự tắt sau **4 giờ** tính từ lúc bắt đầu phiên, và có lệnh tắt thủ công. Thiết kế và lý do: [PLAN.md](PLAN.md), [infra.md](infra.md).

> **Trạng thái kiểm chứng.** Mã đã qua kiểm tra cục bộ: `terraform validate`, `terraform test` với provider giả lập (27 run), 113 unit test Python với AWS giả lập, `shellcheck`. **Chưa chạy `terraform plan`/`apply` trên AWS và chưa có kiểm chứng thực tế.** Làm mục [Kiểm chứng trên AWS](#kiểm-chứng-trên-aws-bằng-phiên-rút-ngắn) trước khi tin vào cơ chế tự tắt.

Cụm **không có HA**: một PD, một TiKV, `replication.max-replicas = 1`. Cấu hình máy thấp hơn khuyến nghị phát triển/test của PingCAP; chỉ dùng để test chức năng, không dùng làm benchmark.

## Kiến trúc

| Thành phần | Mặc định |
|---|---|
| Mạng | VPC `10.42.0.0/16`, một public subnet `10.42.1.0/24` trong một AZ, Internet Gateway, không NAT Gateway |
| Node | Ubuntu 22.04 amd64, IMDSv2 bắt buộc, root + data gp3 mã hóa, ổ data mount tại `/tidb-data` |
| Truy cập | SSM Session Manager và port forwarding; Security Group chỉ cho phép traffic giữa các node trong cụm, không mở cổng nào ra Internet |
| TiUP | Cài trên `tidb-1`; SSH chỉ giữa các node qua private IP, khóa SSH sinh trên `tidb-1` và không rời máy đó |
| Tự tắt | EventBridge Scheduler (lịch một lần mỗi phiên) → SSM Automation `tidb-lab-stop-cluster`: dừng TiDB → TiKV → PD có timeout, rồi `StopInstances` mọi node kể cả khi bước dừng dịch vụ lỗi |
| Trạng thái phiên | SSM Parameter Store `/tidb-lab/<name>/session` và khóa `/tidb-lab/<name>/lock` |

| Vai trò | Số EC2 | Loại máy | Root gp3 | Data gp3 |
|---|---:|---|---:|---:|
| PD | 1 | t3.medium (2 vCPU / 4 GiB) | 20 GiB | 20 GiB |
| TiKV | 1 | t3.xlarge (4 vCPU / 16 GiB) | 20 GiB | 100 GiB |
| TiDB + TiUP | 1 | t3.large (2 vCPU / 8 GiB) | 20 GiB | 20 GiB |

TiDB ghim `v8.5.0` (LTS) qua biến `tidb_version`. Kiểm tra bản vá LTS mới hơn trước khi deploy lần đầu; đổi phiên bản sau khi đã deploy cần `tiup cluster upgrade`, không chỉ đổi biến.

## Cấu trúc thư mục

| Đường dẫn | Nội dung |
|---|---|
| `terraform/` | Root module: mạng, Security Group, IAM, EC2 theo vai trò, topology TiUP, tài nguyên tự tắt |
| `terraform/lab.auto.tfvars.example` | Mẫu biến; `terraform/examples/` có ví dụ 3 TiKV, TiFlash/TiProxy, HA 3 PD + 3 TiKV + 2 TiDB |
| `terraform/tests/` | `terraform test` với `mock_provider`, không cần tài khoản AWS |
| `scripts/lab.py` | CLI vận hành: `start`, `stop`, `status`, `deploy`, `scale-out`, `check`, `topology`, `tunnel`, `tunnel-dashboard`, `tunnel-grafana` |
| `scripts/remote/` | Script chạy trên node qua SSM: cài TiUP và `tidb-lab-services start/stop/status` |
| `tests/` | Unit test Python |
| `docs/operations-lifecycle.md` | Chi tiết phiên, tự tắt, xử lý lỗi, quyền IAM người vận hành |
| `docs/operations-tidb.md` | Chi tiết deploy, SQL, scale-out/scale-in, TiFlash/TiProxy |
| `docs/contract.md` | Giao diện nội bộ giữa các phần |

## Yêu cầu

- Terraform 1.14+ (provider `hashicorp/aws` ghim 6.46.0), Python 3.9+ (chỉ thư viện chuẩn), AWS CLI v2.
- [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) cho `tunnel`; MySQL client để kết nối SQL.
- Thông tin đăng nhập AWS của tài khoản đích (`AWS_PROFILE`). Người chạy `terraform apply` cần quyền tạo VPC, EC2, IAM role, SSM document và Scheduler group. Người vận hành hằng ngày chỉ cần policy từ output `operator_policy_json` (xem [Quyền IAM](#quyền-iam)).

## Cài đặt

1. Tạo file biến và điền `account_id`. Terraform từ chối chạy với tài khoản khác (`allowed_account_ids`).

   ```bash
   cp terraform/lab.auto.tfvars.example terraform/lab.auto.tfvars
   ```

2. Khởi tạo, xem kế hoạch, rồi áp dụng. State lưu cục bộ trong `terraform/`; `.gitignore` đã loại state và `*.tfvars`.

   ```bash
   terraform -chdir=terraform init
   ```

   ```bash
   terraform -chdir=terraform plan -out=lab.tfplan
   ```

   ```bash
   terraform -chdir=terraform apply lab.tfplan
   ```

   Kế hoạch mặc định tạo đúng ba node `pd-1`, `tikv-1`, `tidb-1`. `terraform apply` khởi chạy EC2 ngay khi tạo và **chưa có lịch tự tắt**. Chạy ngay bước 3 để đưa cụm vào một phiên.

3. Đưa cụm vào phiên và deploy TiDB lần đầu. `start` đặt lịch tự tắt trước, rồi chờ EC2 và SSM sẵn sàng; lúc này TiDB chưa được deploy nên `start` chỉ nhắc chạy `deploy`.

   ```bash
   python3 scripts/lab.py start
   ```

   ```bash
   python3 scripts/lab.py deploy
   ```

   `deploy` sinh khóa SSH trên `tidb-1`, phân phối public key, cài TiUP, ghi topology, cài `tidb-lab-services`, chạy `tiup cluster check --apply`, `tiup cluster deploy` (bỏ qua nếu cluster đã tồn tại), đặt mật khẩu `root` nếu chưa có, khởi động dịch vụ và kiểm tra `max-replicas`. Gọi lại an toàn.

4. Lấy mật khẩu `root` mà `deploy` vừa sinh và lưu vào SSM Parameter Store. Lệnh in mật khẩu ra màn hình:

   ```bash
   python3 scripts/lab.py root-password
   ```

   Trên macOS, chép thẳng vào clipboard để không hiện mật khẩu:

   ```bash
   python3 scripts/lab.py root-password | pbcopy
   ```

   Nếu lệnh báo tham số chưa tồn tại vì cluster đã có mật khẩu do bạn tự đặt, lưu mật khẩu đó bằng `python3 scripts/lab.py root-password --import`. Chi tiết: [Mật khẩu root](docs/operations-tidb.md#mật-khẩu-root).

CLI đọc cấu hình từ `terraform output -json lab_config`. Có thể truyền file JSON qua `--config` hoặc biến `TIDB_LAB_CONFIG`. Mọi lệnh thay đổi trạng thái đều kiểm tra tài khoản AWS hiện tại khớp `account_id` trước khi chạy.

## Vận hành hằng ngày

| Việc | Lệnh |
|---|---|
| Bắt đầu phiên (bật cả cụm, khởi động PD → TiKV → TiDB) | `python3 scripts/lab.py start` |
| Xem trạng thái node, SSM, hạn tự tắt, lịch, khóa | `python3 scripts/lab.py status` |
| Mở tunnel SQL tới `tidb-1:4000` | `python3 scripts/lab.py tunnel --exec` |
| Lấy mật khẩu `root` của TiDB | `python3 scripts/lab.py root-password` |
| Mở TiDB Dashboard trên cổng local `2379` | `python3 scripts/lab.py tunnel-dashboard --exec` |
| Mở Grafana trên cổng local `3000` | `python3 scripts/lab.py tunnel-grafana --exec` |
| Kiểm tra cluster và replica | `python3 scripts/lab.py check` |
| Bật Top SQL, biểu đồ Overview và Grafana | [Triển khai monitoring](docs/operations-tidb.md#bật-monitoring-và-top-sql) |
| Đọc Dashboard và khoanh vùng sự cố production | [Hướng dẫn vận hành Dashboard](docs/dashboard-production.md) |
| Kiểm tra TiDB, TiKV và PD bằng Grafana | [Hướng dẫn Grafana cho production](docs/grafana-production.md) |
| Tắt cả cụm ngay | `python3 scripts/lab.py stop` |

Khi tunnel đang mở, ở terminal khác:

```bash
mysql --comments -h 127.0.0.1 -P 4000 -u root -p
```

`deploy` tự đặt mật khẩu `root` ở lần đầu và lưu vào SSM Parameter Store. Cách lấy lại, đổi hoặc nhập mật khẩu có sẵn: [Mật khẩu root](docs/operations-tidb.md#mật-khẩu-root). Nếu cổng 4000 trên máy đang có TiDB khác (ví dụ Docker), mở tunnel với `--local-port 14000` và dùng `-P 14000`.

Quy tắc phiên:

- Hạn tắt = thời điểm `start` của phiên + 240 phút, gồm cả thời gian khởi động. Đây là giới hạn theo phiên, không phải tổng giờ mỗi ngày. Không có lịch tự bật.
- `start` tạo và xác nhận lịch tắt **trước** khi bật EC2; tạo lịch lỗi thì không bật máy. Gọi `start` khi phiên còn hiệu lực **không** gia hạn. Lỗi sau khi đặt lịch vẫn giữ lịch.
- `stop` chạy cùng SSM Automation với lịch tự tắt, rơi về `StopInstances` trực tiếp nếu automation lỗi, chờ mọi EC2 `stopped`, rồi mới xóa lịch của phiên. Nếu quá thời gian chờ, `stop` thoát với mã 4 và lịch tự tắt vẫn còn. Gọi lại khi cụm đã dừng là no-op.
- Lịch của phiên cũ không dừng phiên mới đang còn hiệu lực. `stop` thủ công trùng lúc lịch tự tắt chạy vẫn an toàn.
- Mã thoát: `0` thành công, `1` lỗi, `2` sai tham số, `3` điều kiện chưa đạt (khóa đang giữ, chưa deploy, đang có automation dừng), `4` hết thời gian chờ.

Chi tiết và cách xử lý từng lỗi: [docs/operations-lifecycle.md](docs/operations-lifecycle.md).

## Mở rộng

Tạo EC2 và đưa thành phần vào cluster là hai bước riêng. Tăng `count` trong `roles` chỉ tạo EC2; node mới chưa thuộc cluster cho tới khi chạy `scale-out`.

1. Sửa `roles` trong `terraform/lab.auto.tfvars` (xem `terraform/examples/`), rồi `plan`/`apply`. Khóa node ổn định (`tikv-2`, `tikv-3`, ...), node cũ không đổi.
2. Trong một phiên đang chạy (`start`), đưa node mới vào cluster:

   ```bash
   python3 scripts/lab.py scale-out --nodes tikv-2,tikv-3
   ```

3. Khi đạt 3 TiKV: đặt `pd_max_replicas = 3`, `apply` lại để cập nhật topology, đổi replica bằng pd-ctl và chờ replication hoàn tất trước khi coi là có HA. Các bước cụ thể trong [docs/operations-tidb.md](docs/operations-tidb.md). Terraform từ chối `pd_max_replicas` lớn hơn số TiKV.

TiFlash (`r5.xlarge`) và TiProxy mặc định `count = 0`; ví dụ bật trong `terraform/examples/with-tiflash-tiproxy.tfvars.example`.

**Giảm node:** chạy `tiup cluster scale-in` trên `tidb-1` và chờ node ở trạng thái `Tombstone`, rồi mới giảm `count` và `apply`. Công cụ không tự động xóa dữ liệu hay EC2.

**Lưu ý Terraform:**

- Terraform bỏ qua thay đổi AMI, user data và ổ data của node đã tạo, để không thay thế instance và mất dữ liệu. Tăng ổ data của node cũ bằng `aws ec2 modify-volume` rồi `resize2fs`.
- Đổi `instance_type` cần node đang dừng.
- Giảm `count` sẽ **hủy** node có index lớn nhất cùng ổ data của nó.

## Chi phí

> Region triển khai mặc định đã đổi sang Tokyo (`ap-northeast-1`). Bảng dưới giữ giá tham khảo Sydney (`ap-southeast-2`), lấy từ AWS Price List API ngày 2026-12-04, chưa gồm thuế và chưa cập nhật giá Tokyo; không dùng làm dự toán Tokyo.

| Khoản | Đơn giá | Cấu hình mặc định |
|---|---|---|
| EC2 khi chạy | t3.medium 0.0528, t3.large 0.1056, t3.xlarge 0.2112 USD/giờ | 0.3696 USD/giờ |
| Public IPv4 khi chạy | 0.005 USD/giờ/IP | 0.015 USD/giờ |
| **Một phiên 4 giờ** | | **≈ 1.54 USD** |
| EBS gp3 (tính cả khi cụm dừng) | 0.096 USD/GB-tháng, 3000 IOPS/125 MB/s nền miễn phí | 200 GiB ≈ **19.20 USD/tháng** |
| Scheduler, SSM Automation, Parameter Store (standard), Session Manager | | Không đáng kể ở mức dùng lab |
| NAT Gateway, load balancer | | Không dùng |

Ví dụ 20 phiên 4 giờ mỗi tháng: ≈ 30.8 USD EC2/IPv4 + 19.2 USD EBS ≈ **50 USD/tháng**. Chỉ riêng EBS đã gần chạm ngưỡng 20 USD của [AWS Budgets guardrail](../explore-aws/budgets/README.md) trong repository này; điều chỉnh ngưỡng hoặc giảm ổ đĩa nếu cần.

Các khoản có thể phát sinh thêm: T3 mặc định ở chế độ *unlimited*, nên tải CPU cao kéo dài vượt credit sẽ tính thêm 0.05 USD/vCPU-giờ; snapshot EBS tính theo dung lượng thay đổi; bật TiFlash `r5.xlarge` thêm 0.302 USD/giờ và 120 GiB gp3. [EC2 pricing](https://aws.amazon.com/ec2/pricing/on-demand/) · [EBS pricing](https://aws.amazon.com/ebs/pricing/) · [Public IPv4 pricing](https://aws.amazon.com/vpc/pricing/)

## Giữ dữ liệu

- Dữ liệu nằm trên ổ data gp3 mã hóa tại `/tidb-data` và được giữ qua stop/start.
- Public IP có thể đổi khi bật lại; cluster dùng private IP nên không bị ảnh hưởng.
- `terraform destroy`, giảm `count` hoặc thay thế instance sẽ **xóa** ổ data (`delete_on_termination = true`).

Muốn giữ dữ liệu qua destroy:

1. Dừng cụm bằng `python3 scripts/lab.py stop` để snapshot nhất quán.
2. Snapshot mọi ổ data:

   ```bash
   aws ec2 describe-volumes --region ap-northeast-1 --filters Name=tag:TidbLabCluster,Values=tidb-lab Name=attachment.device,Values=/dev/sdf --query 'Volumes[].VolumeId' --output text
   ```

   ```bash
   aws ec2 create-snapshot --region ap-northeast-1 --volume-id <vol-id> --description "tidb-lab data before destroy"
   ```

3. Hoặc sao lưu logic bằng `tiup br` / Dumpling ra S3 khi cụm đang chạy; cần thêm bucket và quyền IAM, không có sẵn trong stack này.

Khôi phục từ snapshot là thao tác thủ công: tạo volume từ snapshot và gắn vào node cùng vai trò, cùng private IP. Quy trình này chưa được tự động hóa và chưa được kiểm chứng.

## Quyền IAM

- Node chỉ có `AmazonSSMManagedInstanceCore`.
- Role của Automation chỉ được dừng instance có tag `TidbLabCluster = <name>`, gửi lệnh tới `tidb-1` và đọc tham số phiên.
- Role của Scheduler chỉ được khởi chạy đúng document dừng cụm và pass role Automation.
- Policy tối thiểu cho người vận hành (`start`, `stop`, `status`, `deploy`, `scale-out`, `check`, tunnel) có trong output, chưa gắn cho ai:

  ```bash
  terraform -chdir=terraform output -raw operator_policy_json
  ```

## Kiểm chứng trên AWS bằng phiên rút ngắn

Chưa thực hiện. Sau `apply` và `deploy`:

1. Bắt đầu phiên ngắn. `--duration-minutes` chỉ được rút ngắn, không được kéo dài.

   ```bash
   python3 scripts/lab.py start --duration-minutes 20
   ```

2. Mở tunnel, ghi một dòng:

   ```sql
   CREATE DATABASE IF NOT EXISTS labcheck;
   CREATE TABLE IF NOT EXISTS labcheck.t (id INT PRIMARY KEY, note VARCHAR(64));
   REPLACE INTO labcheck.t VALUES (1, 'before-auto-stop');
   ```

3. Không chạy `stop`. Chờ qua hạn tắt, rồi xác nhận mọi node `stopped` và lịch đã biến mất:

   ```bash
   python3 scripts/lab.py status
   ```

4. Bật lại và đọc dòng đó qua tunnel: `SELECT * FROM labcheck.t;`

   ```bash
   python3 scripts/lab.py start
   ```

5. Kiểm tra stop thủ công: chạy `stop` hai lần liên tiếp (lần hai phải là no-op), và chạy `stop` khoảng một phút trước hạn tắt của một phiên ngắn để xem trường hợp trùng lịch.
6. Kiểm tra fallback: trên `tidb-1`, tạm làm `tidb-lab-services stop` treo (ví dụ đổi tên `tiup`), chờ tự tắt; mọi EC2 vẫn phải `stopped`. Khôi phục lại sau đó.

Ghi kết quả vào lịch sử thay đổi trước khi dùng lab thường xuyên.

## Kiểm tra cục bộ

Không cần tài khoản AWS:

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
shellcheck scripts/remote/*.sh terraform/templates/user_data.sh.tftpl
```

Xem topology TiUP được render (cần state sau `apply`):

```bash
python3 scripts/lab.py topology
```

## Xóa lab

Dừng cụm, snapshot nếu cần giữ dữ liệu, rồi:

```bash
terraform -chdir=terraform destroy -auto-approve
```

Xóa schedule group cũng xóa mọi lịch phiên còn lại trong group.

Sau khi destroy xong, xóa các tham số SSM còn sót (`/tidb-lab/<name>/session`, `lock` và `root-password`). Lệnh liệt kê, yêu cầu gõ tên lab để xác nhận, và từ chối nếu EC2 hoặc ổ EBS của lab còn tồn tại. **Không khôi phục được**; `root-password` chứa mật khẩu `root` của TiDB, nên hãy lưu lại trước nếu còn cần (ví dụ để khôi phục từ snapshot).

```bash
python3 scripts/lab.py purge-parameters
```

Chỉ xem, không xóa: thêm `--dry-run`.
