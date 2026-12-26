# Kiến trúc chi tiết — Dremio lab

Tài liệu tham chiếu cho người vận hành và người sửa code. Tổng quan và sơ đồ: [../infra.md](../infra.md). Kế hoạch và lý do lựa chọn: [../PLAN.md](../PLAN.md).

## 1. Thành phần

| Thành phần | Tài nguyên | File |
|---|---|---|
| Mạng (mặc định) | VPC `10.43.0.0/16`, public subnet `10.43.1.0/24` một AZ, IGW, route `0.0.0.0/0`, S3 gateway endpoint, default SG bị khóa | `terraform/network.tf` |
| Mạng (tùy chọn) | Subnet có sẵn (`existing_subnet_id`), ví dụ subnet TiDB lab; không tạo tài nguyên mạng nào | `terraform/locals.tf` |
| Security Group | `<name>-dremio`: không ingress mặc định; egress all; ingress tùy chọn 9047/31010/32010 từ CIDR riêng hoặc SG | `terraform/security.tf` |
| Rule TiDB | Một ingress rule trên SG của TiDB: TCP `tidb_sql_port` từ SG Dremio (chỉ khi `tidb_security_group_id` được đặt, cùng VPC) | `terraform/security.tf` |
| IAM node | Role EC2: `AmazonSSMManagedInstanceCore` + S3 read cho bucket cho phép | `terraform/iam_nodes.tf` |
| EC2 | 1 instance `<name>-dremio-1`, AL2023 x86_64, IMDSv2, root gp3 30 GiB mã hóa | `terraform/nodes.tf` |
| Data volume | `aws_ebs_volume` gp3 100 GiB mã hóa + `aws_volume_attachment` `/dev/sdf` | `terraform/nodes.tf` |
| Bootstrap | user data (gzip) chạy `bootstrap.sh` chế độ `first-boot`; SSM Command document `<name>-configure` chạy cùng script chế độ `configure` | `terraform/dremio.tf`, `terraform/templates/bootstrap.sh.tftpl` |
| Dremio | `dremio.service` (systemd) → `dremio-lab-run` → `docker run --network host dremio/dremio-oss:26.0.5@sha256:…` | `scripts/remote/dremio-lab-run.sh` |
| Điều khiển dịch vụ | `dremio-lab-services start|stop|status|health` | `scripts/remote/dremio-lab-services.sh` |
| Lifecycle | Scheduler group `<name>-sessions`, SSM Automation `<name>-stop`, 2 IAM role, output `operator_policy_json` | `terraform/lifecycle.tf`, `terraform/templates/stop-automation.yaml.tftpl` |
| S3 lab | Bucket `<name>-src-<account>-<region>`: private, SSE-S3, chỉ TLS | `terraform/s3.tf` |
| CLI | `python3 scripts/lab.py start|stop|status|configure|health|logs|tunnel` | `scripts/dremiolab/` |

HTTPS public tùy chọn: `terraform/https.tf` gọi `modules/public_https`, thêm ACM, ALB hai AZ, Cloudflare DNS và SG chỉ mở Web UI từ ALB. Mặc định tắt; xem [public-https.md](public-https.md).

## 2. Luồng mạng

| Luồng | Nguồn → Đích | Port | Cơ chế |
|---|---|---|---|
| Web UI | Laptop → Dremio | 9047 | SSM port forwarding (`AWS-StartPortForwardingSession`), không cần inbound rule |
| JDBC/ODBC, Arrow Flight | Laptop → Dremio | 31010, 32010 | SSM port forwarding (`lab.py tunnel --port jdbc|flight`) hoặc ingress từ `client_ingress_*` |
| Quản trị | Laptop → node | — | SSM Session Manager / Run Command (HTTPS ra endpoint SSM) |
| Kéo image | Node → Docker Hub | 443 | Egress qua IGW (public IPv4) |
| Đọc S3 | Node → S3 | 443 | Gateway endpoint (VPC riêng) hoặc IGW; credential từ IMDSv2 (instance role) |
| Truy vấn TiDB | Dremio → TiDB | 4000 | Private IP trong cùng VPC; rule trên SG TiDB tham chiếu SG Dremio |
| Nội bộ Dremio | localhost | 45678, 2181 | Fabric và ZooKeeper nhúng; không mở trong SG |

Dremio container dùng `--network host`: lắng nghe trực tiếp trên interface của EC2, mọi kiểm soát truy cập do Security Group đảm nhận. Không có rule nào cho `0.0.0.0/0` hay `::/0`; biến `client_ingress_cidrs` từ chối `/0`.

