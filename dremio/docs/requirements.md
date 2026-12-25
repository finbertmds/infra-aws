# Phân tích tài liệu và truy vết yêu cầu (Dremio lab)

Ngày phân tích: 2026-12-17. Tài liệu nguồn nằm ở `C:\Users\RIKKEI\Documents\projects\35Airbyte_AirFlow` (không chỉnh sửa). Nội dung được trích bằng `openpyxl` (mọi sheet, mọi ô, kể cả công thức), `PyMuPDF` (text từng trang và render trang có hình) và parse XML của file drawio (giải nén từng diagram).

## 1. Tài liệu đã đọc

| File | Nội dung chính | Có nhắc Dremio? |
|---|---|---|
| `Dremio_PoC_実施報告書_20261019.xlsx` (5 sheet: 表紙, 1.目的・範囲, 2.利用機能, 3.成果, 4.制約事項) | Báo cáo PoC Dremio ngày 2026-10-19: mục đích, môi trường, chức năng dùng, kết quả, hạn chế | **Có — nguồn duy nhất về Dremio** |
| `データ分析基盤_基本設計書_ver1.0.pdf` (HLD, 22 trang, 1 hình ở trang 10) | Kiến trúc Airflow + Airbyte + TiDB, yêu cầu phi chức năng, bảo mật, vận hành | Không |
| `データ分析基盤_詳細設計書_version1.0.pdf` (LLD, 20 trang) | Đặt tên, tag, CIDR, Security Group, EC2, IAM, backup, IaC | Không |
| `Airbyte-Airflow-TiDB (3).drawio` (2 diagram: Multiple-VPC, ORG) | Sơ đồ 3 tài khoản/3 VPC, VPC peering, luồng dữ liệu 1-12; sơ đồ AWS Organization | Không |
| `Airbyte_Airflow_TiDB_running_cost.xlsx` (4 sheet) | Ước tính chi phí Airbyte, Airflow, TiDB | Không (không có dòng chi phí Dremio) |
| `レポート.xlsx` (9 sheet) | Inventory môi trường DEV thực tế ngày 2026-06-02: version, VPC, NLB, endpoint, luồng đã test | Không |

Ghi chú: sheet `アカウント＆ログイン` của `レポート.xlsx` có cột mật khẩu; cột này trống trong bản đọc được và tài liệu này không chép lại bất kỳ thông tin đăng nhập nào.

## 2. Yêu cầu về Dremio tìm được

| Hạng mục | Nội dung trong tài liệu | Nguồn |
|---|---|---|
| Mục đích | Môi trường kiểm tra SQL trên dữ liệu TiDB, cho SQL dùng trong dashboard tồn kho/doanh số, trước khi đưa vào hệ thống chính | PoC `1.目的・範囲` D8, B3 |
| Phân vai | Rikkeisoft dựng/vận hành server Dremio; khách hàng cấu hình Dremio, viết và chạy SQL | PoC `1.目的・範囲` D9, D10 |
| Edition | Bản miễn phí (無償版 = Community/OSS) | PoC `1.目的・範囲` D14 |
| Version | **Không ghi** | — |
| Deployment | Docker, 1 EC2 | PoC `1.目的・範囲` D14 |
| Node / Coordinator / Executor | 1 node, không tách vai trò (single node Docker = coordinator + executor + ZooKeeper nhúng) | PoC D14 (suy ra) |
| CPU / RAM / Disk | 8 GB RAM / 80 GB disk; CPU, IOPS không ghi | PoC `1.目的・範囲` D14 |
| JVM heap / direct | Không ghi | — |
| Region | ap-northeast-1 | PoC `1.目的・範囲` D14 |
| Data source | Bảng TiDB (môi trường STG), file trên S3 bucket `stg-s3-dremio` | PoC `1.目的・範囲` D15 |
| Destination | Không có; S3 chỉ đọc ("DremioからS3へのアップロードは不可(参照のみ)") | PoC `2.利用機能` D10 |
| Truy cập | `poc-dremio.summitgco.com`, HTTPS qua nginx | PoC `1.目的・範囲` D16 |
| Chức năng dùng | SQL editor/Jobs, kết nối TiDB (ví dụ `TR_JOURNAL_POS`), đọc file S3, preview và export kết quả | PoC `2.利用機能` D8-D11 |
| Kết quả | Dựng môi trường và kết nối TiDB + S3; khách hàng kiểm SQL Item/SKU (2026/01), tồn kho (2026/03); tải kết quả TR_JOURNAL_POS tháng 10/2025 (2026/04); cập nhật nginx v1.30.4 có backup EC2 trước (2026/09/10) | PoC `3.成果` D8-E13 |
| Hạn chế | 8 GB nhỏ, Dremio khuyến nghị 64-128 GB/executor; ổn định khoảng 300.000 dòng, đã dừng ở test ~750.000 dòng; SQL nặng làm CPU tăng và dừng, phải restart; đã cấu hình tự khởi động khi reboot | PoC `4.制約事項` D8-D11 |
| Metadata / distributed storage / reflection / cache | Không ghi | — |
| Xác thực / phân quyền Dremio | Không ghi | — |
| Benchmark định lượng | Không có ngoài số dòng ở trên | — |

