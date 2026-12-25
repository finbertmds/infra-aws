Đang đọc tài liệu: đã xong báo cáo PoC Dremio (Docker, 1 EC2 8GB/80GB, ap-northeast-1, nguồn TiDB + S3). Tiếp theo là các file Excel còn lại, PDF và drawio.

Đã đọc xong 2 PDF (không có chữ "Dremio"). Giờ xem sơ đồ trong PDF trang 10 và file drawio.

Đang phân tích Terraform TiDB (đã đọc network/security/IAM/lifecycle/SSM Automation); tiếp theo là Python lifecycle script và tests.

Đang tra cứu tài liệu chính thức của Dremio (version, Docker, port, memory) và giá AWS.

Báo cáo giá từ Vantage cho Sydney và Tokyo giống hệt nhau, nên có thể chưa đúng theo region. Tôi sẽ lấy giá trực tiếp từ dữ liệu giá công khai của AWS.

Đã xác minh image `dremio/dremio-oss:26.0.5` (Ubuntu 24.04, Temurin JDK 11, user `dremio`). Đang kiểm tra UID để mount volume dữ liệu đúng quyền.

Đã đủ thông tin (giá AWS lấy trực tiếp từ dữ liệu giá công khai của AWS; image Dremio 26.0.5 đã pin digest). Bắt đầu viết Terraform cho `dremio/`.

Viết các script chạy trên node (wrapper `docker run`, script start/stop/health) và template bootstrap.

Now I'll adapt the copied lifecycle files for Dremio (single node, systemd stop).

Now adjust the copied stop-automation template for Dremio.

Bây giờ init và validate để bắt lỗi sớm.

Terraform đã validate được. Tiếp theo là CLI Python, dựa trên `tidblab`.

Đã xong CLI Python (start/stop/status/configure/tunnel/logs). Giờ viết test: Terraform test với mock provider và unit test Python.

`subprocess.run(["bash", ...])` resolves to WSL's `bash.exe` in System32 on Windows. Use the resolved Git Bash path.

The `status` test hangs on `df` under Git Bash. Bound `df` with a timeout in the script, which is also safer on a real node.

Now a test for the ops commands and CLI, reusing the fake AWS from the lifecycle tests.

Python: 83 test pass. Giờ viết Terraform tests với mock provider; trước tiên kiểm tra schema attribute của data source.

Terraform test: 30/30 pass. Giờ render template bootstrap và chạy `bash -n` + ShellCheck.

The safety check misread that compound command; it deleted nothing. I'll split it into plain steps.

Scripts sạch với `bash -n` và ShellCheck 0.12.0. Tiếp theo: file tfvars mẫu, `.gitignore`, rồi tài liệu.

Code xong. Chuyển sang viết tài liệu: PLAN.md, requirements, architecture, cost, troubleshooting, README, infra.md.

Giờ viết PLAN.md với đủ 20 mục.

Ba điểm cần sửa đã được ghi nhận: `systemctl stop` có thể để unit ở trạng thái failed, SSM document `configure` cần gói base64 để chạy bằng bash, và thông báo của `start` lúc bootstrap lần đầu cần rõ hơn. Tôi sẽ xử lý chúng ngay sau đây.

Toàn bộ test pass. Kiểm tra lần cuối rằng project TiDB không bị thay đổi.

Tôi đã tạo xong project `dremio/` (Terraform, script vận hành, test và tài liệu tiếng Việt) và mọi kiểm tra cục bộ đều pass. Chưa có gì được triển khai lên AWS, chưa chạy `plan` với AWS thật. Code TiDB không bị sửa (`git status` chỉ có `dremio/`), và tôi chưa commit.

