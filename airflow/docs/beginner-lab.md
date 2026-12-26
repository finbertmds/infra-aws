# Hướng dẫn sử dụng Airflow và lab cho người mới

## Nên thực hành gì trước?

Nếu học cả Airbyte lẫn Airflow, làm [Airbyte: Sample Data → S3](../../airbyte/docs/beginner-lab.md) trước. Sau đó thực hiện **DAG ba task → quan sát lỗi/retry → Airflow gọi Airbyte**. Nếu chỉ học Airflow, bạn có thể bắt đầu ngay bài DAG độc lập dưới đây, không cần bật Airbyte.

Airflow điều phối thứ tự chạy, theo dõi trạng thái và thử lại task. Trong bài tích hợp, Airbyte đảm nhiệm chuyển dữ liệu; Airflow gọi sync và chờ kết quả.

| Khái niệm | Cách quan sát trong bài |
|---|---|
| DAG | Sơ đồ các task và quan hệ phụ thuộc |
| Task | Một bước Python: đọc, tính tổng, báo cáo |
| DAG run | Một lần chạy toàn bộ workflow |
| Task instance | Một task trong một DAG run cụ thể |
| XCom | Giá trị nhỏ truyền giữa task, ví dụ tổng tiền hoặc job ID |
| Retry | Tự thử lại task lỗi theo số lần và thời gian chờ |
| Connection / Variable | Cấu hình kết nối / tham số lúc chạy |

## Chuẩn bị và mở UI

Triển khai stack theo [README](../README.md) nếu chưa có. Các lệnh dùng cú pháp **zsh/bash**, chạy trực tiếp trong Terminal của macOS (hoặc Linux) từ `airflow/`; cần `python3` 3.9+. Dùng đúng AWS profile và region đã triển khai. Dành 45–60 phút cho DAG cơ bản, thêm một phiên riêng cho tích hợp.

> Ví dụ dùng API của Airflow 3.2.2 mà repository đang cấu hình. Chưa kiểm chứng trên Airflow thật/AWS; các bước dưới đây là quy trình thực hành để xác nhận end-to-end.

```bash
python3 scripts/lab.py start
python3 scripts/lab.py status --health
```

Chờ health thành công; lần đầu có thể cần xem `python3 scripts/lab.py logs --bootstrap`. Ở terminal riêng, cũng tại `airflow/`:

```bash
python3 scripts/lab.py tunnel
```