## 3. Quan hệ của Dremio với các thành phần khác

| Thành phần | Quan hệ thực tế theo tài liệu | Hướng / giao thức / port | Kết luận cho lab |
|---|---|---|---|
| TiDB | Nguồn dữ liệu chính (bảng STG). Hệ thống thật: TiDB v8.5.6, SQL qua NLB TCP 4000 → TiProxy 6000, VPC 10.30.0.0/16 ở tài khoản Data Lake | Dremio → TiDB, MySQL protocol, TCP 4000 | Kết nối TiDB lab cùng VPC qua rule SG tùy chọn. TiDB thật cần peering cross-account: ngoài phạm vi |
| Amazon S3 | Nguồn file, chỉ đọc (`stg-s3-dremio`) | Dremio → S3 HTTPS 443 (gateway endpoint trong VPC riêng) | IAM read-only + bucket lab tùy chọn |
| Airbyte | Không có liên hệ trực tiếp với Dremio. Airbyte ghi vào TiDB/S3, nên Dremio có thể đọc dữ liệu do Airbyte nạp (bảng `*_raw` dạng JSON, `レポート` `6.テスト済みフロー` E10, E12) | Gián tiếp qua TiDB/S3 | Không tích hợp; ghi chú dữ liệu raw JSON cần xử lý trước khi truy vấn |
| Airflow | Không có liên hệ với Dremio | — | Không tích hợp |
| AWS Glue Data Catalog | Không được nhắc | — | Không cấp quyền Glue (câu hỏi mở) |
| BI tools | Chỉ có "在庫・売上ダッシュボード" (không nêu công cụ). PoC dùng Web UI | JDBC 31010 / Arrow Flight 32010 nếu cần | Mặc định chỉ Web UI qua SSM; port client mở tùy chọn cho CIDR/SG riêng |
| nginx / DNS | PoC công khai qua nginx HTTPS + domain | Internet → nginx 443 → Dremio 9047 | **Không làm**: yêu cầu nhiệm vụ cấm public UI; thay bằng SSM port forwarding |

### Khả năng tương thích Dremio ↔ TiDB

- Dremio có connector MySQL, hỗ trợ "MySQL versions that are 5.5.3 or higher" (docs.dremio.com, trang MySQL source, đọc 2026-12-17). Tài liệu Dremio **không** liệt kê TiDB.
- TiDB tương thích giao thức MySQL và báo version dạng `8.0.11-TiDB-v8.5.x`, nên qua được kiểm tra version tối thiểu. PingCAP khuyến nghị MySQL Connector/J 8.0 cho Java; driver mà Dremio đóng gói không được tài liệu hóa.
- **Bằng chứng thực tế**: PoC đã truy vấn trực tiếp bảng TiDB `TR_JOURNAL_POS` và tải kết quả (PoC `2.利用機能` D9, `3.成果` D11). Như vậy kết nối cơ bản và SELECT có lọc điều kiện đã chạy được.
- **Chưa kiểm chứng**: mức pushdown của hàm/biểu thức đặc thù, kiểu dữ liệu đặc biệt (JSON, BIT, ENUM), khả năng xử lý kết quả lớn (PoC dừng ở ~750k dòng nhưng nguyên nhân là bộ nhớ 8 GB), TLS (`useSSL`), TiProxy port 6000. Không mặc định "MySQL-compatible" nghĩa là mọi chức năng connector đều đúng.

## 4. Bảng truy vết yêu cầu

Loại: **C** = Confirmed requirement, **A** = Assumption, **R** = Recommendation, **Q** = Open question, **X** = Conflict.

