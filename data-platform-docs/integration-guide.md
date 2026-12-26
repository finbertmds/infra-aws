# Hướng dẫn kiểm chứng end-to-end: Airflow → Airbyte → TiDB/S3 → Dremio

Mục tiêu (theo HLD §8.1 bước 5, 11, 12 và luồng DEV đã test “TiDB → CSV (S3)”): Airflow trigger một sync Airbyte đọc bảng TiDB, ghi CSV vào bucket destination, Airflow kiểm tra file đã xuất hiện, Dremio đọc được file đó. Giả định đã triển khai theo [deployment-guide.md](deployment-guide.md) và bốn stack đang chạy. Lệnh zsh/bash, chạy từ gốc `infra-aws`; mỗi tunnel chiếm một terminal riêng.

## 1. Dữ liệu mẫu trên TiDB lab

Mở tunnel SQL của TiDB lab (cửa sổ riêng) theo `tidb/README.md`, rồi bằng MySQL client:

```sql
CREATE DATABASE IF NOT EXISTS lab;
CREATE TABLE IF NOT EXISTS lab.orders (id BIGINT PRIMARY KEY, item VARCHAR(32), qty INT, updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP);
INSERT INTO lab.orders (id, item, qty) VALUES (1, 'A', 10), (2, 'B', 20);
CREATE USER IF NOT EXISTS 'airbyte'@'10.44.%' IDENTIFIED BY '<mat-khau-ban-chon>';
GRANT SELECT ON lab.* TO 'airbyte'@'10.44.%';
```

TiDB thấy địa chỉ nguồn là private IP của node gọi (peering không NAT), nên host của user theo VPC bên gọi: Airbyte `10.44.%`, Dremio `10.43.%`, Airflow `10.45.%`.

## 2. Airbyte: source, destination, connection

```bash
(cd airbyte && python3 scripts/lab.py tunnel)
```

Đăng nhập `http://localhost:8000` (mật khẩu: [operation-guide.md](operation-guide.md#credential)). Chi tiết từng màn hình: [../airbyte/docs/connectors.md](../airbyte/docs/connectors.md).

1. Source **TiDB** (hoặc MySQL): host = private IP `tidb-1` (`terraform -chdir=tidb/terraform output nodes`), port 4000, database `lab`, user `airbyte`.
2. Destination **S3**: bucket = output `destination_bucket_name`, path `tidb/`, region `ap-northeast-1`, format CSV, **để trống access key** (dùng instance profile).
3. Connection: stream `orders`, sync mode Full refresh | Overwrite, schedule **Manual** (Airflow lập lịch).
4. Lấy Connection ID từ URL `.../connections/<connection-id>/...`.

## 3. Airflow: biến và chạy DAG

```bash
(cd airflow && python3 scripts/lab.py tunnel)
```

Đăng nhập `http://localhost:8080` (user `admin`). Admin → Variables:

| Key | Value |
|---|---|
| `airbyte_sync_connection_id` | Connection ID ở bước 2 |
| `airbyte_sync_validation_s3_uri` | `s3://<destination_bucket_name>/tidb/` |

Kiểm tra connection `airbyte_default` đã có (cấu hình tự động từ SSM, không hiện trong UI vì là biến môi trường): chạy DAG `lab_health_check` → task `check_airbyte_connection` thành công.

Unpause và trigger DAG `airbyte_sync`. Kỳ vọng: `check_airbyte` ✓ → `trigger_sync` trả job id → `wait_for_sync` reschedule đến khi Airbyte báo succeeded → `validate_destination` thấy ≥ 1 object → `publish_summary` → `end`.

## 4. Đối chiếu

- Airbyte UI → Connection → Job history: job cùng ID với XCom của `trigger_sync`; log sync.
- S3:

```bash
aws s3 ls "s3://$(terraform -chdir=airbyte/terraform output -raw destination_bucket_name)/tidb/" --recursive
```

- Log task Airflow trên S3:

```bash
aws s3 ls "s3://$(terraform -chdir=airflow/terraform output -raw logs_bucket_name)/logs/dag_id=airbyte_sync/" --recursive
```

## 5. Dremio đọc kết quả (tùy chọn)

Dremio cần quyền đọc bucket destination: thêm tên bucket vào `s3_read_bucket_names` của `dremio/` và `terraform apply`. Trong Dremio: Add Source → Amazon S3 (EC2 Metadata), format CSV, `SELECT * FROM ...`. Hoặc truy vấn thẳng `lab.orders` qua source MySQL của TiDB lab.

## 6. Kiểm tra tình huống lỗi

| Tình huống | Cách làm | Kỳ vọng |
|---|---|---|
| Retry không trùng sync | Clear task `trigger_sync` khi job đang chạy | Log “reusing job …”, không có job thứ hai |
| Thiếu Connection ID | Xóa Variable, trigger | `trigger_sync` fail ngay với hướng dẫn |
| Sai credential | Đổi mật khẩu Airbyte (`abctl local credentials --password`) không cập nhật client → hoặc sửa SSM sai | `check_airbyte` fail (401) |
| Hết thời gian | Đặt timeout sensor nhỏ (sửa DAG) với sync dài | Sensor fail, callback hủy job |
| Airbyte tắt | `python3 scripts/lab.py stop` trong airbyte giữa chừng | Sensor fail; lần sau tái sử dụng/khởi chạy lại |
