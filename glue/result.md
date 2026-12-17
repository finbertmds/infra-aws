Đang thu thập đơn giá chính thức (AWS Price List API, Tokyo), sau đó sẽ bắt đầu tạo project `glue/`.

Đã xác nhận đơn giá chính thức và kết quả verify docs: Glue 6.0 (Spark 4.1.1, Python 3.13) có giá $0.308/DPU-h, thấp hơn $0.44 của Glue 5.x, nên mình chọn Glue 6.0 làm mặc định. Tiếp theo mình bắt đầu tạo project.

Đang viết common ETL framework (config, transformer, validator, reader, TiDB loader). Xong phần này sẽ đến các job mẫu.

Đang viết phần lõi TiDB loader và batch manager của framework.

Framework core đã xong (config, reader, validator, loader, batch manager, pipeline). Tiếp theo là Python Shell stager, plugin và Spark adapter.

Đang viết dataset config cho 4 job mẫu. Mình bổ sung vào framework hai thứ: `compression: auto` (cho CSV hoặc ZIP) và cờ `runtime.hmac`.

SQL tiếp theo: management tables, DDL cho các bảng đích, và script render staging/merge SQL từ config.

Phần sample data: viết generator tất định, tạo input (UTF-8 BOM, CP932, ZIP, fixed-width) và file expected output được định nghĩa độc lập với framework.

Đang viết unit tests cho framework và 4 dataset; xong sẽ chạy pytest thật trong `.venv`.

137 unit test đã pass; 1 Spark smoke test bị skip vì máy không có pyspark. Tiếp theo là integration test với TiDB (sẽ tự skip khi không có DB) và `dataset.schema.json`.

Bắt đầu phần Terraform: 8 module (network, storage, security, iam, glue, orchestration, monitoring, platform), 3 environment và bootstrap cho state bucket.

Module network đã xong; giờ viết các module storage, security và monitoring.

Đang tạo variables và `terraform.tfvars.example` cho dev/stg/prd, sau đó chạy `terraform fmt`/`init -backend=false`/`validate`.

All four root modules (dev, stg, prd, bootstrap) pass `terraform validate`. Next I'll build the wheel and add `terraform test` with a mock provider to check the plan logic without AWS credentials.

`terraform test` với mock provider pass 3/3. Tiếp theo: unit test cho ASL template, các script PowerShell và docker-compose.

Script PowerShell đã chạy thật: `build.ps1` OK, `test.ps1 -Terraform` cho 140 passed và terraform test 3/3. Giờ chuyển sang viết tài liệu thiết kế (docs/01–08) và diagram.

Đang viết docs/07 (cost estimation). Các con số được tính bằng script, dựa trên đơn giá chính thức đã lấy từ AWS Price List API.

Đang viết docs/08 (deployment guide), sau đó là các diagram (Mermaid + draw.io).

Đang chạy kiểm tra cuối: không còn phụ thuộc vào reference directory, không có credential hay Account ID, và reference directory không bị thay đổi.

Bước `-replace` trước đó đã làm hỏng `package-library.ps1` (`$_` trong chuỗi thay thế). Mình viết lại file và build lại.

Mình đã làm xong cả 10 phase trong `infra-aws/glue`, nhưng mới kiểm tra được ở local: hệ thống chưa chạy trên AWS hay trên TiDB thật. Chưa `terraform apply`, chưa kết nối database thật nào, và chưa commit gì.

**Đã chạy thật và pass:**
- 140 unit test pass. Ngoài framework, test còn so output của 4 job mẫu với file expected viết tay.
- `terraform validate` pass cho dev, stg, prd và bootstrap.
- `terraform test` với mock AWS provider: 3/3 pass. Test này kiểm tra job và trigger được sinh ra từ config, việc tắt một dataset theo môi trường, và phương án dùng VPC có sẵn.
- `build.ps1` pass: code tương thích grammar Python 3.9, SQL sinh ra khớp với config, build được wheel.

