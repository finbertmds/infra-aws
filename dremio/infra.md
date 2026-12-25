# Hạ tầng Dremio lab trên AWS

Sơ đồ và mô tả hạ tầng của stack `dremio/`: **1 EC2 chạy Dremio OSS bằng Docker**, ổ dữ liệu EBS riêng, truy cập qua SSM, tự tắt sau 4 giờ. Region mặc định `ap-northeast-1` (Tokyo), có thể đổi; khi dùng VPC TiDB lab, phải đặt region trùng stack TiDB. Tài liệu mô tả thiết kế; **chưa có tài nguyên nào được triển khai trên AWS**. Chi tiết kỹ thuật: [docs/architecture.md](docs/architecture.md).

## Sơ đồ hạ tầng

```mermaid
flowchart TB
    USER["Máy của bạn<br/>python3 scripts/lab.py start / stop / status / tunnel<br/>Trình duyệt http://localhost:9047"]

    subgraph AWS["AWS — ap-northeast-1 (mặc định)"]
        SSM["Systems Manager<br/>Session Manager · Run Command · port forwarding"]
        PARAM["Parameter Store<br/>/dremio-lab/name/session · lock"]
        TIMER["EventBridge Scheduler<br/>lịch một lần mỗi phiên (4 giờ)"]
        AUTO["SSM Automation<br/>dremio-lab-stop"]
        CONF["SSM Command document<br/>dremio-lab-configure"]
        EC2API["EC2 API<br/>StartInstances / StopInstances"]
        S3["S3 bucket lab<br/>private · SSE · chỉ TLS"]

        subgraph VPC["VPC riêng 10.43.0.0/16 (hoặc VPC TiDB lab)"]
            IGW["Internet Gateway<br/>(chỉ đi ra)"]
            S3EP["S3 gateway endpoint"]

            subgraph AZ["Public subnet 10.43.1.0/24 — một AZ — SG không có ingress"]
                NODE["EC2 dremio-1 · r6i.2xlarge 8 vCPU / 64 GiB · AL2023<br/>systemd dremio.service → Docker host network<br/>dremio/dremio-oss:26.0.5@sha256 (ghim)<br/>9047 UI · 31010 JDBC · 32010 Flight"]
                ROOT[("Root gp3 30 GiB mã hóa<br/>OS · Docker · image")]
                DATA[("Data gp3 100 GiB mã hóa (aws_ebs_volume)<br/>/dremio-data: KV store · dist · spill · log")]
            end

            TIDB["TiDB lab tidb-1 :4000<br/>(tùy chọn, khi Dremio dùng subnet TiDB lab)"]
        end
    end

    USER -->|"Tunnel 9047 / 31010 / 32010"| SSM
    SSM --> NODE
    USER -->|"start: tạo lịch trước khi bật EC2"| TIMER
    USER -->|"phiên · khóa"| PARAM
    USER -->|"bật / tắt"| EC2API
    USER -->|"configure"| CONF
    CONF --> NODE
    TIMER -->|"hết phiên"| AUTO
    AUTO -->|"1. dremio-lab-services stop (timeout)"| NODE
    AUTO -->|"2. StopInstances (luôn chạy)"| EC2API
    EC2API --> NODE
    NODE --- ROOT
    NODE --- DATA
    NODE -->|"MySQL protocol 4000 · SG→SG"| TIDB
    NODE -->|"instance role (IMDSv2)"| S3EP
    S3EP --> S3
    NODE -->|"Docker Hub · dnf · SSM"| IGW
```

Mũi tên tới Internet Gateway là traffic đi ra. Không có rule inbound nào từ Internet; Web UI chỉ mở qua SSM tunnel trên `localhost` của máy bạn.

## Cấu hình mặc định

| Thành phần | Giá trị |
|---|---|
| EC2 | 1 × r6i.2xlarge (8 vCPU / 64 GiB), Amazon Linux 2023 x86_64, IMDSv2, không key pair |
| Dremio | OSS 26.0.5 Docker image ghim digest; heap/direct tự tính từ RAM (≈ 13.8 / 41.3 GiB) |
| Ổ đĩa | Root gp3 30 GiB + data gp3 100 GiB (3000 IOPS, 125 MiB/s), đều mã hóa |
| Mạng | VPC `10.43.0.0/16`, public subnet `10.43.1.0/24`, IGW, S3 gateway endpoint, không NAT |
| Truy cập | SSM Session Manager và port forwarding; SG không ingress |
| S3 | Bucket lab chỉ đọc; thêm bucket có sẵn bằng `s3_read_bucket_names` |
| Tự tắt | 240 phút từ lúc `start`, EventBridge Scheduler → SSM Automation |
| Chi phí | ≈ $62/tháng (4 giờ × 20 ngày, Tokyo); ≈ $12.6/tháng khi stopped |

