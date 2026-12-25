# Hướng dẫn Dremio cơ bản cho người mới bắt đầu

Bài này dành cho lab Dremio OSS 26.0.5 trong repository. Bạn sẽ đọc một file CSV trên S3, lọc và tổng hợp dữ liệu bằng SQL, rồi lưu kết quả truy vấn thành view để dùng lại. Dự kiến 30–45 phút khi hạ tầng đã sẵn sàng.

## 1. Dremio dùng để làm gì?

Dremio là công cụ truy vấn và phân tích dữ liệu bằng SQL. Bạn kết nối nguồn như S3 hoặc database, rồi truy vấn qua Dremio. Trong bài này, file gốc vẫn nằm trên S3; việc lưu view chỉ lưu định nghĩa SQL.

Luồng thực hành:

```text
File CSV trên S3 → Source trong Dremio → SQL → View trong Space
```

Các khái niệm cần biết:

| Khái niệm | Hiểu đơn giản | Ví dụ trong bài |
|---|---|---|
| Source | Kết nối tới nơi chứa dữ liệu | `lab_s3` |
| Table / physical dataset | Dữ liệu nguồn đã được Dremio nhận diện để truy vấn | File `orders.csv` đã cấu hình CSV |
| View / virtual dataset | Một truy vấn SQL được lưu và có thể truy vấn tiếp | `Learning.orders_clean` |
| Space | Nơi tổ chức các view và thư mục | `Learning` |
| Job | Một lần Dremio thực thi công việc, ví dụ truy vấn | Lần chạy `SELECT` |
| Reflection | Dữ liệu được vật chất hóa để tăng tốc truy vấn | Học sau khi đã dùng được SQL |

