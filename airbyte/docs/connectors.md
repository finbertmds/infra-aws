# Source, Destination, Connection và API

Mở UI: `python3 scripts/lab.py tunnel` → `http://localhost:8000`. Connector version theo registry Airbyte (đọc 2026-12-17): `source-tidb` 0.3.5 (community), `source-mysql` 3.53.13 (certified), `destination-s3` 1.10.2 (certified), `destination-mysql` 1.1.4 (community). **Không có `destination-tidb`** trong registry hiện tại.

## Source TiDB (hoặc MySQL)

| Trường | Giá trị lab |
|---|---|
| Connector | TiDB (`airbyte/source-tidb`) — hoặc MySQL nếu cần tính năng của connector certified |
| Host | `tidb.data-platform.internal` (chung VPC hoặc tắt DNS: private IP `tidb-1`, `terraform -chdir=../tidb/terraform output nodes`) |
| Port | 4000 (TiDB) hoặc 6000 nếu dùng TiProxy |
| Database / user | DB nguồn; user chỉ `SELECT` do bạn tạo, ví dụ `'airbyte'@'10.44.%'` |
| SSL | Tắt trong lab (TiDB lab không bật TLS); bật khi kết nối TiDB thật |

Mạng: link `airbyte-tidb` của stack [`data-platform-network/`](../../data-platform-network/README.md) mở port 4000 (chung VPC: `existing_subnet_id` và `tidb_security_group_id`, user `10.42.%`). Pod connector đi ra bằng IP của node.

Tương thích: TiDB nói giao thức MySQL nhưng không phải MySQL; DEV đã chạy được TiDB → S3/MySQL/TiDB (レポート `6.`). **Không mặc định** CDC chạy được: CDC của `source-mysql` cần binlog MySQL, TiDB không có binlog kiểu MySQL (TiDB dùng TiCDC). Dùng Full refresh hoặc Incremental theo cột cursor (ví dụ `updated_at`). Quyền tối thiểu: `SELECT` trên DB nguồn.

## Destination S3

| Trường | Giá trị lab |
|---|---|
| Bucket | `terraform -chdir=terraform output -raw destination_bucket_name` |
| Path | Ví dụ `tidb/` |
| Region | `ap-northeast-1` |
| Access key / secret | **Để trống**: connector dùng default credential chain → instance profile của node (IAM `s3:PutObject/GetObject/DeleteObject/ListBucket` trên bucket này) |
| Format | CSV (như luồng DEV “TiDB → CSV (S3)”) hoặc Parquet/JSONL |
| Mã hóa | Bucket mặc định SSE-S3 |

Nếu connector báo không tìm thấy credential, kiểm tra IMDS từ pod (hop limit 3 đã đặt) và IAM role `airbyte-lab-node`.

## Destination TiDB / MySQL

`destination-tidb` không có trong registry hiện tại. Có thể thử `destination-mysql` trỏ vào TiDB :4000 với user có `CREATE, INSERT, UPDATE, DELETE, DROP` trên DB đích; chưa kiểm chứng. Ở DEV, đích TiDB tạo bảng raw với `_airbyte_ab_id`, `_airbyte_emitted_at`, `_airbyte_data` (JSON) — cần bước tách JSON sau sync.

## Connection

1. Connections → New connection → chọn source, destination.
2. Chọn stream, sync mode (ví dụ Full refresh | Overwrite; Incremental | Append + cursor).
3. Schedule: **Manual** khi Airflow lập lịch (tránh hai bộ lập lịch).
4. Connection ID: trong URL `http://localhost:8000/workspaces/<ws>/connections/<connection-id>/status`.

## Manual sync và log

Connection → **Sync now**. Log: Connection → Job history → chọn job → logs (log đầy đủ lưu trên S3 bucket state/logs). Trên node: `python3 scripts/lab.py logs`.

## API authentication (public API v1)

Base URL trong VPC: `terraform -chdir=terraform output -raw airbyte_api_url` (`http://airbyte.data-platform.internal:8000/api/public/v1`); qua tunnel: `http://localhost:8000/api/public/v1`.

Token (OAuth client credentials, hết hạn sau 15 phút) — zsh/bash, cần `jq`, đọc client từ SSM mà không in ra (chạy các lệnh trong cùng một terminal):

```bash
cid="$(aws ssm get-parameter --name /airbyte-lab/airbyte-lab/credentials/client-id --with-decryption --query Parameter.Value --output text)"
```

```bash
sec="$(aws ssm get-parameter --name /airbyte-lab/airbyte-lab/credentials/client-secret --with-decryption --query Parameter.Value --output text)"
```

```bash
tok="$(printf 'grant_type=client_credentials&client_id=%s&client_secret=%s' "$cid" "$sec" | curl -fsS --data @- http://localhost:8000/api/public/v1/applications/token | jq -r .access_token)"
```

```bash
curl -fsS -H "Authorization: Bearer $tok" "http://localhost:8000/api/public/v1/jobs?connectionId=<connection-id>" | jq .
```

Endpoint dùng bởi provider/SDK (`airbyte-api` 0.53.0): `POST /jobs` (`{"connectionId": ..., "jobType": "sync"}`), `GET /jobs/{jobId}`, `GET /jobs?connectionId=&status=`, `DELETE /jobs/{jobId}`, `GET /health`. Airflow dùng cùng client (connection `airbyte_default`).