IMDSv2 với hop limit 1 đủ cho container vì không có bridge network (bridge network cần hop limit 2). Nguồn S3 trong Dremio chọn "EC2 Metadata" để dùng instance role.

## 3. Phụ thuộc tài nguyên

```mermaid
flowchart LR
    VPC["aws_vpc.lab / data.aws_subnet.existing"] --> SG["aws_security_group.dremio"]
    VPC --> EC2["aws_instance.dremio"]
    SG --> EC2
    ROLE["aws_iam_role.node + instance profile"] --> EC2
    S3B["aws_s3_bucket.lab"] -.tên bucket.-> POL["aws_iam_role_policy.node_s3"]
    POL --> ROLE
    TPL["templates/bootstrap.sh.tftpl + scripts/remote/*.sh"] --> UD["user_data (first-boot)"]
    TPL --> CFG["aws_ssm_document.configure"]
    UD --> EC2
    EC2 --> ATT["aws_volume_attachment.data"]
    VOL["aws_ebs_volume.data"] --> ATT
    EC2 --> STOPDOC["aws_ssm_document.stop"]
    AROLE["aws_iam_role.stop_automation"] --> STOPDOC
    STOPDOC --> SROLE["aws_iam_role.scheduler (policy)"]
    SG --> TIDBRULE["ingress rule trên SG TiDB (tùy chọn)"]
    EC2 --> OUT["output lab_config"]
```

- Instance khởi động trước khi volume được gắn: bootstrap chờ tối đa 600 giây cho đĩa dữ liệu.
- `aws_volume_attachment.stop_instance_before_detaching = true`: khi destroy/thay instance, Terraform stop instance trước rồi mới tháo ổ, filesystem được unmount qua shutdown bình thường.
- Stack Dremio không đọc state của TiDB. Khi dùng TiDB lab, chỉ truyền ID (`existing_subnet_id`, `tidb_security_group_id`). Thứ tự destroy: **Dremio trước, TiDB sau** (ENI của Dremio nằm trong subnet TiDB).

## 4. Lưu trữ và persistence

| Dữ liệu | Vị trí | Persistent? | Ghi chú |
|---|---|---|---|
| KV store (user, space, source config, credential source đã mã hóa, lịch sử job) | `/dremio-data/dremio/db` | **Có** — EBS data | Mất dữ liệu này = mất admin và mọi cấu hình |
| ZooKeeper nhúng | `/dremio-data/dremio/zk` | Có | |
| Distributed store (reflection, upload, job result, scratch) | `/dremio-data/dremio/dist` (`paths.dist=file:///opt/dremio/data/dist`) | Có | Reflection tạo lại được nhưng tốn thời gian |
| Spill | `/dremio-data/dremio/spill` | Có (tạm) | Tạo lại được |
| Log Dremio | `/dremio-data/log` + journald | Có | |
| Docker engine, image Dremio | root volume | Tạo lại được | `docker pull` theo digest |
| `/etc/dremio-lab/dremio.env`, `dremio.service`, script | root volume | Tạo lại được | `lab.py configure` |

Bảo đảm khi stop/start:

- Ổ data mount bằng UUID trong `/etc/fstab` (`nofail`); `dremio.service` có `RequiresMountsFor=/dremio-data`; `dremio-lab-run` kiểm tra `mountpoint` và **từ chối chạy** nếu ổ chưa mount, nên Dremio không bao giờ ghi metadata vào root disk.
- Bootstrap chỉ format khi `blkid` không thấy filesystem; không bao giờ dùng `mkfs -f`.
- Bootstrap không cài lại Docker/kéo lại image nếu đã có; không đụng tới KV store; không reset admin.
- Thay instance (ví dụ đổi AMI thủ công): instance mới gắn cùng volume, bootstrap first-boot mount lại filesystem cũ.
- Đổi `name`, `availability_zone`, `existing_subnet_id` hoặc `data_volume_gb` giảm (không cho phép) sẽ thay volume → **mất dữ liệu**. Snapshot trước khi đổi.
- `terraform destroy` xóa volume. Bật `data_volume_final_snapshot = true` hoặc snapshot thủ công nếu cần giữ.

## 5. Bộ nhớ Dremio

`dremio-lab-run` tính mỗi lần start từ `MemTotal`:

```
reserve = max(2048 MiB, RAM/8)       # OS, Docker, page cache
usable  = RAM - reserve              # phải ≥ 6144 MiB, nếu không thì từ chối chạy
heap    = clamp(usable/4, 2048, 16384)
direct  = usable - heap
```