**Bị skip, chưa chạy được trên máy này:**
- Integration test với TiDB, vì máy không có Docker.
- Test Spark, vì máy không có pyspark (đang là Python 3.14 + Java 22).

**Kiến trúc đã build:**
- **Luồng chạy:** S3 → EventBridge hoặc Scheduler → một Step Functions workflow chung → Glue job → TiDB.
- **Glue job:** mỗi dataset một job, nhưng chỉ dùng 2 script chung. Thêm dataset mới chỉ cần viết một file JSON config; Terraform tự tạo job, trigger và quyền IAM.
- **Load vào TiDB:** dữ liệu được ghi vào bảng staging trước, đối soát số dòng và tổng tiền, rồi mới publish theo 4 chế độ (snapshot, upsert, append thay theo partition, full refresh).
- **Chống trùng và an toàn khi chạy lại:** file trùng được nhận ra theo S3 version. File đến trễ được xử lý theo timestamp trong tên file, và mỗi dataset có lock riêng nên retry hay rerun đều an toàn.
- **4 job mẫu:**
  - `ms_line_col`: Python Shell, snapshot.
  - `ms_calendar_tenpo`: Python Shell, CP932, upsert.
  - `customer_ri`: Spark, nhận CSV hoặc ZIP, email/điện thoại được hash.
  - `pos_transaction`: Spark Flex, fixed-width, có thêm bảng tổng hợp doanh thu theo ngày `dm_sales_day`.

**Các quyết định khác plan:**
- **Glue 6.0 cho Spark**, không phải 5.x. Docs xác nhận 6.0 đang được hỗ trợ (Spark 4.1.1, Python 3.13), và giá Tokyo là $0.308/DPU-h so với $0.44 của bản cũ. Muốn quay về chỉ cần đặt `glue_version = "5.1"`.
- **Spark dùng lại đúng logic Python** (`mapPartitions`) để chỉ có một implementation và test được ở local. Đổi lại sẽ chậm hơn code Spark thuần; ở mức Large cần benchmark.
- **Ghi vào staging bằng PyMySQL thay vì Spark JDBC**, vì cách này không nhân bản dòng khi Spark task retry và cấu hình TLS với CA đơn giản hơn.
- **Không sửa README gốc của `infra-aws`**, và chỉ cài pytest/PyMySQL/boto3 vào `.venv` trong project.

**Chi phí** (đơn giá chính thức Tokyo ngày 2026-12-17, tỷ giá 162.01 JPY):

| Mức | USD/tháng | JPY/tháng |
|---|---|---|
| Small | 68 | ~11.000 |
| Medium | 186 | ~30.000 |
| Large | ~4.300 | ~697.000 |

Chưa gồm TiDB. Giá TiDB Cloud cho Tokyo chưa xác minh được, nên `docs/07` chỉ ghi khoảng $1.600–2.100/tháng cho 5 node nhỏ nhất.

**Cần xử lý khi lên DEV lần đầu** (chi tiết ở `docs/02` §8):
- Kiểm tra `glue_version` dùng cho Python Shell 3.9.
- Kiểm tra Glue 6.0 có nạp được wheel qua `--extra-py-files` không.
- Xác định danh sách VPC endpoint tối thiểu cho Glue khi không có NAT.
- Kiểm tra điều kiện IAM cho phép Glue tạo network interface.

**Cần anh/chị xác nhận:**
- Chính sách PII: hiện vẫn giữ tên và địa chỉ, và cần quyết định cách rotate HMAC key.
- Ngưỡng tỷ lệ dòng lỗi của từng dataset.
- Giả định mỗi file POS chứa đầy đủ dữ liệu của cửa hàng trong những ngày có mặt trong file.

Ngoài ra, file `ID-POS_DWH_2_RDS.py` không có trong reference directory. README của PoC có ghi file này chứa password; nếu file còn ở nơi khác thì nên đổi password đó.

Nên đọc trước: [README.md](glue/README.md), [PLAN.md](glue/PLAN.md), [docs/07_cost_estimation.md](glue/docs/07_cost_estimation.md)