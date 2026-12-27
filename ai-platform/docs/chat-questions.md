# Câu hỏi mẫu để thử chat sau khi chạy mới

Dùng file này mỗi khi dựng lại stack với database trống. Hỏi lần lượt từ trên xuống, vì các câu tra cứu cần dữ liệu do bước 1 nạp vào.

## Chuẩn bị

Chạy trong thư mục `ai-platform` (lần đầu cần `.env` và `web` đã build, xem [README](../README.md#chạy-local)):

```bash
docker compose up -d --build
```

Mở http://localhost:8080 và nhập một user id. Dùng cùng user id cho cả lượt thử, vì job và báo cáo chỉ hiện với người tạo.

Với `LLM_PROVIDER=fake`, câu trả lời có dạng `[fake] Bạn hỏi: ...` kèm dữ liệu tra được. Với Bedrock, cùng dữ liệu đó được diễn đạt tự nhiên hơn.

## Bước 1: nạp dữ liệu

Mỗi câu hiện một thẻ, bấm **Xác nhận** thì job mới được tạo. Chờ job chuyển sang `succeeded` trong bảng Jobs rồi hỏi tiếp.

| # | Câu hỏi | Kết quả mong đợi |
| --- | --- | --- |
| 1 | `đồng bộ sản phẩm` | Job `catalog_sync`, nạp 4 sản phẩm mẫu |
| 2 | `đồng bộ vận chuyển` | Job `tracking_ingest`, nạp 5 sự kiện của 2 vận đơn |
| 3 | `tạo báo cáo 7 ngày` | Job `generate_report`; chạy sau câu 1 và 2 để báo cáo đủ số liệu |

## Bước 2: tra cứu

Các câu này trả lời ngay, không cần xác nhận.

| # | Câu hỏi | Kết quả mong đợi với dữ liệu mẫu |
| --- | --- | --- |
| 4 | `trạng thái job của tôi` | 3 job vừa tạo và trạng thái |
| 5 | `danh sách sản phẩm` | 4 sản phẩm, 1 hết hàng |
| 6 | `sản phẩm nào hết hàng?` | Chỉ có `CAP-NAVY` |
| 7 | `MUG-LOGO còn hàng không?` | Giá 12.50, tồn kho 120 |
| 8 | `trạng thái vận đơn` | `SHP-1001` là `delivered`, `SHP-1002` là `in_transit` |
| 9 | `đơn SHP-1001 ở đâu?` | Đã giao tại Melbourne, kèm 3 mốc lịch sử |
| 10 | `xem báo cáo` | Báo cáo 7 ngày: 4 SKU, 1 hết hàng, 2 vận đơn |
| 11 | `kết quả báo cáo <8 ký tự đầu của job id>` | Đúng báo cáo đó; lấy id từ câu 4 |

## Bước 3: các trường hợp khác

| # | Câu hỏi | Kết quả mong đợi |
| --- | --- | --- |
| 12 | `tạo báo cáo`, rồi bấm hủy | Báo đã hủy, không có job mới |
| 13 | `đơn SHP-9999 ở đâu?` | Không tìm thấy vận đơn |
| 14 | `xin chào` | Chat thường, không tra dữ liệu |
| 15 | `xem báo cáo` với user id khác | Chưa có báo cáo nào |

## Lệnh `/`

Gõ `/` trong ô chat để hiện menu, dùng `↑` `↓` rồi `Tab` hoặc `Enter` để chọn, `Esc` để đóng. Chọn lệnh chỉ điền vào ô nhập; bấm `Enter` lần nữa để gửi. Lệnh gọi thẳng tool, không qua dò từ khóa.

| Lệnh | Tương đương | Xác nhận |
| --- | --- | --- |
| `/san-pham [mã, tên hoặc hết hàng]` | Câu 5, 6, 7 | không |
| `/van-don [mã SHP-...]` | Câu 8, 9 | không |
| `/bao-cao [id báo cáo]` | Câu 10, 11 | không |
| `/job` | Câu 4 | không |
| `/tao-bao-cao [số ngày 1-90]` | Câu 3, mặc định 7 ngày | có |
| `/dong-bo-san-pham` | Câu 1 | có |
| `/dong-bo-van-don` | Câu 2 | có |
| `/tro-giup` | Liệt kê các lệnh | không |

Lệnh lạ hoặc tham số sai chỉ trả về hướng dẫn, không tạo job. Lệnh tạo job có worker đang tắt sẽ không hiện trong menu.

## Khi kết quả không như mong đợi

- **"Chưa có dữ liệu sản phẩm" hoặc "Chưa có dữ liệu vận đơn":** job ở bước 1 chưa chạy xong hoặc chưa được xác nhận.
- **"is not enabled in this environment":** worker tương ứng đang tắt. File cấu hình mẫu cho dev trên AWS tắt `catalog` và `tracking`; đặt `enabled = true` trong `consumers`.
- **`migrate` báo `password authentication failed for user "postgres"`:** `POSTGRES_PASSWORD` trong `.env` khác mật khẩu đã lưu trong volume cũ. Lệnh sau đặt lại mật khẩu theo `.env` và giữ nguyên dữ liệu; chạy xong thì chạy lại `docker compose up -d`:

  ```bash
  docker compose exec -T postgres sh -c "echo \"ALTER USER postgres PASSWORD :'pw'\" | psql -U postgres -v pw=\"\$POSTGRES_PASSWORD\""
  ```

- **Câu hỏi bị hiểu sai ý:** hành động được chọn theo từ khóa trong `classify` ở [graph.py](../app/src/aiplatform/graph.py). Ví dụ `báo cáo 7 ngày` là tạo mới, còn `xem báo cáo 7 ngày` là đọc báo cáo cũ.
