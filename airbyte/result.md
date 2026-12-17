Đây là phần tiếp nối công việc trước (đã đọc tài liệu, đã phân tích TiDB, đã có Dremio), nên tôi làm tiếp ở đây. Trước hết tôi tra cứu tài liệu chính thức của Airbyte/abctl, Airflow 3.x và provider Airbyte, song song kiểm tra Docker local.

Đã có thông tin chính; tôi đang xác minh thêm các phiên bản Airflow, chart Airbyte, release abctl và mã nguồn provider từ nguồn gốc.

Đang xác minh chart Airbyte 2.1.1 (đã khớp digest), tiếp theo là release abctl, registry connector và source provider Airbyte.

Đã xác minh xong các phiên bản Airflow, provider, chart và abctl. Tiếp theo tôi lấy giá EC2 cho các kích thước ứng viên.

Quyết định version đã đủ cơ sở. Tôi khởi chạy cài Airflow 3.2.2 vào một venv cô lập (chạy nền) để thử import DAG thật trên Windows, trong lúc viết code.

Không có Python 3.12/3.13 hợp lệ và Docker, còn Airflow không chạy trực tiếp trên Windows, nên DAG sẽ chỉ được kiểm thử bằng stub và unit test, phần import thật sẽ ghi là chưa kiểm chứng. Tôi đang bắt đầu dựng stack Airbyte từ khung của Dremio.

Giờ viết các file Terraform riêng của Airbyte.

Viết script dịch vụ trên node Airbyte (abctl/kind) và template bootstrap.

Stack Airbyte đã validate được; đang chỉnh timeout CLI cho thời gian cài abctl (tới 30 phút), rồi chuyển sang test Airbyte.

Lifecycle test Airbyte: 38 pass. Giờ viết test cho ops/CLI và script dịch vụ Airbyte.

The local renderer's placeholder regex skipped variable names containing digits (`abctl_sha256`). Fixing the regex in the Airbyte copy.

Script Airbyte sạch ShellCheck. Viết test cho script dịch vụ Airbyte với binary giả (docker, systemctl, abctl, aws…).

Script lỗi trên Windows không đổi quyền được thư mục đã tồn tại, và test chậm vì chờ health 120 s. Tôi đang sửa script cho an toàn hơn và cho phép cấu hình thời gian chờ.

Script test Airbyte: 21/21 pass. Viết Terraform test (mock provider) cho Airbyte.

Airbyte Terraform test: 22/22 pass. Chuyển sang Airflow: cần thêm Docker Compose plugin (AL2023 không đóng gói), lấy release và sha256 chính thức.

Viết script dịch vụ Airflow (secrets, build image, migrate DB, compose up/down có thứ tự, sync DAG).

Giờ viết DAG mẫu. Logic gọi Airbyte được tách ra module thuần Python (`lab_common/airbyte_jobs.py`), nên test được với client giả mà không cần cài Airflow.

Kiểm tra trực tiếp import path trong Task SDK đúng phiên bản constraints (không cài, chỉ tải wheel để đọc).

Import của DAG khớp với Task SDK 1.2.2 (đi kèm Airflow 3.2.2). Chỉnh CLI Python của Airflow rồi viết test.

Lifecycle/ops Airflow: 59 test pass, ShellCheck sạch. Viết test cho script dịch vụ, logic Airbyte job, DAG và file Compose.

Test phát hiện một lỗi thật: `timeout 900 compose ...` không chạy được vì `compose` là hàm shell. Sửa bằng cách gọi trực tiếp `docker compose` dưới `timeout`.