| ID | Requirement | Loại | Source file | Page/Sheet/Cell | Terraform implementation | Status |
|---|---|---|---|---|---|---|
| R-01 | Môi trường chạy/kiểm tra SQL trên dữ liệu TiDB | C | PoC xlsx | `1.目的・範囲` D8 | Toàn bộ stack; TiDB SG rule `security.tf` | Done |
| R-02 | Dremio bản miễn phí (Community/OSS) | C | PoC xlsx | `1.目的・範囲` D14 | `var.dremio_image` = `dremio/dremio-oss` | Done |
| R-03 | Chạy bằng Docker trên 1 EC2 | C | PoC xlsx | `1.目的・範囲` D14 | `nodes.tf`, `templates/bootstrap.sh.tftpl` (Docker + systemd) | Done |
| R-04 | Version Dremio | Q→A | — | — | Ghim 26.0.5 bằng digest (tag OSS mới nhất trên Docker Hub, 2026-12-17) | Assumption |
| R-05 | 8 GB RAM / 80 GB disk (cấu hình PoC) | C / X | PoC xlsx | `1.目的・範囲` D14 vs `4.制約事項` D8-D10 | Không sao chép 8 GB: mặc định `r6i.2xlarge` 64 GiB; precondition ≥16 GiB; root 30 + data 100 GiB | Conflict resolved |
| R-06 | Region ap-northeast-1 | C / X | PoC xlsx; HLD | `1.目的・範囲` D14; HLD p.9 §4.1, p.22 §12.1 | `var.region` mặc định ap-northeast-1 (Tokyo); ví dụ `examples/tokyo-standalone.tfvars.example` | Đã đổi mặc định sang Tokyo theo yêu cầu người dùng |
| R-07 | Nguồn: bảng TiDB và file S3 | C | PoC xlsx | `1.目的・範囲` D15 | `tidb_security_group_id` (rule 4000), IAM S3 read, bucket lab, `s3_read_bucket_names` | Done (TiDB lab); TiDB thật: Q |
| R-08 | Truy cập HTTPS qua nginx + domain công khai | C / X | PoC xlsx | `1.目的・範囲` D16 | Không triển khai; thay bằng SSM port forwarding (`lab.py tunnel`) theo ràng buộc bảo mật của nhiệm vụ | Deviation (cố ý) |
| R-09 | SQL editor/Jobs, preview, export | C | PoC xlsx | `2.利用機能` D8, D11 | Chức năng có sẵn của Dremio OSS | Done (không cần Terraform) |
| R-10 | S3 chỉ đọc | C | PoC xlsx | `2.利用機能` D10 | `lab_bucket_allow_write = false` mặc định; IAM chỉ Get/List | Done |
| R-11 | Tự khởi động dịch vụ khi reboot | C | PoC xlsx | `4.制約事項` D11 | `systemctl enable dremio.service`; `Restart=on-failure` | Done |
| R-12 | Giới hạn ~300k dòng ổn định, dừng ở ~750k | C (quan sát) | PoC xlsx | `4.制約事項` D9 | Giảm rủi ro bằng RAM 64 GiB, direct memory tự tính | Chưa kiểm chứng |
| R-13 | SQL nặng làm CPU cao, dừng, phải restart | C (quan sát) | PoC xlsx | `4.制約事項` D10 | 8 vCPU; `Restart=on-failure`; `lab.py health/logs` | Mitigated |
| R-14 | Backup EC2 trước khi bảo trì | C | PoC xlsx | `3.成果` D13 | `data_volume_final_snapshot`; quy trình snapshot trong `docs/troubleshooting.md` | Partial |
| R-15 | Khách hàng tự cấu hình Dremio (source, user) | C | PoC xlsx | `1.目的・範囲` D10 | Terraform không quản lý nội dung Dremio; admin tạo qua Web UI | Done |
| R-16 | Tag Project / SubSystem / Environment / ManagedBy | C | LLD | p.4 §2.2 | `local.common_tags` (+ `DremioLabCluster`) | Done (giá trị theo lab) |
| R-17 | Đặt tên `{system}-{env}-{service}-{az}-{seq}` | C / X | LLD | p.3 §1.3, p.4 §2.1 | Theo quy ước TiDB lab: `<name>-<resource>` (`dremio-lab-dremio-1`) | Conflict — theo repo lab |
| R-18 | EBS mã hóa bằng KMS CMK | C | HLD | p.18 §9.4 | EBS/S3 mã hóa bằng khóa AWS-managed (không tạo CMK, tiết kiệm $1/tháng/khóa) | Partial (R) |
| R-19 | IMDSv2 bắt buộc, AMI Amazon Linux 2023 | C | LLD | p.11 §6.1 | `metadata_options.http_tokens = required`, AMI AL2023 từ SSM | Done |
| R-20 | Ứng dụng đặt trong private subnet, quản trị qua Session Manager | C | HLD | p.7 §2.2, p.21 §11.4 | Public subnet + public IPv4 chỉ để đi ra (giống TiDB lab, không NAT), **không có ingress**; SSM | Partial (đánh đổi chi phí NAT) |
| R-21 | Không dùng NAT Gateway ở tài khoản TiDB | C | HLD | p.18 §9.2 | Không có NAT; S3 gateway endpoint miễn phí | Done |
| R-22 | Mọi kết nối TLS ≥ 1.2 | C | HLD | p.8 §3.2 | SSM tunnel mã hóa; UI 9047 HTTP bên trong tunnel; TLS tới TiDB tùy cấu hình source | Partial |
| R-23 | Giao diện quản trị: giới hạn IP + MFA | C | HLD | p.8 §3.2 | Không mở IP nào; truy cập qua IAM/SSM (MFA áp dụng ở IAM, xem `iam-mfa/` của repo) | Partial |
| R-24 | Giám sát CloudWatch, cảnh báo | C | HLD; LLD | HLD p.9, p.21 §11; LLD p.18 | Không tạo (lab); log ở journald, `lab.py logs` | Not done (R) |
| R-25 | RPO 24h, EBS AWS Backup hằng ngày 30 ngày | C | HLD; LLD | HLD p.9; LLD p.19 §11.1 | Không tạo AWS Backup (lab); snapshot thủ công / final snapshot | Not done (R) |
| R-26 | Terraform ≥ 1.7, state S3 + DynamoDB | C | LLD | p.20 §12.1 | Terraform ≥ 1.14 (theo TiDB lab), state local riêng; hướng dẫn backend S3 | Partial |
| R-27 | Credential quản lý bằng Secrets Manager | C | LLD | p.20 §12.3 | Terraform không xử lý secret nào; Dremio MySQL source hỗ trợ ARN Secrets Manager (khuyến nghị) | R |
| R-28 | TiDB thật qua NLB TCP 4000 → TiProxy, VPC 10.30.0.0/16, tài khoản khác | C | レポート.xlsx; LLD | `2. TiDB` C9-C10; `5. ネットワーク＆ピアリング` C19; LLD p.8 | Không kết nối (cross-account peering); `client_ingress_*`, `tidb_sql_port` để mở rộng | Q |
| R-29 | CIDR 10.10/10.20/10.30 không trùng | C | LLD; レポート | LLD p.6 §4.1; `1. 概要` C19 | VPC Dremio mặc định 10.43.0.0/16 (TiDB lab 10.42.0.0/16) | Done |
| R-30 | Tích hợp Glue Data Catalog | Q | — | Không có trong tài liệu | Không cấp quyền Glue | Q |
| R-31 | Tích hợp Airbyte / Airflow | — | HLD; drawio | HLD p.16 §8.1; drawio `Multiple-VPC` | Không có quan hệ với Dremio | N/A |
| R-32 | Công cụ BI | Q | PoC xlsx | `1.目的・範囲` D8 (chỉ "dashboard") | Port JDBC/Flight mở tùy chọn | Q |
| R-33 | Tự tắt sau 4 giờ, start/stop một lệnh | C (yêu cầu nhiệm vụ) | Đề bài; TiDB lab | `tidb/PLAN.md` | `lifecycle.tf`, `scripts/lab.py` | Done |
| R-34 | Distributed storage, reflection, cache | Q→A | — | — | `paths.dist=file:///opt/dremio/data/dist` trên EBS (theo Docker quickstart chính thức) | Assumption |
| R-35 | Chi phí Dremio | — | running_cost.xlsx | Không có sheet Dremio | `docs/cost-estimation.md` | Done |

