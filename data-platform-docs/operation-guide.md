# Hướng dẫn vận hành tích hợp

Mỗi stack có cùng bộ lệnh (chạy trong thư mục stack, PowerShell):

| Việc | Lệnh |
|---|---|
| Bật (lịch tự tắt được đặt trước) | `python scripts/lab.py start` |
| Tắt | `python scripts/lab.py stop` |
| Trạng thái | `python scripts/lab.py status` (Airbyte/Airflow/Dremio: thêm `--health`) |
| UI | `python scripts/lab.py tunnel` |
| Log | `python scripts/lab.py logs` (Airbyte/Airflow/Dremio) |
| Áp thay đổi Terraform lên node | `python scripts/lab.py configure` (Airbyte/Airflow/Dremio) |

## Thứ tự start/stop

| Bước | Start | Lý do | Stop | Lý do |
|---|---|---|---|---|
| 1 | TiDB | Nguồn/đích của sync | Airflow | Ngừng lập lịch trước để không gọi Airbyte đang tắt |
| 2 | Airbyte | Airflow cần API; sync cần TiDB | Airbyte | Drain sync đang chạy (`sync_drain_seconds`) |
| 3 | Dremio | Chỉ khi cần truy vấn | Dremio | Không phụ thuộc ai |
| 4 | Airflow | Sau cùng | TiDB | Sau cùng, khi không còn sync ghi vào |

```powershell
foreach ($s in "tidb", "airbyte", "dremio", "airflow") { Push-Location $s; python scripts/lab.py start; Pop-Location }
```

```powershell
foreach ($s in "airflow", "airbyte", "dremio", "tidb") { Push-Location $s; python scripts/lab.py stop; Pop-Location }
```

Không stack nào tự bật/tắt stack khác (yêu cầu nhiệm vụ). Lệnh trên chỉ là vòng lặp tiện dụng.

## Tự tắt riêng từng stack: rủi ro và cách giảm

| Rủi ro | Hậu quả | Giảm thiểu |
|---|---|---|
| Lịch mỗi stack tính từ lúc start stack đó → TiDB start trước tắt trước | Sync đang ghi TiDB lỗi, DAG thất bại ở cuối phiên | Start theo thứ tự trên trong vài phút; dùng cùng `session_duration_minutes`; với phiên dài, start lại TiDB/Airbyte (không gia hạn) hoặc stop/start toàn bộ |
| Airbyte tắt khi DAG đang chờ | Sensor nhận lỗi API → DAG fail; `on_failure_callback` thử hủy job (có thể không tới được) | Airflow start sau cùng nên hạn tắt của nó muộn nhất: đặt `session_duration_minutes` của Airflow ngắn hơn ~30 phút (ví dụ 210) để Airflow tắt trước Airbyte/TiDB |
| Airflow tắt khi sync đang chạy | Sync tiếp tục trong Airbyte; lần chạy DAG sau tái sử dụng job đang chạy (không trùng) | Hành vi mặc định của DAG mẫu |
| Job bị gián đoạn khi Airbyte tắt | Attempt thất bại, Airbyte thử lại ở lần sync sau | `sync_drain_seconds` chờ tối đa 120 s |
| Task Airflow bị gián đoạn | Task ở trạng thái lỗi/retry | Worker warm shutdown `task_drain_seconds` 120 s; task có `retries` |

Khuyến nghị lab: đặt `session_duration_minutes` của Airflow nhỏ hơn 30 phút so với Airbyte/TiDB.

## First-boot guard

Sau `terraform apply`, mỗi node tự `shutdown -h` sau 240 phút nếu chưa từng chạy `lab.py start` (EC2 chạy ngay khi tạo nhưng chưa có lịch AWS). `start` hủy guard.

## Credential

| Bí mật | Ở đâu | Lấy (PowerShell) |
|---|---|---|
| Airbyte admin (email, password) | SSM SecureString `/airbyte-lab/<name>/credentials/password` (do node ghi) | `aws ssm get-parameter --name /airbyte-lab/airbyte-lab/credentials/password --with-decryption --query Parameter.Value --output text` |
| Airbyte API client | `/airbyte-lab/<name>/credentials/client-id`, `client-secret` | như trên |
| Airflow admin (user `admin`) | `/airflow-lab/<name>/secrets/admin-password` | như trên |
| Fernet key, JWT secret, DB password Airflow | `/airflow-lab/<name>/secrets/*` + file 0600 trên EBS | Không cần đọc; đừng thay đổi Fernet key |
| TiDB user cho Airbyte/Dremio/Airflow | Do bạn tạo; nhập trên UI tương ứng | Không lưu trong repo |

Chỉ chạy lệnh đọc secret trên máy của bạn, không dán kết quả vào ticket/chat.

## Backup và recovery

- Mọi dữ liệu ứng dụng nằm trên EBS data của từng stack. Snapshot khi stack đã stop (`aws ec2 create-snapshot --volume-id <data_volume_id>`).
- Airflow: secrets còn bản sao trong SSM; DAG còn trong S3 (versioning 30 ngày bản cũ).
- Airbyte: log/state trên S3; cấu hình connection nằm trong Postgres nội bộ (trên EBS).
- Đặt `data_volume_final_snapshot = true` trước `destroy` nếu muốn giữ.

## Dọn dẹp tham số SSM

Sau khi destroy một stack, tham số do node/CLI tạo vẫn còn:

```powershell
aws ssm get-parameters-by-path --path /airbyte-lab/airbyte-lab --recursive --query "Parameters[].Name"
```

```powershell
aws ssm delete-parameters --names "/airbyte-lab/airbyte-lab/session"
```