The failure is in my fake `systemctl` (a trailing `exit 0` overrode `cat`'s result), not in the script.

Phần còn lỗi chỉ là README/examples chưa viết (dự kiến). Giờ validate và viết Terraform test cho Airflow.

`coalesce(null, "")` lỗi vì chuỗi rỗng cũng bị coi là rỗng. Đổi sang biểu thức điều kiện.

Hai test assertion cần sửa, không phải lỗi code: chuỗi `FERNET_KEY=$(cat …)` trong script nhúng không phải secret nên cần kiểm tra bằng regex giá trị thật, và test VPC khác phải dùng subnet có sẵn để biết VPC ID lúc plan.

Cả hai stack đã pass Terraform test (Airbyte 22, Airflow 20). Tính chính xác chi phí (gồm cả công thức trong file running cost gốc) trước khi viết tài liệu.

Có đủ số liệu. File gốc tổng $5,950.25/tháng (≈ ¥946,149); lab 4 thành phần ≈ $161/tháng ở kịch bản 4h×20 ngày. Viết file tfvars mẫu và tài liệu Airbyte.

Giờ viết bộ tài liệu tích hợp chung `data-platform-docs/` (MASTER_PLAN trước), rồi tài liệu riêng từng project tham chiếu sang để tránh trùng lặp.

Tài liệu chung xong. Viết tài liệu cho Airbyte: README (lệnh PowerShell), PLAN 23 mục, infra.md và docs/.

Giờ viết `airbyte/PLAN.md` (23 mục).

Airbyte xong phần tài liệu. Viết tài liệu Airflow.

Tài liệu hoàn tất. Chạy lại toàn bộ kiểm tra cho cả bốn thư mục liên quan (gồm Dremio để chắc chắn không bị ảnh hưởng).

Tất cả pass. Lấy số test chính xác theo từng file để sửa bảng kết quả trong MASTER_PLAN (trước đó tôi ghi ước lượng).

Số test đã chạy: 15 cho logic job Airflow và 13 cho DAG (1 skip). Trong lúc review cuối, tôi thêm biến `airbyte_ingress_host` để gọi qua host thay vì IP, vì ingress của abctl có thể trả 404 với IP, kèm test.

Tôi đã tạo `airbyte/`, `airflow/` và `data-platform-docs/`, và toàn bộ kiểm tra cục bộ đều pass. Chưa có gì chạy trên AWS: không chạy plan/apply thật, chưa chạy `abctl install` thật, chưa import DAG bằng Airflow thật. Code và state của TiDB/Dremio không bị sửa, và chưa commit.

## 1. Yêu cầu tìm được từ tài liệu
- **Airbyte:** đọc nguồn (SaaS/RDBMS/file) rồi ghi vào S3 và TiDB. Môi trường DEV (2026-06-02) chạy bản 2.1.0 community, có bật đăng nhập. Logs/state và dữ liệu đích nằm trên S3, truy cập bằng instance profile, không dùng access key. TiDB kết nối qua cổng 4000.
- **Airflow:** điều phối và gọi Airbyte API. DEV chạy 3.2.0 với CeleryExecutor + Redis. DAG lấy từ S3, log đẩy lên S3, metadata trong RDS PostgreSQL.
- **Mâu thuẫn quan trọng:** LLD (2026-05-06) ghi Airflow 2.9 và Airbyte chạy bằng Docker Compose, còn DEV mới hơn chạy Airflow 3.2 và Airbyte 2.1 trên EKS. Tôi theo version của DEV.
- **Tài liệu không ghi:** sync mode, CDC, tần suất chạy, mức song song, chính sách retry.
- Bảng truy vết 42 dòng và 7 mâu thuẫn nằm trong `data-platform-docs/requirements-traceability.md`.

## 2–4. Kiến trúc đã chọn
- **Airbyte:** chart 2.1.1 cài bằng abctl v0.30.4 (có kiểm tra sha256) trên 1 EC2. Docker và metadata DB nằm trên ổ EBS riêng nên giữ được qua stop/start. Tự tắt gồm: chờ sync đang chạy kết thúc, dừng cụm kind, rồi tắt EC2.
- **Airflow:** 3.2.2 chạy bằng Docker Compose dựa trên file Compose chính thức, Postgres 16 và Redis 7.2 ghim digest. Image được build trên node với các provider ghim theo constraints 3.2.2. Các secret (Fernet key, mật khẩu…) sinh một lần trên node, lưu file 0600 trên EBS và bản sao trong SSM, không bao giờ sinh lại.
- **Tích hợp:** cả bốn hệ thống dùng chung subnet của TiDB lab, truyền vào bằng biến. Stack nào gọi sang stack khác thì tự thêm một rule SG→SG vào SG của bên kia, không đọc state của nhau nên không có phụ thuộc vòng. Airflow tự tạo connection `airbyte_default` từ client credentials mà Airbyte lưu trong SSM.

## 5. Sizing
| Stack | Máy | Lý do |
|---|---|---|
| Airbyte | m6i.xlarge (4 vCPU / 16 GiB) | Bằng worker trong LLD; abctl cần tối thiểu 4 CPU / 8 GB. Có tùy chọn low-resource 2 vCPU / 8 GiB |
| Airflow | m6i.large (2 vCPU / 8 GiB) | Compose chính thức cần ≥ 4 GB; DAG chỉ gọi API. Có tùy chọn m6i.xlarge |

## 6. Ma trận version
| Thành phần | Version |
|---|---|
| Airflow / Task SDK / Python | 3.2.2 / 1.2.2 / 3.12 |
| Provider Airbyte / SDK `airbyte-api` | 5.4.2 / 0.53.0 |
| Airbyte API | public API v1 (`/api/public/v1`), endpoint đã xác minh bằng cách đọc mã nguồn hook và SDK |
| Airbyte / abctl | 2.1.1 / v0.30.4 |

Ma trận đầy đủ ở `MASTER_PLAN.md` mục 8.

## 7–9. Phần reuse và tài nguyên
- **Reuse từ TiDB/Dremio:** cơ chế phiên 4 giờ, lịch tự tắt, khóa và trạng thái phiên trong SSM, CLI `lab.py`, cách mount ổ đĩa, tắt máy an toàn ở lần boot đầu, document `configure` qua SSM, cách viết test.
- **File:** mỗi stack có `terraform/` (14 file .tf, template, 3 tfvars mẫu, 3 file test), `scripts/`, `tests/`, `docs/`, README/PLAN/infra. Airflow có thêm `dags/`. `data-platform-docs/` có 9 file.
- **Tài nguyên AWS:** EC2, EBS, bucket S3 (2 cho mỗi stack), SG, IAM, SSM document, nhóm lịch Scheduler. Không tạo NAT, Load Balancer, RDS, EKS.

## 10. Chi phí (Sydney, USD/tháng)
| | 4h×20 ngày | 8h×20 ngày | 24/7 | Stopped |
|---|---:|---:|---:|---:|
| Airbyte | 32.8 | 52.4 | 192.1 | 13.0 |
| Airflow | 16.3 | 26.3 | 97.6 | 6.1 |
| TiDB | 50.2 | 81.0 | 300.2 | 19.2 |
| Dremio | 61.6 | 110.5 | 457.3 | 12.6 |
| **Tổng** | **160.9** | **270.2** | **1,047.1** | **50.8** |

File running cost gốc (production, chạy 24/7) là $5,950.25/tháng.

## 11. Kết quả test
| Kiểm tra | Airbyte | Airflow |
|---|---|---|
| fmt / validate | OK | OK |
| Terraform test (mock) | 23/23 | 20/20 |
| Unit test Python | 85 OK | 116 OK, 1 skip |
| ShellCheck (cả bootstrap đã render) | sạch | sạch |

Hồi quy Dremio vẫn pass. Các test đã bắt được ba lỗi và tôi đã sửa: `timeout` không gọi được hàm shell, `coalesce` lỗi với chuỗi rỗng, và tương thích Windows (`install -d`, bash của WSL).

## 12. Chưa kiểm chứng
- Toàn bộ trên AWS.
- Cụm kind có tự khởi động lại sau reboot không. Script đã có phương án dự phòng: `docker start`, nếu không lên thì cài lại.
- Ingress của abctl khi Airflow gọi bằng IP. Đã thêm biến dự phòng `airbyte_ingress_host`.
- Khóa S3 storage của chart 2.1.1 khi chưa render chart thật.
- Import DAG thật: Airflow 3.2 không chạy trên Windows và máy không có Docker.
- `docker compose config` thật.

## 13. Assumptions cần anh/chị xác nhận
1. Dùng một VPC chung (TiDB lab) thay cho thiết kế 3 tài khoản + peering.
2. Postgres chạy dạng container trên EBS thay cho RDS.
3. Truy cập chỉ qua SSM, không dùng ALB/CloudFront.
4. Airflow dùng FAB auth thay cho SimpleAuthManager như DEV.
5. Giữ Airbyte 2.1.1 (cùng minor với DEV) thay vì bản mới nhất 2.6.1.
6. Đích TiDB còn bỏ ngỏ: registry hiện không có destination-tidb.

## 14–15. Thứ tự deploy và lệnh tiếp theo
Deploy TiDB → Airbyte → Dremio → Airflow; destroy theo thứ tự ngược lại. Lệnh chi tiết bằng PowerShell ở `data-platform-docs/deployment-guide.md`, kiểm chứng end-to-end ở `integration-guide.md`. Bắt đầu với Airbyte:

```powershell
Copy-Item airbyte/terraform/lab.auto.tfvars.example airbyte/terraform/lab.auto.tfvars
```
```powershell
terraform -chdir=airbyte/terraform init
```
```powershell
terraform -chdir=airbyte/terraform apply
```

Sau đó lặp lại tương tự cho Airflow với các ID lấy từ output của các stack khác. Nên thêm `airbyte/`, `airflow/` và `dremio/` vào README ở gốc repo; tôi không sửa file đó vì nằm ngoài phạm vi được phép.