## Luồng mạng

| Luồng | Đường đi | Port |
|---|---|---|
| Web UI / JDBC / Flight | Laptop → SSM → EC2 | 9047 / 31010 / 32010 |
| Quản trị | Laptop → SSM Run Command / Session Manager | — |
| Tải phần mềm | EC2 → IGW → Docker Hub, dnf, SSM endpoints | 443 |
| Đọc S3 | EC2 → S3 gateway endpoint (VPC riêng) | 443 |
| Truy vấn TiDB lab | EC2 → `tidb-1` private IP | 4000 |
| Client trong mạng riêng (tùy chọn) | CIDR/SG chỉ định → EC2 | 9047, 31010, 32010 |

## Phụ thuộc tài nguyên

1. VPC/subnet (tạo mới hoặc dữ liệu từ `existing_subnet_id`) → Security Group → EC2.
2. Role/instance profile (+ policy S3 dựa trên tên bucket) → EC2.
3. EC2 boot (user data) → `aws_volume_attachment` gắn `aws_ebs_volume.data` → bootstrap mount và khởi động Dremio.
4. EC2 → SSM document stop (chứa instance ID) ← role automation; role scheduler cho phép chạy document đó.
5. Rule trên SG TiDB (tùy chọn) phụ thuộc SG Dremio và kiểm tra cùng VPC.
6. Output `lab_config` → `scripts/lab.py`.

Stack không đọc state TiDB và không sửa code TiDB. Khi Dremio nằm trong subnet TiDB lab, phải destroy Dremio trước TiDB.

## Bảo mật

- Không ingress mặc định; không SSH; `/0` bị từ chối cho client CIDR.
- IAM node: SSM core + S3 read (đúng danh sách quyền của tài liệu Dremio); không Glue/KMS/Secrets Manager.
- Role automation chỉ stop instance có tag `DremioLabCluster`, chỉ gửi lệnh tới instance Dremio.
- Không secret trong Terraform: admin Dremio tạo trên Web UI, mật khẩu nguồn nhập trong Dremio.
- EBS và S3 mã hóa; S3 chặn public, chỉ TLS.

## Lưu trữ

| Đường dẫn trên host | Trong container | Nội dung |
|---|---|---|
| `/dremio-data/dremio` | `/opt/dremio/data` | KV store (`db`), ZooKeeper (`zk`), distributed store (`dist`), spill |
| `/dremio-data/log` | `/var/log/dremio` | Log Dremio |
| `/etc/dremio-lab/dremio.env` | — | Image, mount, bộ nhớ, timeout (do Terraform sinh) |

Volume data là tài nguyên riêng, giữ qua stop/start và qua việc thay instance. Bootstrap chỉ format khi đĩa chưa có filesystem; Dremio không chạy nếu `/dremio-data` chưa mount.

## Vòng đời

| Thao tác | Luồng xử lý |
|---|---|
| `terraform apply` | Tạo tài nguyên, EC2 chạy ngay, bootstrap cài Docker + Dremio, **first-boot guard** tắt máy sau 240 phút nếu chưa có phiên |
| `start` | Đặt lịch tự tắt → bật EC2 → chờ SSM → start Dremio → chờ Web UI |
| Hết 4 giờ | Scheduler → Automation: dừng Dremio có timeout → StopInstances |
| `stop` | Cùng Automation → chờ `stopped` → hủy lịch |
| `configure` | Chạy lại bootstrap qua SSM sau khi đổi biến Terraform |
| `terraform destroy` | Xóa mọi tài nguyên, kể cả volume data (tùy chọn final snapshot) |

## Kiểm chứng khi triển khai

- Phiên rút ngắn `start --duration-minutes 15`, xác nhận instance tự `stopped`.
- Tạo view/space, stop, start lại, đăng nhập bằng admin cũ và thấy dữ liệu.
- `stop` lặp lại, `stop` trùng lúc lịch tự tắt chạy.
- Truy vấn TiDB lab và một file trong bucket lab.
