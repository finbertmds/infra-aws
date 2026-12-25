# Kế hoạch: Dremio lab trên AWS bằng Terraform

Ngày lập: 2026-12-17. Phạm vi: thiết kế, mã nguồn, tài liệu và kiểm tra cục bộ. **Không** chạy `terraform plan/apply/destroy` với AWS thật.

Tài liệu đi kèm: [infra.md](infra.md) (sơ đồ hạ tầng), [docs/requirements.md](docs/requirements.md) (phân tích tài liệu và truy vết đầy đủ), [docs/architecture.md](docs/architecture.md) (chi tiết kỹ thuật), [docs/cost-estimation.md](docs/cost-estimation.md), [docs/troubleshooting.md](docs/troubleshooting.md).

---

## 1. Executive summary

- Tài liệu dự án chỉ có **một** nguồn về Dremio: báo cáo PoC (2026-10-19). PoC chạy **Dremio bản miễn phí trên Docker, 1 EC2 8 GB / 80 GB, ap-northeast-1**, đọc **bảng TiDB và file S3 (chỉ đọc)**, để khách hàng kiểm SQL cho dashboard tồn kho/doanh số. Hạn chế chính do bộ nhớ: ổn định ~300k dòng, dừng ở ~750k dòng, SQL nặng làm dịch vụ dừng.
- Kiến trúc chọn: **1 EC2 chạy Dremio OSS bằng Docker + systemd** (giống PoC), nhưng 64 GiB RAM (r6i.2xlarge), ổ data EBS riêng giữ metadata, image ghim theo digest (`dremio/dremio-oss:26.0.5`), không có ingress, truy cập qua **SSM port forwarding**.
- Tái sử dụng gần như toàn bộ cơ chế vận hành của TiDB lab: phiên 4 giờ, EventBridge Scheduler → SSM Automation tự tắt, khóa và trạng thái phiên trên Parameter Store, CLI Python `scripts/lab.py`, test mock provider và unit test với AWS giả lập.
- Kết nối TiDB lab: đặt Dremio vào subnet có sẵn của TiDB lab và thêm một rule TCP 4000 vào SG TiDB, chỉ bằng biến đầu vào (không sửa code/state TiDB).
- Chi phí mặc định (Tokyo): ≈ **$62/tháng** với 4 giờ × 20 ngày; ≈ **$12.6/tháng** khi stopped.

## 2. Document analysis

Chi tiết: [docs/requirements.md](docs/requirements.md). Tóm tắt:

| Tài liệu | Phát hiện liên quan |
|---|---|
| Dremio PoC 実施報告書 | Mục đích, edition, Docker 1 EC2, 8 GB/80 GB, Tokyo, nguồn TiDB + S3 `stg-s3-dremio`, HTTPS qua nginx, chức năng dùng, hạn chế 300k/750k dòng, auto-start khi reboot |
| 基本設計書 (HLD) | Region Tokyo, private subnet, SSM, TLS ≥ 1.2, KMS, giám sát CloudWatch, RPO 24h; không nhắc Dremio |
| 詳細設計書 (LLD) | Tag Project/SubSystem/Environment/ManagedBy, đặt tên, CIDR 10.10/10.20/10.30, AL2023 + IMDSv2, IAM mẫu, Terraform ≥ 1.7; không nhắc Dremio |
| drawio | 3 tài khoản/3 VPC + peering, luồng 1-12 Airflow → Airbyte → TiDB/S3; không có Dremio |
| running_cost.xlsx | Chi phí Airbyte/Airflow/TiDB; không có Dremio |
| レポート.xlsx | Môi trường DEV thật: TiDB v8.5.6, NLB TCP 4000 → TiProxy, VPC 10.30.0.0/16 ở tài khoản Data Lake; Airbyte ghi bảng raw JSON vào TiDB |

Không có trong tài liệu: version Dremio, CPU, IOPS, JVM heap/direct, metadata/distributed storage, reflection, xác thực Dremio, công cụ BI, Glue.

## 3. Requirements traceability

