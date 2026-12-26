# Hướng dẫn sử dụng Airbyte và lab cho người mới

## Nên thực hành gì trước?

Học **Airbyte trước**, để nhìn thấy dữ liệu được chuyển từ nguồn sang đích bằng UI. Sau đó học Airflow để điều phối việc chạy và xử lý lỗi.

| Thứ tự | Bài thực hành | Hoàn thành khi |
|---|---|---|
| 1 | Airbyte: Sample Data → S3 | Sync thành công và đọc được dữ liệu ở S3 |
| 2 | Airflow: DAG Python ba task | Hiểu dependency, log, XCom và retry |
| 3 | Airflow gọi Airbyte | Đối chiếu được job ID giữa hai UI |
| 4 | TiDB/MySQL → S3, incremental | Hiểu cursor, dữ liệu mới và dữ liệu cập nhật |

Bài 1 chỉ cần stack `airbyte/`. Chưa cần TiDB, Dremio hoặc Airflow. Dành khoảng 45–60 phút thực hành sau khi hạ tầng đã sẵn sàng; lần cài đầu cần thêm thời gian.

## Các khái niệm cần biết

| Khái niệm | Ý nghĩa trong bài |
|---|---|
| Source | Nơi đọc dữ liệu; bài này dùng dữ liệu giả lập |
| Destination | Nơi ghi dữ liệu; bài này dùng S3 |
| Stream | Một tập dữ liệu, gần giống một bảng |
| Connection | Ghép source với destination, chọn stream và cách sync |
| Job | Một lần thực thi sync; có ID, trạng thái và log riêng |
| Full refresh | Đọc lại toàn bộ dữ liệu nguồn |
| Incremental | Đọc theo tiến độ/cursor được connector hỗ trợ |

Airbyte chuyển dữ liệu; các bước tính toán nghiệp vụ có thể đặt ở downstream.

## Chuẩn bị và mở UI

Làm phần yêu cầu, xác thực và Terraform trong [README](../README.md) nếu chưa triển khai. Các lệnh dùng cú pháp **zsh/bash**, chạy trực tiếp trong Terminal của macOS (hoặc Linux) từ thư mục `airbyte/`; cần `python3` 3.9+. Dùng đúng AWS profile và region đã triển khai cho cả CLI lẫn Terraform.

> Các bước dưới đây chưa được chạy end-to-end trên AWS trong repository. Tên trường UI có thể khác theo phiên bản connector; ghi lại phiên bản đã dùng khi thực hành.

```bash
python3 scripts/lab.py start
python3 scripts/lab.py status --health
```

Chờ health thành công. Nếu đang bootstrap, xem `python3 scripts/lab.py logs --bootstrap`. Mở cửa sổ terminal riêng, cũng tại `airbyte/`:

```bash
python3 scripts/lab.py tunnel
```