Giữ tunnel mở, vào `http://localhost:8080`, user `admin`. Lấy mật khẩu theo [README](../README.md#lấy-thông-tin-đăng-nhập-ban-đầu-an-toàn).

## Lab 1: DAG độc lập ba task

### Bước 1 — Viết DAG

Tạo file **`airflow/dags/beginner_orders.py`** (đường dẫn từ gốc repository) với nội dung dưới đây. Pipeline dùng ba đơn hàng giả lập, chỉ báo cáo kết quả vào log.

```python
from datetime import timedelta
import logging

import pendulum
from airflow.sdk import DAG, task


with DAG(
    dag_id="beginner_orders",
    schedule=None,
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    catchup=False,
    is_paused_upon_creation=True,
    max_active_runs=1,
    default_args={
        "retries": 1,
        "retry_delay": timedelta(seconds=30),
        "execution_timeout": timedelta(minutes=2),
    },
    tags=["lab", "beginner"],
) as dag:

    @task
    def extract() -> list[dict]:
        return [
            {"id": 1, "amount": 100},
            {"id": 2, "amount": 200},
            {"id": 3, "amount": 50},
        ]

    @task
    def transform(orders: list[dict]) -> dict:
        if any(order["amount"] < 0 for order in orders):
            raise ValueError("Order amount must be non-negative")
        return {
            "order_count": len(orders),
            "total_amount": sum(order["amount"] for order in orders),
        }

    @task
    def report(summary: dict) -> None:
        logging.info("Order summary: %s", summary)

    report(transform(extract()))
```

Quan hệ `extract → transform → report` được tạo qua lời gọi hàm TaskFlow. Giá trị trả về truyền qua XCom; chỉ dùng dữ liệu nhỏ trong bài. Khi dữ liệu lớn, lưu S3 và truyền URI. Tham khảo [TaskFlow của Airflow 3.2.2](https://airflow.apache.org/docs/apache-airflow/3.2.2/tutorial/taskflow.html).

### Bước 2 — Upload DAG lên S3

Từ thư mục `airflow/`:

```bash
bucket="$(terraform -chdir=terraform output -raw dags_bucket_name)"
aws s3 cp ./dags/beginner_orders.py "s3://$bucket/dags/beginner_orders.py"
```

Node đồng bộ DAG từ S3 khoảng mỗi phút; đợi thêm thời gian dag-processor nhận file. Không cần `configure` cho việc sửa/upload DAG. Không chép chỉ lên ổ local của EC2 vì lần sync sau có thể xóa file.

### Bước 3 — Chạy và đọc kết quả

1. Tìm `beginner_orders` trong UI, bật DAG (unpause), chọn **Trigger**.
2. Mở DAG run mới; xem Graph và thứ tự ba task.
3. Mở log task `report`: kỳ vọng `order_count = 3`, `total_amount = 350`.
4. Xem XCom/giá trị trả về của `extract` và `transform` trong chi tiết task.
5. Trigger lần hai: có DAG run mới, kết quả vẫn là 350.

`schedule=None` nghĩa là chỉ chạy khi được trigger. Bật DAG không tự tạo lịch định kỳ.

**Đạt bài:** ba task thành công và giải thích được dữ liệu đi từ `extract` đến `report` như thế nào.

## Lab 2: cố ý gây lỗi và quan sát retry

1. Trong `extract`, đổi đơn hàng `id=3` từ `50` thành `-50`.
2. Upload lại bằng lệnh ở Lab 1. Đợi UI nhận phiên bản DAG mới rồi **trigger một DAG run mới**.
3. Quan sát `extract` thành công, `transform` lỗi và chuyển `up_for_retry`, chờ 30 giây rồi thử lại. Sau khi hết retry, task thành `failed`; `report` không chạy và thường là `upstream_failed`.
4. Mở log `transform`, tìm `Order amount must be non-negative` và xem các lần thử. Retry chạy lại với dữ liệu sai nên lỗi không tự hết.
5. Sửa lại `50`, upload, đợi phiên bản mới và trigger run mới. Kỳ vọng cả ba task thành công.

**Đạt bài:** phân biệt lỗi dữ liệu cần sửa với lỗi tạm thời có thể hết khi retry. Giữ run lỗi làm bằng chứng quan sát; không đánh dấu success thủ công để bỏ qua lỗi.

## Lab 3: Airflow điều khiển Airbyte

Chỉ làm khi hai lab trên và sync Airbyte thủ công đã thành công. Không cần TiDB/Dremio cho bài này.

### Bước 1 — Cho hai node kết nối được với nhau

Hai stack mặc định tạo VPC riêng. Tunnel `localhost` chỉ phục vụ máy bạn; Airflow trên EC2 phải dùng **private IP** của Airbyte trong mạng có route tới nhau. Cách đơn giản cho lab mới là đặt Airflow trong subnet Airbyte ngay **trước lần apply Airflow đầu tiên**.

Từ `airflow/`, lấy các giá trị:

```bash
terraform -chdir=../airbyte/terraform output -raw subnet_id
terraform -chdir=../airbyte/terraform output -raw security_group_id
terraform -chdir=../airbyte/terraform output -raw airbyte_api_url
terraform -chdir=../airbyte/terraform output -raw credentials_parameter_prefix
terraform -chdir=../airbyte/terraform output -raw destination_bucket_name
```

Điền output tương ứng vào `airflow/terraform/lab.auto.tfvars` (cùng account/region với Airbyte):

```hcl
existing_subnet_id                   = "<Airbyte subnet_id>"
airbyte_security_group_id            = "<Airbyte security_group_id>"
airbyte_api_url                      = "<Airbyte airbyte_api_url>"
airbyte_credentials_parameter_prefix = "<Airbyte credentials_parameter_prefix>"
validation_s3_bucket_names           = ["<Airbyte destination_bucket_name>"]
```

Nếu Airflow bật `enable_public_https`, thêm một dải trống **trong VPC Airbyte** cho subnet ALB thứ hai. Mặc định `10.45.2.0/24` thuộc VPC riêng của Airflow nên apply sẽ báo `alb_subnet_cidr must be inside the existing lab VPC`. Với VPC Airbyte mặc định, `10.44.1.0/24` là subnet node và `10.44.2.0/24` là ALB của Airbyte:

```hcl
https_alb_subnet_cidr = "10.44.3.0/24"
```

Nếu Airbyte đặt `auth_enabled = false`, **bỏ dòng** `airbyte_credentials_parameter_prefix`: Airbyte khi đó không có endpoint cấp token và `trigger_sync` sẽ lỗi `404 from token endpoint`. Bật lại auth thì thêm lại dòng này.

Không chép dấu `<...>` nguyên vào cấu hình. Các biến này cho phép Terraform tạo rule SG, cấp quyền đọc credential SSM và đọc S3. Không cần mở ingress ra Internet.

Nếu Airflow đã triển khai để làm Lab 1, xem kỹ plan: chuyển subnet/VPC có thể thay EC2 và tài nguyên mạng. Sao lưu dữ liệu cần giữ theo README trước khi áp dụng; nếu hai stack đã dùng chung subnet thì giữ cấu hình mạng hiện có. Có thể dùng subnet TiDB chung theo [hướng dẫn triển khai nền tảng](../../data-platform-docs/deployment-guide.md).

```bash
terraform -chdir=terraform plan -out=lab.tfplan
terraform -chdir=terraform apply lab.tfplan
python3 scripts/lab.py start
python3 scripts/lab.py configure
python3 scripts/lab.py health
```

Airbyte phải cài xong và có credential SSM trước `configure`. Chạy `configure` khi không có task đang chạy. Connection `airbyte_default` được tạo bằng biến môi trường nên có thể không hiện trong UI.

### Bước 2 — Kiểm tra kết nối và đặt Variables

1. Bật Airbyte bằng CLI từ thư mục `airbyte/`; giữ cả hai node chạy trong suốt bài.
2. Trong Airflow, trigger DAG có sẵn `lab_health_check`. Task `check_airbyte_connection` phải **success**; nếu skipped thì chưa chứng minh được kết nối.
3. Trong Airbyte, giữ schedule của `beginner_sample_to_s3` là **Manual**, lấy **Connection ID** từ URL connection. Đây là UUID của connection Airbyte, khác với tên `airbyte_default` trong Airflow.
4. Trong mục quản trị **Variables** của Airflow, tạo:

| Key | Value |
|---|---|
| `airbyte_sync_connection_id` | UUID connection vừa lấy |
| `airbyte_sync_validation_s3_uri` | `s3://<destination_bucket_name>/beginner/full-refresh/` |

### Bước 3 — Trigger và đối chiếu

Bật và trigger DAG có sẵn **`airbyte_sync`**. Theo dõi:

```text
check_airbyte → trigger_sync → wait_for_sync
             → validate_destination → publish_summary → end
```

- `trigger_sync`: XCom trả về Airbyte job ID.
- `wait_for_sync`: chờ job kết thúc; trạng thái reschedule trong lúc chờ là bình thường.
- Airbyte Job history: có đúng job ID đó và trạng thái thành công.
- `validate_destination`: thấy ít nhất một object ở prefix đã cấu hình; bài này cần task success, không skipped.

Task kiểm tra S3 hiện chỉ xác nhận prefix có object; nó chưa xác nhận số dòng hoặc độ mới của file. Đối chiếu thêm job ID, thời gian sync và dữ liệu S3. Kết quả không chứng minh rằng Airflow đã kiểm tra chất lượng dữ liệu đầy đủ.

**Đạt bài:** một DAG run gọi được sync, chờ thành công và đối chiếu đúng job trên hai UI. Chi tiết kỹ thuật: [dag-development.md](dag-development.md).

## Lỗi thường gặp và kết thúc phiên

| Hiện tượng | Kiểm tra đầu tiên |
|---|---|
| Không thấy DAG mới | Đúng bucket/prefix `dags/`, chờ sync, xem import errors/log dag-processor |
| Task queued lâu | `python3 scripts/lab.py health`, worker/Redis và log service |
| Airbyte connection lỗi | Private URL, cùng mạng/route, rule SG 8000, credential SSM |
| `trigger_sync` lỗi | Variable phải là UUID connection Airbyte |
| `404 from token endpoint` | Airbyte `auth_enabled = false`: bỏ `airbyte_credentials_parameter_prefix`, apply rồi `configure`. Nếu auth đang bật: credential SSM là của bản cài Airbyte cũ |
| S3 AccessDenied hoặc không có object | IAM `validation_s3_bucket_names`, đúng URI/prefix |

Khi DAG/job kết thúc, dừng Airflow trước; sau đó dừng Airbyte từ thư mục của nó:

Tại `airflow/`:

```bash
python3 scripts/lab.py stop
python3 scripts/lab.py status
```

Chuyển sang `airbyte/`:

```bash
cd ../airbyte
python3 scripts/lab.py stop
python3 scripts/lab.py status
```

Nếu chỉ làm DAG độc lập, chỉ dừng Airflow. Đóng từng tunnel bằng `Ctrl+C`; EBS và S3 vẫn tính phí khi node dừng. Muốn xóa toàn bộ, theo phần destroy trong README: **Airflow trước Airbyte**. Để gỡ riêng DAG tự viết, pause và chờ run kết thúc, xóa cả file `dags/beginner_orders.py` ở local và object `dags/beginner_orders.py` trên bucket DAG; chỉ xóa trên EC2 sẽ bị S3 sync đưa trở lại.