| Instance | MemTotal (≈) | Heap | Direct |
|---|---:|---:|---:|
| r6i.2xlarge (64 GiB) | 63 GiB | ≈ 13.8 GiB | ≈ 41.3 GiB |
| r6i.xlarge (32 GiB) | 31 GiB | ≈ 6.8 GiB | ≈ 20.3 GiB |
| t3.xlarge (16 GiB) | 15.4 GiB | ≈ 3.4 GiB | ≈ 10.1 GiB |

Giới hạn heap 16 GiB theo hướng dẫn Dremio cho coordinator (≥ 18 GB thì heap 16 GB, phần còn lại direct). Biến môi trường `DREMIO_MAX_HEAP_MEMORY_SIZE_MB` / `DREMIO_MAX_DIRECT_MEMORY_SIZE_MB` theo trang `dremio-env` của Dremio. Có thể cố định bằng `dremio_memory = { heap_mb, direct_mb }`.

## 6. Lifecycle

Tái sử dụng nguyên thiết kế TiDB lab (`tidb/docs/operations-lifecycle.md`), khác ở bước dịch vụ:

| Thao tác | Luồng |
|---|---|
| `start` | Khóa SSM Parameter → từ chối nếu stop automation đang chạy → dùng lại phiên đang active (không gia hạn) hoặc tạo phiên mới → tạo + xác nhận lịch EventBridge Scheduler (`at(...)`, `ActionAfterCompletion=DELETE`) → ghi session → chờ instance hết `stopping` → `StartInstances` → chờ `running` và SSM online → `dremio-lab-services start --timeout N` (hủy guard shutdown, `systemctl start dremio`, chờ HTTP 9047) |
| Hết phiên | Scheduler → SSM Automation `<name>-stop` với `SessionId` → kiểm tra phiên (lịch cũ không tắt phiên mới) → `dremio-lab-services stop --timeout 300` (systemctl stop → `docker stop -t 120`, `docker kill` nếu quá hạn) → `StopInstances` kể cả khi bước trên lỗi |
| `stop` | Khóa → nếu đã stopped thì chỉ kết thúc phiên → chạy cùng Automation (`SessionId` hiện tại hoặc `manual`) → fallback `StopInstances` nếu Automation lỗi/treo → chờ `stopped` → xóa lịch → session `ended`. Nếu chưa stopped trong `--timeout`, giữ lịch tự tắt |
| `status` | Trạng thái EC2, SSM, phiên, lịch, khóa; `--health` thêm trạng thái Dremio trên node |
| First-boot guard | `terraform apply` khởi chạy EC2 khi chưa có phiên. Bootstrap đặt `shutdown -h +240`; `start` hủy nó. Instance tắt bằng OS shutdown vẫn là `stopped` (`instance_initiated_shutdown_behavior = stop`) |

Thứ tự graceful: SSM Automation cho `dremio-lab-services stop` tối đa `service_stop_timeout_seconds` (300 s), lớn hơn `dremio_stop_timeout_seconds` (120 s, precondition kiểm tra). Khi OS shutdown thường (guard, reboot), systemd gọi `ExecStop` với `TimeoutStopSec = 150 s`.

Không có thao tác nào start/stop TiDB. TiDB lab có lifecycle riêng (`tidb/scripts/lab.py`), tag và tên tham số khác (`TidbLabCluster`, `/tidb-lab/...`), nên hai lịch tự tắt không ảnh hưởng nhau.

## 7. Bảo mật và IAM

| Principal | Quyền | Giới hạn |
|---|---|---|
| EC2 node role | SSM core; `s3:GetBucketLocation`, `s3:ListAllMyBuckets` (`*`, theo tài liệu Dremio); `s3:ListBucket`/`s3:GetObject` chỉ bucket cho phép; ghi bucket lab nếu `lab_bucket_allow_write` | Không Glue, KMS, Secrets Manager, EC2 |
| Stop automation role | `ec2:StopInstances` chỉ instance có tag `DremioLabCluster=<name>`; `ssm:SendCommand` chỉ instance Dremio + `AWS-RunShellScript`; đọc tham số session | Trust `ssm.amazonaws.com` + `aws:SourceAccount` + `aws:SourceArn` |
| Scheduler role | `ssm:StartAutomationExecution` chỉ document stop; `iam:PassRole` role automation | Trust `scheduler.amazonaws.com` + `aws:SourceAccount` |
| Người vận hành | Output `operator_policy_json`: start/stop theo tag, schedule theo prefix, SendCommand/StartSession chỉ instance Dremio, tham số session/lock | Không gắn tự động |