Giao diện có thể dùng tên **Dataset**, **Table**, **View** hoặc **SQL Runner / SQL Editor** tùy màn hình. Xem thêm [hướng dẫn bắt đầu của Dremio 26.x](https://docs.dremio.com/26.x/get-started/docker/).

## 2. Mở Dremio

Điều kiện: stack đã được tạo bằng Terraform, máy của bạn có AWS CLI và Session Manager plugin, đồng thời đã đăng nhập đúng AWS profile. Nếu chưa có hạ tầng, làm phần **Yêu cầu → Xác thực AWS → Cấu hình → Terraform init, plan, apply** trong [README](../README.md) trước.

Các lệnh bên dưới chạy từ thư mục `dremio/`. Nếu đang ở gốc repository, chạy `cd dremio` một lần.

Trong terminal thứ nhất:

```bash
python3 scripts/lab.py start
python3 scripts/lab.py status --health
python3 scripts/lab.py tunnel
```

Giữ terminal đang chạy tunnel mở. Mở [http://localhost:9047](http://localhost:9047) trong trình duyệt.

- Lần đầu: tạo tài khoản admin và lưu mật khẩu vào password manager.
- Các lần sau: đăng nhập bằng tài khoản đã tạo.
- Admin là tài khoản Dremio, khác tài khoản hoặc profile AWS.
- Lab tự tắt theo thời lượng cấu hình, mặc định 240 phút. Gọi lại `start` trong phiên đang chạy không gia hạn thời gian.

Mở SQL Runner, nhập và chạy:

```sql
SELECT 1 AS connection_ok;
```

Kỳ vọng: một dòng có cột `connection_ok` bằng `1`. Nếu thành công, bạn đã sẵn sàng thực hành.

## 3. Chuẩn bị file mẫu trên S3

Dùng terminal thứ hai để terminal tunnel tiếp tục chạy. Chuyển đến cùng thư mục `dremio/`, dùng cùng AWS profile đã đăng nhập.

Lấy tên bucket lab:

```bash
terraform -chdir=terraform output -raw lab_bucket_name
```

Nếu không có bucket lab vì cấu hình `create_lab_bucket = false`, dùng bucket được quản trị viên cho phép hoặc xem phần kết nối S3 trong [README](../README.md#kết-nối-s3).

Tạo file nhỏ trong thư mục tạm:

```bash
cat > /tmp/dremio-beginner-orders.csv <<'CSV'
order_id,customer_id,city,quantity,unit_price
1,C001,Ha Noi,2,100000
2,C002,Da Nang,1,200000
3,C001,Ha Noi,3,50000
4,C003,Ho Chi Minh,2,150000
5,C002,Da Nang,4,50000
CSV
```

Tải lên bucket, thay `TEN_BUCKET_LAB` bằng giá trị output vừa lấy:

```bash
aws s3 cp /tmp/dremio-beginner-orders.csv s3://TEN_BUCKET_LAB/beginner/orders.csv
```

Lệnh này ghi một file mẫu lên S3; chạy lại sẽ thay object cùng đường dẫn. AWS profile của bạn cần quyền `s3:PutObject` cho đường dẫn đó. Quyền đọc của EC2 Dremio và quyền upload của bạn là hai quyền riêng; policy vận hành lab không tự cấp quyền upload.

## 4. Kết nối S3 và mở CSV

Trong Web UI:

1. Tìm **Sources → Add Source → Amazon S3**.
2. Đặt tên source là `lab_s3`. Nếu source này đã tồn tại và trỏ đúng bucket, dùng lại.
3. Chọn xác thực **EC2 Metadata** để dùng IAM role của máy EC2.
4. Bật **Encrypt connection**; tại **Allowlisted buckets**, nhập tên bucket lab.
5. Lưu, mở `lab_s3 → TEN_BUCKET_LAB → beginner → orders.csv`.
6. Chọn **Format File / Format as Table**, định dạng **Text (delimited)**, dấu phân cách dấu phẩy `,`, bật **Extract Column Names** để lấy dòng đầu làm tên cột.
7. Kiểm tra preview có các cột `order_id`, `customer_id`, `city`, `quantity`, `unit_price`, rồi lưu.

Thao tác format khai báo cách Dremio đọc file; không sửa file CSV gốc. Tham khảo [cách định dạng file thành bảng](https://docs.dremio.com/26.x/developer/data-formats/table/).

## 5. Chạy SQL đầu tiên

Trong tất cả SQL bên dưới, thay `TEN_BUCKET_LAB` bằng tên bucket thật. Dùng đường dẫn đầy đủ giúp truy vấn không phụ thuộc thư mục hiện đang mở. Bạn cũng có thể chèn dataset từ cây dữ liệu vào SQL editor để lấy đúng đường dẫn.

### Xem dữ liệu

```sql
SELECT *
FROM lab_s3."TEN_BUCKET_LAB".beginner."orders.csv"
LIMIT 10;
```

Kỳ vọng: 5 dòng. Dấu nháy kép `"..."` bao tên đối tượng, chẳng hạn tên bucket có dấu gạch ngang hoặc tên file có dấu chấm. Dấu nháy đơn `'...'` bao giá trị chuỗi, ví dụ `'Ha Noi'`.

### Chọn cột, lọc và tính tiền

CSV có thể được đọc với các cột kiểu chuỗi. Dùng `CAST` để chuyển sang số trước khi so sánh hoặc tính toán:

```sql
SELECT
  order_id,
  customer_id,
  city,
  CAST(quantity AS INTEGER) AS quantity,
  CAST(unit_price AS DECIMAL(18, 2)) AS unit_price,
  CAST(quantity AS INTEGER)
    * CAST(unit_price AS DECIMAL(18, 2)) AS amount
FROM lab_s3."TEN_BUCKET_LAB".beginner."orders.csv"
WHERE city = 'Ha Noi'
ORDER BY amount DESC;
```

Kỳ vọng: đơn `1` có `amount = 200000`, đơn `3` có `amount = 150000`, theo thứ tự đó. `WHERE` lọc dòng; `AS` đặt tên cột kết quả; `ORDER BY ... DESC` sắp giảm dần. Nếu `CAST` lỗi, kiểm tra ô trống hoặc giá trị không phải số trong file.

## 6. Lưu view để dùng lại

Tạo **Space** tên `Learning` bằng nút thêm cạnh **Spaces** trong khu vực dữ liệu. Space sẽ chứa các view của bài học.

Chạy SQL sau để tạo view làm sạch kiểu dữ liệu:

```sql
CREATE VIEW Learning.orders_clean AS
SELECT
  CAST(order_id AS INTEGER) AS order_id,
  customer_id,
  city,
  CAST(quantity AS INTEGER) AS quantity,
  CAST(unit_price AS DECIMAL(18, 2)) AS unit_price,
  CAST(quantity AS INTEGER)
    * CAST(unit_price AS DECIMAL(18, 2)) AS amount
FROM lab_s3."TEN_BUCKET_LAB".beginner."orders.csv";
```

Nếu view đã tồn tại và bạn muốn cập nhật định nghĩa của chính view này, dùng `CREATE OR REPLACE VIEW` thay cho `CREATE VIEW`. Cú pháp tham khảo: [CREATE VIEW](https://docs.dremio.com/26.x/reference/sql/commands/create-view/).

Truy vấn view để kiểm tra:

```sql
SELECT * FROM Learning.orders_clean ORDER BY order_id;
```

View giữ định nghĩa SQL; khi truy vấn, Dremio tính kết quả từ dữ liệu nguồn hoặc có thể dùng Reflection phù hợp nếu đã cấu hình. Lưu **SQL Script** giúp mở lại nội dung editor; lưu **View** tạo đối tượng để truy vấn bằng `FROM Learning.orders_clean`.

## 7. Tổng hợp thành báo cáo

Chạy:

```sql
SELECT
  city,
  COUNT(*) AS order_count,
  SUM(quantity) AS total_quantity,
  SUM(amount) AS revenue
FROM Learning.orders_clean
GROUP BY city
ORDER BY revenue DESC;
```

`GROUP BY` gom các dòng cùng thành phố; `COUNT(*)` đếm dòng; `SUM` tính tổng.

Kết quả kỳ vọng:

| city | order_count | total_quantity | revenue |
|---|---:|---:|---:|
| Da Nang | 2 | 5 | 400000 |
| Ha Noi | 2 | 5 | 350000 |
| Ho Chi Minh | 1 | 2 | 300000 |

Tổng doanh thu của cả file là **1.050.000**. Có thể lưu truy vấn trên thành view `Learning.revenue_by_city`: thêm `CREATE VIEW Learning.revenue_by_city AS` trước câu `SELECT` và bỏ `ORDER BY`; khi đọc view, thêm `ORDER BY revenue DESC` nếu cần sắp xếp.

## 8. Xem lịch sử và tìm lỗi trong Jobs

Mở **Jobs**, chọn truy vấn vừa chạy và xem trạng thái, thời gian chạy, SQL cùng thông báo lỗi. Nếu có mục Profile, dùng nó để xem kế hoạch và các bước thực thi. Các thao tác cơ bản trong editor và kết quả được mô tả tại [Quick Tour of the Console](https://docs.dremio.com/26.x/get-started/quick_tour/).

| Vấn đề | Kiểm tra trước |
|---|---|
| Không vào được `localhost:9047` | Lab còn chạy không? Terminal tunnel còn mở không? |
| Không thấy bucket hoặc Access Denied | Allowlist đúng tên chưa? Bucket có trong quyền đọc của EC2 chưa? |
| Cột có tên `A`, `B` hoặc header xuất hiện như dữ liệu | Kiểm tra lại **Extract Column Names** |
| Dataset/table không tồn tại | Kiểm tra tên source, bucket, đường dẫn và thao tác format CSV |
| Không tìm thấy view | Đã tạo đúng Space `Learning` và chạy lệnh tạo view thành công chưa? |
| Lỗi chuyển kiểu | Kiểm tra dữ liệu gốc của cột và kiểu trong `CAST` |
| Query chạy lâu | Xem Jobs; chọn ít cột và lọc dữ liệu sớm; kiểm tra RAM của lab |

`LIMIT` giới hạn số dòng trả về; với truy vấn tổng hợp hoặc sắp xếp, Dremio vẫn có thể phải đọc nhiều dữ liệu nguồn. Không dùng `LIMIT` như bảo đảm truy vấn sẽ nhẹ. Xem [xử lý sự cố](troubleshooting.md) nếu lỗi liên quan hạ tầng.

## 9. Học tiếp: TiDB và Reflection

**TiDB:** Sau khi hoàn thành bài S3, làm phần [Kết nối TiDB lab](../README.md#kết-nối-tidb-lab). Bạn cần bật TiDB riêng, cấu hình mạng và tạo user chỉ đọc. Khi source `tidb_lab` đã kết nối thành công, thử:

```sql
SELECT *
FROM tidb_lab."TEN_DATABASE"."TEN_BANG"
LIMIT 10;
```

Thay hai tên bằng database và bảng thực tế. TiDB dùng giao thức MySQL nhưng không thuộc danh sách hỗ trợ chính thức của connector MySQL trong tài liệu lab; cần kiểm chứng các truy vấn bạn định sử dụng.

**Reflection:** Đây là dữ liệu được tạo và lưu thêm để tăng tốc. Optimizer có thể tự chọn Reflection phù hợp mà không cần đổi SQL. Việc tạo/refresh tốn tài nguyên và dung lượng; dữ liệu phản ánh lần refresh, nên cần chú ý độ mới. Với file chỉ 5 dòng, chưa cần bật Reflection. Đọc [Accelerate Queries](https://docs.dremio.com/26.x/acceleration/) khi đã có truy vấn lớn và lặp lại nhiều lần.

## 10. Kết thúc buổi học

Lưu view hoặc script cần giữ, rồi nhấn `Ctrl+C` trong terminal tunnel để đóng kết nối. **Đóng tunnel không tắt EC2.** Tại terminal khác, chạy:

```bash
python3 scripts/lab.py stop
python3 scripts/lab.py status
```

Đợi node báo `stopped`. Lần học sau chạy `start` rồi `tunnel`; tài khoản, source và view được giữ trên EBS qua stop/start. File mẫu vẫn nằm trên S3. EC2 đã dừng vẫn có chi phí lưu trữ; xem [ước tính chi phí](cost-estimation.md).

Bạn hoàn thành bài khi có thể mở Dremio, đọc đủ 5 dòng CSV, truy vấn `Learning.orders_clean`, tổng hợp đúng doanh thu và tắt lab sau khi học.
