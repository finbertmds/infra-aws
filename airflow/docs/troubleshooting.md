# Xử lý sự cố — Airflow lab

Chạy từ `airflow/`.

```bash
python3 scripts/lab.py status --health
```

```bash
python3 scripts/lab.py logs --bootstrap
```

```bash
aws ssm start-session --target "$(terraform -chdir=terraform output -raw instance_id)"
```

Trên node (đặt alias cho gọn):

```bash
alias dc='sudo docker compose --project-directory /airflow-data/compose --env-file /airflow-data/compose/.env'
```

`dc ps`, `dc logs --tail 200 airflow-scheduler`, `dc exec airflow-scheduler airflow dags list-import-errors`, `sudo journalctl -u airflow-lab -n 200`, `sudo systemctl status airflow-lab-dag-sync.timer`.

| Triệu chứng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `start` báo chưa cài | Lần đầu đang build image / migrate | Chờ 10-15 phút, `start` lại |
| `image build failed` | PyPI/GitHub không truy cập được; version provider không khớp constraints | Kiểm tra egress; lấy version từ constraints file |
| `airflow-init failed` | Postgres chưa healthy; mật khẩu DB không khớp volume cũ (secret bị sinh lại vì mất cả file lẫn SSM) | `dc logs postgres`; khôi phục secret từ SSM/snapshot |
| UI báo lỗi giải mã Connection/Variable | Fernet key đổi | Khôi phục `fernet-key` đúng từ SSM (`/airflow-lab/<name>/secrets/fernet-key`) |
| DAG không xuất hiện | Chưa sync (≤ 1 phút), import error, `.airflowignore` | `sudo /usr/local/bin/airflow-lab-services sync-dags`; `dags list-import-errors` |
| `check_airbyte` lỗi 401/404 | Client sai; URL thiếu `/api/public/v1`; token URL sai | Xem `docs/dag-development.md`; `lab.py configure` sau khi Airbyte cài xong |
| `check_airbyte` timeout | Chưa peering, thiếu rule 8000, Airbyte tắt | `terraform output links` của `data-platform-network/` phải có `airflow-airbyte`; bật Airbyte |
| Log task không thấy trên S3 | IMDS hop / IAM / bucket | Hop limit 2; role `airflow-lab-node`; `aws s3 ls s3://<logs>/logs/` |
| Health `scheduler: unhealthy` | Scheduler chết / thiếu RAM | `dc logs airflow-scheduler`; tăng instance |
| Đầy đĩa | Image cũ, log | `sudo docker image prune`; tăng `data_volume_gb` + `xfs_growfs /airflow-data` |

## Đặt lại DB (mất dữ liệu)

Chỉ khi chấp nhận mất toàn bộ metadata: dừng stack, xóa `/airflow-data/postgres/*` và `/airflow-data/state/db-migrated-*`, rồi `lab.py start`. Secret giữ nguyên.