Không có secret trong repository, user data, SSM document, output hay log: admin Dremio do người dùng tạo trên Web UI; mật khẩu nguồn TiDB nhập trong Dremio (lưu mã hóa trong KV store) hoặc dùng ARN Secrets Manager. Lưu ý: trước khi admin được tạo, bất kỳ ai có quyền port forwarding tới instance đều có thể tạo admin — hãy tạo ngay sau lần start đầu tiên.

## 8. Tích hợp TiDB

### TiDB lab (được hỗ trợ)

1. Lấy ID từ stack TiDB (chỉ đọc output, không đụng state):
   `terraform -chdir=../tidb/terraform output -raw subnet_id` và `... -raw security_group_id`.
2. Trong `lab.auto.tfvars`, đặt `existing_subnet_id`, `tidb_security_group_id` và ghi đè mặc định Tokyo bằng `region = "ap-southeast-2"` để trùng TiDB lab ở Sydney (hoặc dùng region thực tế của stack TiDB), rồi chạy `terraform apply`.
3. Stack Dremio thêm **một** rule vào SG TiDB lab: TCP 4000 từ SG Dremio. Rule này thuộc state Dremio, bị xóa khi destroy Dremio. SG TiDB lab không có rule inline nên không có xung đột drift. Nếu stack TiDB thay SG (`create_before_destroy`), chạy lại `terraform apply` ở Dremio.
4. Bật TiDB bằng lifecycle của TiDB (`python3 scripts/lab.py start` trong `tidb/`), lấy IP: `terraform -chdir=../tidb/terraform output nodes` (`tidb-1.private_ip`).
5. Trong Dremio: Add Source → MySQL, host = private IP `tidb-1`, port 4000, user chỉ có `SELECT`.

### TiDB của hệ thống (chưa hỗ trợ)

TiDB thật ở tài khoản Data Lake, VPC 10.30.0.0/16, SQL qua NLB TCP 4000 → TiProxy. Kết nối cần: VPC peering cross-account (Dremio VPC 10.43.0.0/16 không trùng), route hai phía, cho phép CIDR Dremio trên SG NLB/TiProxy, user TiDB chỉ đọc. Những phần này nằm ở tài khoản/stack khác nên không được tạo ở đây (câu hỏi mở trong PLAN.md).

## 9. Contract `lab_config`

Output `lab_config` (`terraform/lab_config.tf`) là giao diện duy nhất giữa Terraform và `scripts/lab.py`:

| Khóa | Kiểu | Ý nghĩa |
|---|---|---|
| `schema_version` | number | 1 |
| `account_id`, `region`, `name` | string | CLI kiểm tra tài khoản AWS hiện tại trước mọi lệnh |
| `dremio_image` | string | Image ghim digest |
| `control_node` | string | `dremio-1` |
| `nodes` | map | `dremio-1 = { role, instance_id, private_ip, instance_type }` |
| `ports` | map | `web=9047`, `jdbc=31010`, `flight=32010` |
| `lifecycle` | object | `session_duration_minutes`, `service_stop_timeout_seconds`, `stop_document_name`, `configure_document_name`, `schedule_group_name`, `schedule_name_prefix`, `scheduler_target_arn`, `scheduler_role_arn`, `automation_role_arn`, `session_parameter_name`, `lock_parameter_name`, `lock_ttl_seconds` |

Tham số SSM của phiên: `/dremio-lab/<name>/session` (JSON: `session_id`, `started_at`, `deadline`, `duration_minutes`, `schedule_name`, `state`), khóa: `/dremio-lab/<name>/lock`.

Mã thoát CLI: 0 OK, 1 lỗi, 2 sai cú pháp, 3 điều kiện tiên quyết (khóa đang bị giữ, sai tài khoản, node chưa chạy), 4 hết thời gian chờ.

## 10. Mở rộng

- **Tăng cấu hình**: đổi `instance_type` khi instance đang stopped rồi `apply`; bộ nhớ tự tính lại ở lần start sau.
- **Tách coordinator/executor**: `lab_config.nodes` đã theo dạng `<role>-<index>`. Cần thêm instance executor, `dremio.conf` với `services.coordinator.enabled=false`, ZooKeeper dùng chung và distributed store dùng chung (S3 `dremioS3:///…`) — thiết kế riêng khi có yêu cầu.
- **Distributed store trên S3**: khuyến nghị khi có nhiều node hoặc reflection lớn; cần quyền ghi bucket.
- **Public HTTPS (giống PoC)**: ALB/CloudFront + ACM + WAF giới hạn IP, ngoài phạm vi lab.
