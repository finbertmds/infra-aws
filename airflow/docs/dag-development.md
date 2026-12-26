# Phát triển và vận hành DAG

## Deploy DAG

Nguồn DAG là `s3://<dags_bucket>/dags/`; node đồng bộ về `/airflow-data/dags` mỗi phút (`aws s3 sync --delete`) và khi start. Dag-processor nhận file mới sau đó.

```bash
bucket="$(terraform -chdir=terraform output -raw dags_bucket_name)"
```

```bash
aws s3 cp my_dag.py "s3://$bucket/dags/my_dag.py"
```

DAG mẫu trong `dags/` do Terraform upload (`aws_s3_object.dag`). File chỉ đặt trên node (không có trong S3) sẽ bị xóa ở lần sync tiếp theo. Module dùng chung để trong thư mục con và liệt kê trong `.airflowignore` (như `lab_common/`).

Quy ước (Airflow 3): `from airflow.sdk import DAG, task, Variable`; `schedule=` (không `schedule_interval`); operator chuẩn từ `airflow.providers.standard`; `is_paused_upon_creation=True`; không đọc Variable/Connection ở top-level.

## Connection `airbyte_default`

Tự động: khi `airbyte_api_url` và `airbyte_credentials_parameter_prefix` được đặt, mỗi lần start node đọc client-id/client-secret từ SSM và đặt biến môi trường `AIRFLOW_CONN_AIRBYTE_DEFAULT` (không hiện trong UI; `airflow connections get airbyte_default` trong container thấy được). Nếu Airbyte cài xong sau Airflow: `python3 scripts/lab.py configure`.

Thủ công (Admin → Connections → +):

| Trường | Giá trị |
|---|---|
| Connection Id | `airbyte_default` |
| Connection Type | Airbyte |
| Server URL (host) | `http://<airbyte-private-ip>:8000/api/public/v1` |
| Token URL (schema) | `/api/public/v1/applications/token` |
| Client ID / Client Secret | từ `/airbyte-lab/<name>/credentials/client-id`, `client-secret` |

Nếu Airbyte chạy với `auth_enabled = false`: để trống Token URL, Client ID và Client Secret (Terraform: bỏ `airbyte_credentials_parameter_prefix`). Airbyte không có endpoint cấp token ở chế độ này.

Biến môi trường có ưu tiên cao hơn connection trong DB khi trùng id.

## Variables cho DAG mẫu

| Key | Bắt buộc | Ví dụ |
|---|---|---|
| `airbyte_sync_connection_id` | Có | UUID connection Airbyte |
| `airbyte_sync_validation_s3_uri` | Không | `s3://airbyte-lab-destination-<acct>-ap-northeast-1/tidb/` (bucket phải nằm trong `validation_s3_bucket_names`) |

## Trigger DAG

UI: unpause → Trigger. CLI trong container:

```bash
sudo docker compose --project-directory /airflow-data/compose --env-file /airflow-data/compose/.env exec airflow-scheduler airflow dags trigger airbyte_sync
```

REST API qua tunnel (token từ `/auth/token`, mật khẩu admin từ SSM):

```bash
pw="$(aws ssm get-parameter --name /airflow-lab/airflow-lab/secrets/admin-password --with-decryption --query Parameter.Value --output text)"
```

```bash
tok="$(printf '%s' "$pw" | jq -Rs '{username: "admin", password: .}' | curl -fsS -H 'Content-Type: application/json' --data @- http://localhost:8080/auth/token | jq -r .access_token)"
```

```bash
curl -fsS -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' --data '{"logical_date": null}' http://localhost:8080/api/v2/dags/airbyte_sync/dagRuns | jq .
```

## Log task và scheduler

- UI: DAG → Run → Task → Logs (đọc từ S3 khi remote logging bật).
- S3: `aws s3 ls s3://<logs_bucket>/logs/ --recursive`.
- Node: `python3 scripts/lab.py logs` (journal unit + `docker compose logs`).
- Scheduler: `python3 scripts/lab.py health` (api-server `/api/v2/monitor/health` báo `scheduler`), hoặc `docker compose ... ps` (health của `airflow-scheduler` dùng `http://localhost:8974/health`).

## Thêm Python provider

1. Thêm `"apache-airflow-providers-xxx==<version>"` vào `extra_pip_requirements` — lấy version đúng trong `constraints-3.2.2/constraints-3.12.txt`.
2. `terraform -chdir=terraform apply` (tag image đổi theo hash requirements).
3. `python3 scripts/lab.py configure` → node build image mới, recreate container.

Không dùng `_PIP_ADDITIONAL_REQUIREMENTS` (chỉ cho thử nghiệm, cài lại mỗi lần start).

## DAG tích hợp mẫu `airbyte_sync`

`check_airbyte` (health API) → `trigger_sync` (tái sử dụng job đang chạy của connection, nếu không có thì `POST /jobs`) → `wait_for_sync` (`AirbyteJobSensor`, mode reschedule, poke 60 s, timeout 2 giờ, hủy job khi fail) → `validate_destination` (đếm object S3, bỏ qua nếu không cấu hình) → `publish_summary` → `end`. Không schedule, paused khi tạo, `max_active_runs=1`, mọi task có timeout. Logic gọi Airbyte nằm trong `dags/lab_common/airbyte_jobs.py`, test không cần Airflow (`tests/test_airbyte_jobs.py`).

## Test DAG cục bộ

```bash
python3 -m unittest tests.test_airbyte_jobs tests.test_dags
```

Trên Linux/WSL có Airflow 3.2 cài theo constraints, `RealAirflowImportTests` tự chạy `DagBag` để kiểm tra import.