## 1. Yêu cầu tìm được từ tài liệu
Chỉ báo cáo PoC nói về Dremio; HLD, LLD, drawio, file chi phí và `レポート.xlsx` không nhắc tới Dremio.
- **Mục đích:** để khách hàng kiểm tra SQL cho dashboard tồn kho/doanh số trên dữ liệu TiDB.
- **Môi trường PoC:** Dremio bản miễn phí, chạy Docker trên 1 EC2 (8 GB RAM / 80 GB disk) ở ap-northeast-1.
- **Nguồn dữ liệu:** bảng TiDB (môi trường STG) và file trên S3 bucket `stg-s3-dremio`, S3 chỉ đọc.
- **Hạn chế PoC:** ổn định khoảng 300 nghìn dòng, dừng ở khoảng 750 nghìn dòng, SQL nặng làm dịch vụ dừng. Dremio khuyến nghị 64–128 GB cho mỗi executor.
- **Tài liệu không ghi:** version Dremio, CPU, heap, reflection, xác thực, công cụ BI, Glue.
- **Airbyte/Airflow:** không có quan hệ trực tiếp với Dremio.
- **Dremio ↔ TiDB:** connector MySQL của Dremio hỗ trợ MySQL ≥ 5.5.3 nhưng không liệt kê TiDB. PoC đã truy vấn thành công bảng `TR_JOURNAL_POS`. Pushdown, kiểu dữ liệu đặc biệt và TLS chưa được kiểm chứng.
- Bảng truy vết 35 yêu cầu và 6 điểm mâu thuẫn có trong `docs/requirements.md`.

## 2. Kiến trúc đã chọn
Một EC2 duy nhất, giống mô hình PoC nhưng đủ bộ nhớ:
- **Máy và image:** r6i.2xlarge (64 GiB), Amazon Linux 2023. Image `dremio/dremio-oss:26.0.5` được ghim bằng digest, thay cho checksum. Đây là bản OSS mới nhất trên Docker Hub; các bản 26.1.x chỉ có ở Enterprise.
- **Dữ liệu:** ổ EBS riêng mount ở `/dremio-data`, giữ lại qua stop/start và qua việc thay instance.
- **Truy cập:** Security Group không có ingress, vào Web UI qua SSM port forwarding.
- **Lý do không làm nhiều node hay EKS:** vấn đề của PoC là thiếu bộ nhớ chứ không phải thiếu node, và một node rẻ, dễ start/stop nhất.
- **Kết nối TiDB lab:** nhập ID subnet và Security Group của TiDB lab qua biến. Stack Dremio chỉ thêm một rule TCP 4000, không đọc state TiDB.

## 3. Phần tái sử dụng từ TiDB
- Cấu trúc thư mục, version provider, `allowed_account_ids`, cách validate biến.
- Cách dò và mount đĩa (chỉ format khi đĩa chưa có filesystem).
- Toàn bộ cơ chế phiên: lịch EventBridge Scheduler tạo trước khi bật EC2, SSM Automation tự tắt có timeout và fallback, khóa và trạng thái phiên trên Parameter Store, `lab.py` với `start/stop/status`.
- Phong cách test mock provider và AWS giả lập.

Phần mới:
- Docker + systemd chạy Dremio.
- Bộ nhớ JVM tự tính từ RAM mỗi lần start.
- Lệnh `configure`, `tunnel`, `logs`, `health`.
- Tự tắt máy sau 240 phút ở lần boot đầu nếu chưa có phiên, để tránh tốn tiền sau `terraform apply`.

## 4. File đã tạo (46 file trong `dremio/`)
- **Tài liệu:** `README.md`, `PLAN.md` (đủ 20 mục), `infra.md`, `docs/` (requirements, architecture, cost-estimation, troubleshooting).
- **Terraform:** 14 file `.tf` trong `terraform/`, 2 template, 3 file tfvars mẫu cộng `lab.auto.tfvars.example`, 3 file test.
- **Script:** `scripts/lab.py`, package `scripts/dremiolab/`, 2 script chạy trên node trong `scripts/remote/`.
- **Test Python:** 4 file test và script render bootstrap trong `tests/`.

## 5. Chi phí dự kiến
Giá ngày 17/12/2026, lấy trực tiếp từ dữ liệu giá công khai của AWS:

| Kịch bản | Sydney | Tokyo |
|---|---:|---:|
| 4 giờ/ngày × 20 ngày | ≈ $61.6/tháng | ≈ $61.9/tháng |
| 8 giờ/ngày × 20 ngày | ≈ $110.5/tháng | ≈ $111.2/tháng |
| Chạy 24/7 | ≈ $457/tháng | ≈ $460/tháng |
| EC2 stopped (chỉ trả EBS + S3) | ≈ $12.6/tháng | ≈ $12.6/tháng |

Không có NAT Gateway hay Load Balancer.

## 6. Kết quả test đã chạy
- `terraform fmt -check`, `init -backend=false`, `validate`: pass.
- `terraform test` với mock provider: **30/30 pass**.
- Unit test Python: **87/87 pass**, gồm lifecycle, ops/CLI, script bash chạy với binary giả, và kiểm tra lệnh trong README khớp với code.
- `bash -n` và ShellCheck 0.12.0 trên script và bootstrap đã render: sạch.

ShellCheck được cài qua gói pip `shellcheck-py` vào thư mục Python của user.

## 7. Phần chưa kiểm chứng trên AWS thật
- Bootstrap trên AL2023 (cài Docker, kéo image, mount đĩa).
- Dremio có nhận các biến môi trường bộ nhớ trong container OSS hay không.
- Lịch tự tắt và SSM document chạy thật.
- Kết nối TiDB lab và S3 từ Dremio.

## 8. Assumption cần anh/chị xác nhận
1. **Region:** mặc định ap-northeast-1 (Tokyo) theo yêu cầu người dùng, cùng region PoC. Khi dùng VPC TiDB lab ở Sydney, ghi đè `region = "ap-southeast-2"`.
2. **Version Dremio:** OSS 26.0.5.
3. **Cấu hình máy:** 64 GiB RAM, ổ data 100 GiB.
4. **Truy cập:** chỉ qua SSM, không public HTTPS như nginx của PoC.
5. **Mã hóa và vận hành:** dùng khóa AWS-managed, không KMS CMK, CloudWatch hay AWS Backup.
6. **Phạm vi TiDB:** chỉ kết nối TiDB lab. TiDB thật ở tài khoản khác cần VPC peering, chưa làm.
7. **Glue và ghi S3:** chưa cần.

## 9. Các bước tiếp theo để deploy
```powershell
cd C:\Users\RIKKEI\Documents\test\infra-aws\dremio
```
1. Copy `terraform/lab.auto.tfvars.example` thành `terraform/lab.auto.tfvars` và điền `account_id`.
2. Chạy `terraform -chdir=terraform init`, rồi `plan` và `apply`.
3. Chạy ngay `python scripts/lab.py start`, rồi `python scripts/lab.py tunnel` và tạo tài khoản admin trên Web UI.
4. Kiểm chứng tự tắt bằng `start --duration-minutes 15` (theo README).
5. Thêm một dòng `dremio/` vào `README.md` ở gốc repo (tôi không sửa vì nằm ngoài thư mục `dremio`).

Nguồn: [Dremio Docker](https://docs.dremio.com/current/get-started/docker/), [System requirements](https://docs.dremio.com/current/deploy-dremio/other-options/standalone/system-requirements), [MySQL source](https://docs.dremio.com/current/data-sources/databases/mysql), [S3 source](https://docs.dremio.com/current/data-sources/object/s3/), [Docker Hub tags](https://hub.docker.com/r/dremio/dremio-oss/tags), [Diễn đàn Dremio về tag Docker](https://community.dremio.com/t/dremio-oss-docker-versions-update/13346), [AWS VPC pricing](https://aws.amazon.com/vpc/pricing/), [AWS Systems Manager pricing](https://aws.amazon.com/systems-manager/pricing/), [EventBridge pricing](https://aws.amazon.com/eventbridge/pricing/), [Ghi chú tương thích TiDB](https://docs.pingcap.com/tidb/dev/dev-guide-third-party-tools-compatibility).