Giữ cửa sổ tunnel mở, truy cập `http://localhost:8000`. Lấy mật khẩu và email theo [README — thông tin đăng nhập](../README.md#lấy-thông-tin-đăng-nhập-ban-đầu-an-toàn); nếu đổi tên lab thì dùng SSM prefix tương ứng. Không đưa credential vào file bài tập hoặc Git.

## Lab 1: dữ liệu mẫu → S3

### Bước 1 — Tạo source

Trong Sources, tạo source tên `beginner_sample`. Tìm **Sample Data** (có thể hiển thị là **Faker**, image `airbyte/source-faker`). Connector này tự sinh dữ liệu, không cần tài khoản API ngoài; xem [tài liệu Sample Data](https://docs.airbyte.com/integrations/sources/faker).

- Đặt **Count** (`count`) = `100` để bài nhỏ và dễ quan sát.
- Nếu có **Seed**, đặt một số cố định, ví dụ `42`.
- Chạy **Test connection** và lưu source.
- Ghi lại connector version. Nếu không tìm thấy connector, kiểm tra catalog/khả năng tải image trước khi tiếp tục; không cần dựng thêm database để chữa lỗi này.

### Bước 2 — Tạo destination S3

Ở terminal thao tác (không phải cửa sổ tunnel):

```bash
bucket="$(terraform -chdir=terraform output -raw destination_bucket_name)"
echo "$bucket"
```

Tạo destination tên `beginner_s3`:

| Trường | Giá trị |
|---|---|
| Connector | S3 |
| Bucket | Giá trị `$bucket` vừa lấy |
| Region | Region đã cấu hình trong Terraform |
| Bucket path/prefix | `beginner/full-refresh/` |
| Format | CSV, không nén nếu có lựa chọn |
| Access key / Secret key | Để trống, dùng instance profile của node |

Chạy **Test connection** và lưu. Không dùng bucket logs/state làm đích. Nếu credential chain không hoạt động, xem [connectors.md](connectors.md#destination-s3) và [troubleshooting.md](troubleshooting.md).

### Bước 3 — Tạo connection và sync thủ công

1. Tạo connection tên `beginner_sample_to_s3` giữa hai đối tượng trên.
2. Chỉ bật stream **users**; tắt các stream khác cho bài đầu.
3. Chọn **Full refresh | Overwrite**, hoặc nhãn tương đương **Full refresh | Overwrite existing** mà connector cung cấp.
4. Chọn schedule **Manual**, lưu và nhấn **Sync now**.
5. Mở lịch sử job, chờ thành công, ghi lại job ID và số record đọc/ghi mà UI báo.

Chưa cần cấu hình incremental, CDC hoặc lịch tự động.

### Bước 4 — Kiểm tra dữ liệu thực sự ở S3

```bash
aws s3 ls "s3://$bucket/beginner/full-refresh/" --recursive
```

Chọn một **object CSV dữ liệu** từ kết quả (không phải object metadata), thay toàn bộ `<object-key>` bằng key thực tế gồm cả prefix:

```bash
aws s3 cp "s3://$bucket/<object-key>" ./beginner-users.csv
head -n 6 ./beginner-users.csv
python3 -c 'import csv, sys; print(sum(1 for _ in csv.DictReader(open(sys.argv[1], newline="", encoding="utf-8"))))' ./beginner-users.csv
```

Kỳ vọng: job thành công, có object dữ liệu và thấy dữ liệu người dùng trong file. Nếu job tạo nhiều file, số dòng trong một file chỉ là một phần; cộng các file dữ liệu của lần sync để đối chiếu số record UI. Không dùng số object S3 thay cho số record.

**Đạt bài:** bạn chỉ ra được source, destination, stream, connection, job ID và một file dữ liệu đầu ra.

## Lab 2: chạy lại và kiểm tra persistence

1. Nhấn **Sync now** lần hai. So sánh job ID, số record và file đầu ra với lần đầu.
2. Với Full refresh/Overwrite, kiểm tra tập dữ liệu hiện tại phản ánh lần đọc lại; không kỳ vọng tổng record tăng gấp đôi. Tên/key file có thể thay đổi.
3. Khi job đã kết thúc, chạy:

```bash
python3 scripts/lab.py stop
python3 scripts/lab.py start
python3 scripts/lab.py status --health
```

4. Mở lại tunnel và đăng nhập. Kiểm tra source, destination, connection và lịch sử job vẫn còn. Liệt kê S3 lại để kiểm tra dữ liệu.

**Đạt bài:** hiểu khác biệt giữa sync lại, dừng EC2 và xóa hạ tầng.

## Lỗi thường gặp

| Hiện tượng | Kiểm tra đầu tiên |
|---|---|
| Không mở được UI | Health, cửa sổ tunnel còn chạy, cổng local 8000 |
| Source test lỗi | Log connector và khả năng tải image trong lần chạy đầu |
| S3 AccessDenied | Đúng bucket destination, region, instance profile/IMDS |
| Sync thành công nhưng không thấy file | Đúng bucket/prefix, stream đã bật, số record > 0 |
| Connection biến mất sau restart | Log bootstrap và ổ data; xem hướng dẫn persistence trong README |

## Kết thúc phiên và bài tiếp theo

Sau khi job kết thúc:

```bash
python3 scripts/lab.py stop
python3 scripts/lab.py status
```

Đóng tunnel bằng `Ctrl+C`. Đóng tunnel chỉ đóng kết nối UI; lệnh `stop` mới dừng node. EBS và S3 vẫn được tính phí khi EC2 dừng. Xóa file CSV tải về khi không cần; nếu muốn xóa toàn bộ lab, đọc phần destroy/backup trong [README](../README.md#terraform-destroy).

Tiếp tục [lab Airflow: DAG ba task và tích hợp](../../airflow/docs/beginner-lab.md). Sau khi hoàn thành tích hợp, thử nguồn TiDB/MySQL theo [connectors.md](connectors.md), bắt đầu Full refresh rồi mới đến Incremental theo `updated_at`.