## 5. Mâu thuẫn và lựa chọn

| # | Mâu thuẫn | Lựa chọn | Lý do |
|---|---|---|---|
| X-1 | PoC/HLD ở ap-northeast-1 ↔ TiDB lab ở ap-southeast-2 | Mặc định ap-northeast-1 theo yêu cầu mới của người dùng | Cùng region PoC/HLD. Kết nối VPC TiDB lab (mục tiêu 4) cần cùng region; ghi đè `region = "ap-southeast-2"` nếu TiDB lab vẫn ở Sydney |
| X-2 | PoC 8 GB ↔ hạn chế 8 GB và khuyến nghị 64-128 GB | 64 GiB mặc định, ≥16 GiB bắt buộc | Hạn chế của chính PoC là do bộ nhớ |
| X-3 | Truy cập public qua nginx ↔ ràng buộc nhiệm vụ "không public UI" | SSM port forwarding | Ràng buộc nhiệm vụ được ưu tiên; nginx/ALB có thể bổ sung sau |
| X-4 | Quy tắc đặt tên LLD ↔ quy ước repo lab | Quy ước repo lab | Tái sử dụng convention TiDB (ưu tiên 2); tag vẫn theo LLD |
| X-5 | Private subnet + KMS CMK (thiết kế hệ thống) ↔ chi phí lab | Public subnet chỉ egress, khóa AWS-managed | Tránh NAT Gateway (~$0.06/giờ) và CMK; không mở ingress |
| X-6 | HLD/LLD ghi TiDB v7.5 LTS ↔ báo cáo DEV v8.5.6 ↔ TiDB lab v8.5.0 | Dùng thông tin thực tế (v8.5.x) | Báo cáo DEV trích từ môi trường chạy thật |