Bảng đầy đủ 35 dòng (ID, nguồn, trang/sheet/ô, triển khai, trạng thái): [docs/requirements.md §4](docs/requirements.md#4-bảng-truy-vết-yêu-cầu). Các dòng chính:

| ID | Requirement | Source file | Page/Sheet/Cell | Terraform implementation | Status |
|---|---|---|---|---|---|
| R-01 | Kiểm SQL trên dữ liệu TiDB | PoC xlsx | 1.目的・範囲 D8 | Toàn stack, rule SG TiDB | Done |
| R-02 | Dremio bản miễn phí | PoC xlsx | 1.目的・範囲 D14 | `dremio/dremio-oss` | Done |
| R-03 | Docker trên 1 EC2 | PoC xlsx | 1.目的・範囲 D14 | Docker + systemd, `nodes.tf` | Done |
| R-04 | Version | — | — | 26.0.5 ghim digest | Assumption |
| R-05 | 8 GB / 80 GB | PoC xlsx | D14 vs 4.制約事項 D8 | r6i.2xlarge 64 GiB, data 100 GiB | Conflict resolved |
| R-06 | Region Tokyo | PoC; HLD | D14; p.9, p.22 | Mặc định Tokyo; ghi đè region khi dùng VPC TiDB lab | Đã đổi mặc định sang ap-northeast-1 theo yêu cầu người dùng |
| R-07 | Nguồn TiDB + S3 | PoC xlsx | 1.目的・範囲 D15 | Rule SG TiDB, IAM S3 read, bucket lab | Done (TiDB lab) |
| R-08 | HTTPS qua nginx | PoC xlsx | 1.目的・範囲 D16 | Thay bằng SSM port forwarding | Deviation |
| R-10 | S3 chỉ đọc | PoC xlsx | 2.利用機能 D10 | IAM Get/List | Done |
| R-11 | Tự khởi động khi reboot | PoC xlsx | 4.制約事項 D11 | `systemctl enable` | Done |
| R-16 | Tag bắt buộc | LLD | p.4 §2.2 | `common_tags` | Done |
| R-19 | IMDSv2, AL2023 | LLD | p.11 §6.1 | `metadata_options`, AMI SSM | Done |
| R-33 | Tự tắt 4 giờ, start/stop một lệnh | Đề bài | — | `lifecycle.tf`, `lab.py` | Done |

Phân loại: Confirmed / Assumption / Recommendation / Open question / Conflict được ghi trong cột "Loại" của bảng đầy đủ; các mâu thuẫn X-1…X-6 và lựa chọn ở [docs/requirements.md §5](docs/requirements.md#5-mâu-thuẫn-và-lựa-chọn).

## 4. Existing TiDB Terraform analysis

Đã kiểm tra lại từ mã nguồn `tidb/`: lab ở **ap-southeast-2**, 3 EC2 (PD/TiKV/TiDB) Ubuntu 22.04, VPC riêng `10.42.0.0/16`, public subnet không NAT, SSM, **tự tắt sau 240 phút** (`session_duration_minutes = 240`), state local, provider `hashicorp/aws` 6.46.0, Terraform ≥ 1.14.

| Component | TiDB implementation | Dremio implementation | Reuse/Modify/New | Reason |
|---|---|---|---|---|
| Cấu trúc repo | `terraform/`, `scripts/lab.py` + package, `scripts/remote/`, `tests/`, `docs/`, README/PLAN/infra | Giống hệt, package `dremiolab` | Reuse | Người vận hành dùng chung thói quen |
| Terraform/provider | ≥ 1.14, aws 6.46.0, `allowed_account_ids` | Giống | Reuse | Một phiên bản provider trong repo |
| Backend/state | Local, `.gitignore` state/tfvars | Local, state **riêng** trong `dremio/terraform` | Reuse | Không chung state |
| Naming | `var.name` prefix, khóa node `<role>-<index>` | `dremio-lab`, `dremio-1` | Reuse | |
| Tagging | Project, ManagedBy, `TidbLabCluster` | + SubSystem, Environment (LLD), `DremioLabCluster` | Modify | Theo LLD §2.2; tag khác để IAM không lẫn |
| Variables/validation | Kiểu, mô tả, validation chặt | Giống; thêm validation image digest, `/0`, bucket name | Reuse/Modify | |
| VPC/subnet/route | VPC riêng, 1 public subnet, IGW, không NAT, default SG khóa | Giống, CIDR 10.43.0.0/16, thêm S3 gateway endpoint, tùy chọn subnet có sẵn | Modify | Không trùng TiDB lab; vào VPC TiDB lab khi cần |
| Security Group | Self-referencing cổng TiDB, không public | Không ingress; ingress client tùy chọn; rule vào SG TiDB tùy chọn | New | Dremio là client của TiDB, không phải cluster |
| IAM node | Chỉ SSM core | SSM core + S3 read | Modify | Nguồn S3 |
| EC2/AMI | Ubuntu 22.04, `ignore_changes = [ami, user_data, ebs_block_device]` | AL2023 (LLD), `ignore_changes = [ami, user_data_base64]` | Modify | AL2023 có Docker trong repo, theo LLD |
| EBS | `ebs_block_device` trong instance, `delete_on_termination` | `aws_ebs_volume` + `aws_volume_attachment` riêng, `final_snapshot` tùy chọn | Modify | Metadata sống qua việc thay instance |
| Mount đĩa | Dò đĩa NVMe EBS không phân vùng, chỉ format khi chưa có FS, fstab UUID | Giống (xfs), chờ 600 s vì volume gắn sau | Reuse | |
| User data | Hostname, SSM agent, mount | + Docker, systemd unit, script, kéo image, guard; gzip; dùng lại qua SSM document | Modify/New | Dremio cài lúc boot, không qua TiUP |
| SSM Session Manager/port forwarding | Tunnel 4000 | Tunnel 9047/31010/32010 | Modify | |
| Start/Stop/Status | `lab.py` với khóa, phiên, Budget, fallback | Giống; bước dịch vụ = `dremio-lab-services` | Reuse | Logic đã có test |
| Auto shutdown | Scheduler `at()` một lần → Automation | Giống | Reuse | |
| SSM Automation | Kiểm tra phiên → stop TiDB → StopInstances | Kiểm tra phiên → stop Dremio → StopInstances | Modify | |
| Parameter Store | `/tidb-lab/<name>/session|lock` | `/dremio-lab/<name>/session|lock` | Reuse | Không đụng TiDB |
| First-boot guard | Không có (README cảnh báo) | `shutdown -h +240` lần boot đầu | New | Chặn chi phí sau `apply` |
| Error handling | Exit code 0/1/2/3/4, timeout/fallback | Giống | Reuse | |
| Terraform tests | `mock_provider`, `override_data` | 3 file, 30 run (gồm `expect_failures`) | Reuse | |
| Python tests | `unittest` + FakeAws | Chuyển thể + test ops/CLI + test script bash với fake binary | Reuse/New | |
| Docs | README tiếng Việt, PLAN, infra, docs/ | Giống | Reuse | |

Không sao chép sizing, topology, port hay thứ tự khởi động TiUP của TiDB.

## 5. Architecture options

| Tiêu chí | A. Single-node EC2 (Docker) | B. Distributed nhiều EC2 | C. EKS (Helm chart) |
|---|---|---|---|
| Đáp ứng PoC | Đúng mô hình PoC | Vượt nhu cầu PoC | Không có yêu cầu K8s |
| Chi phí (4h × 20 ngày) | ≈ $62 | ≈ $150+ (coordinator + ≥ 2 executor) | ≈ $73 control plane + node 24/7 nếu không scale về 0 |
| Performance | 64 GiB/8 vCPU, đủ cho SQL kiểm tra | Tốt hơn với truy vấn lớn | Tương đương B |
| Vận hành | Thấp | Trung bình (ZooKeeper, dist store S3) | Cao |
| Persistence | EBS data | EBS coordinator + S3 dist | PVC + S3 |
| Mở rộng | Dọc (đổi instance type) | Ngang | Ngang |
| Start/stop | 1 instance, đơn giản | Nhiều instance, thứ tự | Scale node group, control plane vẫn tính tiền |

## 6. Selected architecture và rationale

Chọn **A — single-node Dremio OSS trên 1 EC2, Docker + systemd**:

- Khớp PoC (Docker, 1 EC2, bản miễn phí) nên kết quả lab so sánh được với PoC.
- Hạn chế của PoC là bộ nhớ chứ không phải số node: 64 GiB giải quyết trực tiếp, chi phí thấp nhất.
- Docker image chính thức ghim theo digest cho phép kiểm chứng toàn vẹn (Dremio không công bố checksum cho tarball trên các trang đã đọc). Tài liệu Dremio ghi Docker "indicated for testing and evaluation purposes" — đúng mục đích lab.
- Start/stop/tự tắt tái sử dụng nguyên cơ chế TiDB lab.

## 7. Architecture diagram

```mermaid
flowchart TB
    USER["Laptop<br/>lab.py start/stop/status/tunnel<br/>Trình duyệt localhost:9047"]

    subgraph AWS["AWS — region mặc định ap-northeast-1"]
        SSM["Systems Manager<br/>Session Manager / Run Command / port forwarding"]
        PS["Parameter Store<br/>/dremio-lab/name/session, lock"]
        SCHED["EventBridge Scheduler<br/>lịch một lần / phiên"]
        AUTO["SSM Automation dremio-lab-stop"]
        S3["S3 bucket lab (đọc)"]

        subgraph VPC["VPC riêng 10.43.0.0/16 — hoặc VPC TiDB lab"]
            subgraph SUB["Public subnet, 1 AZ, không ingress"]
                EC2["EC2 r6i.2xlarge AL2023<br/>systemd dremio.service<br/>Docker: dremio-oss 26.0.5 (host network)<br/>9047 / 31010 / 32010"]
                EBS[("EBS gp3 100 GiB mã hóa<br/>/dremio-data: KV store, dist, spill, log")]
            end
            TIDB["TiDB lab tidb-1 :4000<br/>(tùy chọn, cùng VPC)"]
            S3EP["S3 gateway endpoint"]
        end
    end

    USER -->|"SSM tunnel 9047"| SSM --> EC2
    USER -->|"start: tạo lịch trước"| SCHED
    USER --> PS
    SCHED -->|"hết 4 giờ"| AUTO
    AUTO -->|"1. dremio-lab-services stop"| EC2
    AUTO -->|"2. StopInstances"| EC2
    EC2 --- EBS
    EC2 -->|"MySQL protocol 4000"| TIDB
    EC2 -->|"IAM role, HTTPS"| S3EP --> S3
```

## 8. AWS resource list

| Tài nguyên | Số lượng | Điều kiện |
|---|---:|---|
| `aws_vpc`, `aws_internet_gateway`, `aws_subnet`, `aws_route_table`, `aws_route`, `aws_route_table_association`, `aws_default_security_group` | 1 mỗi loại | `existing_subnet_id = null` |
| `aws_vpc_endpoint` (S3 Gateway) | 1 | như trên và `enable_s3_gateway_endpoint` |
| `aws_security_group` + egress rule | 1 + 1 | luôn |
| `aws_vpc_security_group_ingress_rule.client` | 3 × số nguồn | `client_ingress_*` |
| `aws_vpc_security_group_ingress_rule.tidb_from_dremio` | 1 | `tidb_security_group_id` |
| `aws_iam_role`, instance profile, policy attachment, inline S3 policy | 1 mỗi loại | S3 policy khi có bucket |
| `aws_instance` | 1 | luôn |
| `aws_ebs_volume` + `aws_volume_attachment` | 1 + 1 | luôn |
| `aws_ssm_document` (configure, stop) | 2 | luôn |
| `aws_scheduler_schedule_group` | 1 | luôn (lịch từng phiên do CLI tạo) |
| `aws_iam_role` + policy (automation, scheduler) | 2 + 2 | luôn |
| `aws_s3_bucket` + public access block + ownership + encryption + policy | 1 bộ | `create_lab_bucket` |

Không tạo: NAT Gateway, Load Balancer, Elastic IP, Interface Endpoint, KMS key, CloudWatch, Route 53.

## 9. Network design

- Mặc định: VPC riêng `10.43.0.0/16` / subnet `10.43.1.0/24`, không trùng TiDB lab `10.42.0.0/16` và VPC hệ thống `10.10/10.20/10.30.0.0/16` nên có thể peering sau này.
- Node có public IPv4 chỉ để đi ra (SSM, Docker Hub, dnf); SG không có ingress. S3 qua gateway endpoint miễn phí.
- **Kết nối TiDB lab** — đánh giá ba phương án:

| Phương án | Ưu | Nhược | Chọn |
|---|---|---|---|
| Dùng subnet/VPC TiDB lab (biến đầu vào) | Không peering, không sửa TiDB, SG tham chiếu SG | Phụ thuộc vòng đời VPC TiDB (destroy Dremio trước) | **Chọn khi cần TiDB** |
| VPC riêng + VPC peering | Tách vòng đời | Phải thêm route vào route table TiDB (tài nguyên của stack khác) và rule CIDR | Không (mặc định) |
| Môi trường độc lập | Đơn giản | Không truy vấn được TiDB | **Mặc định** (S3, sample data) |

- Không hardcode VPC/Subnet/SG/Account ID hay IP: mọi ID là biến, có validation định dạng; precondition kiểm tra SG TiDB cùng VPC với Dremio.
- Không có phụ thuộc vào state TiDB (không `terraform_remote_state`).

## 10. Security design

- Không public UI, không ingress mặc định, cấm `/0` trong `client_ingress_cidrs`, không SSH (không key pair, không port 22).
- SSM Session Manager/port forwarding; IAM node tối thiểu (SSM core + S3 read theo đúng danh sách quyền của tài liệu Dremio); không Glue (không có yêu cầu).
- IMDSv2 bắt buộc, hop limit 1 (đủ nhờ host networking).
- EBS root + data mã hóa; S3 SSE-S3, chặn public, `BucketOwnerEnforced`, chỉ TLS.
- Không secret trong repo/user data/output/log. Admin Dremio tạo trên Web UI; mật khẩu nguồn nhập trong Dremio hoặc qua ARN Secrets Manager.
- IAM vận hành: output `operator_policy_json`, ràng buộc theo tag `DremioLabCluster` và ARN cụ thể.
- Quyền cho Glue nếu cần sau này: `glue:GetDatabase(s)`, `glue:GetTable(s)`, `glue:GetPartition(s)` trên catalog/database/table cụ thể + S3 read cho location — chưa triển khai.

## 11. Dremio sizing và configuration

| Hạng mục | Giá trị | Nguồn / lý do |
|---|---|---|
| Edition / version | Dremio OSS 26.0.5, `dremio/dremio-oss:26.0.5@sha256:b030b5db…588a` | Tag OSS mới nhất trên Docker Hub (2026-12-17); release notes 26.1.x thuộc Enterprise, Docker Hub không có tag 26.1 |
| Runtime trong image | Ubuntu 24.04, Temurin JDK 11.0.28, user `dremio` UID/GID 999, `ENTRYPOINT bin/dremio start-fg` | Đọc từ image config trên registry |
| Instance | r6i.2xlarge (8 vCPU / 64 GiB), tối thiểu 16 GiB, x86_64 | PoC 8 GB thất bại; Dremio khuyến nghị executor 64-128 GB |
| Heap / direct | Tự tính (r6i.2xlarge ≈ 13.8 / 41.3 GiB), hoặc `dremio_memory` | `dremio-env` docs |
| Ports | 9047 UI, 31010 JDBC/ODBC, 32010 Arrow Flight; 45678, 2181 nội bộ | System requirements docs |
| Distributed store | `file:///opt/dremio/data/dist` trên EBS | Lệnh Docker quickstart chính thức |
| Graceful stop | `docker stop -t 120`; systemd `TimeoutStopSec 150`; Automation 300 s | `DREMIO_STOP_TIMEOUT` mặc định 120 s |

## 12. Storage và persistence

Xem [docs/architecture.md §4](docs/architecture.md#4-lưu-trữ-và-persistence). Tóm tắt: mọi dữ liệu Dremio nằm trên volume EBS riêng `/dremio-data` (xfs, mount theo UUID); Dremio từ chối chạy nếu volume chưa mount; bootstrap không bao giờ format volume đã có filesystem; image/script/unit tạo lại được. Stop/start giữ nguyên admin, source, view, reflection. Destroy xóa volume (tùy chọn final snapshot).

## 13. TiDB integration

- Kết nối được hỗ trợ: TiDB lab cùng VPC (`existing_subnet_id` + `tidb_security_group_id`), MySQL source trong Dremio tới `tidb-1:4000`.
- Tương thích: Dremio hỗ trợ MySQL ≥ 5.5.3; TiDB không có trong danh sách chính thức; PoC đã truy vấn thành công bảng TiDB thật. Pushdown, kiểu dữ liệu đặc biệt, TLS và TiProxy chưa kiểm chứng ([docs/requirements.md §3](docs/requirements.md#khả-năng-tương-thích-dremio--tidb)).
- Không start/stop TiDB từ Dremio. Hai lifecycle độc lập (tag, tham số, lịch khác nhau).
- TiDB hệ thống (cross-account, NLB 4000): cần peering và thay đổi phía TiDB — câu hỏi mở.

## 14. Start/Stop/Auto shutdown design

Xem [docs/architecture.md §6](docs/architecture.md#6-lifecycle). Điểm chính: lịch tự tắt được tạo và xác nhận **trước** khi bật EC2; `start` lặp lại không gia hạn; `--duration-minutes` chỉ rút ngắn; stop có timeout + fallback `StopInstances`; lịch giữ đến khi xác nhận `stopped`; `SessionId` chặn lịch cũ tắt phiên mới; khóa nguyên tử trên Parameter Store; health check HTTP 9047 sau start; first-boot guard sau `apply`.

## 15. Cost estimation

Chi tiết và nguồn: [docs/cost-estimation.md](docs/cost-estimation.md).

| Kịch bản (r6i.2xlarge, 130 GB gp3) | Sydney | Tokyo |
|---|---:|---:|
| 4 giờ/ngày × 20 ngày | ≈ $61.6 | ≈ $61.9 |
| 8 giờ/ngày × 20 ngày | ≈ $110.5 | ≈ $111.2 |
| 24/7 | ≈ $457.3 | ≈ $460.2 |
| Stopped, giữ dữ liệu | ≈ $12.6 | ≈ $12.6 |

## 16. Terraform directory structure

```
dremio/
├── README.md  PLAN.md  infra.md  .gitignore
├── docs/            requirements.md, architecture.md, cost-estimation.md, troubleshooting.md
├── terraform/
│   ├── terraform.tf providers.tf variables.tf locals.tf
│   ├── network.tf security.tf iam_nodes.tf s3.tf nodes.tf dremio.tf lifecycle.tf
│   ├── lab_config.tf outputs.tf lab.auto.tfvars.example .terraform.lock.hcl
│   ├── templates/   bootstrap.sh.tftpl, stop-automation.yaml.tftpl
│   ├── examples/    with-tidb-lab, tokyo-standalone, economy-32gb (.tfvars.example)
│   └── tests/       infra, dremio, validation (.tftest.hcl)
├── scripts/
│   ├── lab.py
│   ├── dremiolab/   cli.py common.py lifecycle.py ops.py
│   └── remote/      dremio-lab-run.sh dremio-lab-services.sh
└── tests/           test_lifecycle.py test_ops_cli.py test_remote_scripts.py test_examples.py render_bootstrap.py
```

## 17. Implementation checklist

- [x] Đọc toàn bộ tài liệu (6 file, mọi sheet, PDF + hình, drawio XML)
- [x] Phân tích TiDB lab từ mã nguồn
- [x] Xác minh Dremio: tag, digest, JDK, UID, port, memory, Docker eval-only, S3/MySQL source
- [x] Giá AWS theo region từ dữ liệu giá công khai
- [x] Terraform: mạng (riêng/có sẵn), SG, IAM, EC2, EBS, S3, bootstrap, SSM documents, lifecycle, outputs
- [x] Script node: `dremio-lab-run`, `dremio-lab-services`; CLI Python
- [x] Test Terraform (mock), unit test Python, test bash, ShellCheck, render template
- [x] README, infra.md, docs/
- [ ] Kiểm chứng trên AWS (ngoài phạm vi lần này)

## 18. Testing strategy

| Lớp | Công cụ | Nội dung |
|---|---|---|
| Định dạng/cú pháp | `terraform fmt -check -recursive`, `terraform validate`, `bash -n`, ShellCheck | Mọi file .tf, script và bootstrap đã render |
| Terraform | `terraform test` + `mock_provider` | Mặc định, mạng riêng/có sẵn, SG (không ingress, client, TiDB), IAM, mã hóa EBS/S3, render bootstrap, lifecycle, contract `lab_config`, validation đầu vào, precondition (RAM, kiến trúc, VPC TiDB, timeout) |
| Python | `unittest` + AWS CLI giả lập | Start lập lịch trước EC2, không gia hạn, lỗi giữa chừng giữ lịch, stop idempotent, fallback, khóa, lịch cũ, configure/tunnel/logs, kiểm tra tài khoản |
| Bash | `unittest` + binary giả (docker/systemctl/curl/…) | Tính bộ nhớ, từ chối khi chưa mount, start/health/timeout, stop graceful/kill, idempotent |
| AWS thật (chưa chạy) | Phiên rút ngắn 15 phút | [docs/troubleshooting.md](docs/troubleshooting.md#kiểm-chứng-tự-tắt-bằng-phiên-rút-ngắn) |

## 19. Risks và limitations

| Rủi ro | Ảnh hưởng | Giảm thiểu |
|---|---|---|
| Chưa chạy trên AWS thật | Lỗi chỉ lộ ra khi apply/boot | Hướng dẫn kiểm chứng; logs bootstrap |
| Biến môi trường bộ nhớ trong container OSS chưa kiểm chứng trên AWS | Dremio dùng mặc định thay vì giá trị tính | Kiểm tra log khởi động / `lab.py logs` |
| Dremio OSS 26.0.5 có thể không có các bản sửa 26.1.x (Enterprise) | Lỗi đã biết | Theo dõi Docker Hub; đổi `dremio_image` |
| Docker Hub rate limit / mất mạng | Bootstrap lỗi | Retry; image giữ trên root volume sau lần đầu |
| TiDB không nằm trong danh sách hỗ trợ của Dremio | Một số pushdown/kiểu sai | PoC đã chạy SELECT; kiểm tra SQL mục tiêu |
| Public subnet (không NAT) | Lệch thiết kế "private subnet" | Không ingress; NAT là lựa chọn khi cần |
| Rule trên SG TiDB thuộc state Dremio | Mất khi TiDB thay SG | Apply lại Dremio |
| Admin chưa tạo thì ai có quyền tunnel cũng tạo được | Chiếm quyền admin | Tạo admin ngay; giới hạn quyền `ssm:StartSession` |
| Đổi name/AZ/subnet thay volume | Mất metadata | Snapshot trước, cảnh báo trong docs |
| Single node, không HA, không backup tự động | Mất dữ liệu khi hỏng volume | Snapshot thủ công / final snapshot |

## 20. Assumptions và open questions

Quyết định đã chốt:

- Region mặc định **ap-northeast-1** (Tokyo, theo yêu cầu mới của người dùng), cùng region PoC/HLD; khi kết nối VPC TiDB lab ở Sydney, ghi đè `region = "ap-southeast-2"`.

Assumptions (cần xác nhận):

1. (Đã chốt — xem trên.)
2. Dremio **OSS 26.0.5** (bản OSS mới nhất trên Docker Hub) thay cho version PoC không rõ.
3. **r6i.2xlarge 64 GiB**, data 100 GiB đủ cho SQL kiểm tra (dữ liệu chính nằm ở TiDB/S3).
4. Distributed store trên EBS cục bộ, không dùng S3.
5. Truy cập chỉ qua SSM port forwarding, không public HTTPS như PoC.
6. Khóa AWS-managed thay cho KMS CMK; không CloudWatch/AWS Backup trong lab.

Open questions:

1. Version Dremio PoC và dữ liệu cần giữ lại (export KV store?) có cần chuyển sang lab không?
2. Lab cần kết nối **TiDB thật** (Data Lake, cross-account) hay chỉ TiDB lab?
3. Công cụ BI cho dashboard là gì (cần JDBC/ODBC/Arrow Flight)?
4. Có cần Glue Data Catalog, ghi S3 (CTAS/reflection trên S3) không?
5. Có cần truy cập HTTPS công khai cho khách hàng như PoC (ALB/CloudFront + WAF + ACM)?
6. Yêu cầu xác thực Dremio: user nội bộ của bản OSS có đủ không? (LDAP/SSO, theo hiểu biết hiện tại, thuộc bản Enterprise — chưa kiểm chứng trong lần tra cứu này.)
