# Kế hoạch và kết quả kiểm tra tích hợp

Phân loại: **Static validation** · **Unit test** · **Mock integration test** · **Real AWS integration test** · **Real application end-to-end test**.

## 1. Đã chạy cục bộ (2026-12-17, Windows, Git Bash, Python 3.14, Terraform 1.17.3)

| Loại | airbyte | airflow |
|---|---|---|
| Static: `terraform fmt -check -recursive`, `init -backend=false`, `validate` | OK | OK |
| Static: `bash -n`, ShellCheck 0.12.0 (`-S style`) trên script và bootstrap đã render (`tests/render_bootstrap.py`) | OK | OK |
| Static: Compose YAML (PyYAML) — service, port, secret, image ghim, init profile | — | OK (trong `test_remote_scripts.py`) |
| Static: DAG parse (AST) + không credential/ID cứng + không dùng API Airflow 2 | — | OK |
| Mock integration: `terraform test` + `mock_provider` | 23 run | 20 run |
| Unit: lifecycle (start lập lịch trước EC2, không gia hạn, stop idempotent, fallback, khóa, lịch cũ) | OK | OK |
| Unit: ops/CLI (configure, tunnel, logs, kiểm tra tài khoản) | OK | OK |
| Mock integration: script node với binary giả (cài, start/stop, drain, persistence, credential không lộ) | OK | OK |
| Unit + mock: logic Airbyte job (trigger/reuse, cancel, S3 validate) với API giả + SDK giả | — | OK |
| Mock: cấu trúc DAG (stub Airflow) | — | OK |
| Static: tfvars mẫu chỉ dùng biến đã khai báo; lệnh `lab.py` trong tài liệu parse được | OK | OK |

Số lượng chính xác: chạy `python3 -m unittest discover -s tests -t .` và `terraform -chdir=terraform test` trong từng stack (kết quả cuối ở báo cáo tổng kết).

Không chạy được cục bộ:

- Import DAG bằng Airflow thật (`DagBag`): Airflow 3.2 không chạy trên Windows (chỉ WSL2/container) và máy không có Docker; test `RealAirflowImportTests` tự bỏ qua. Trên node, kiểm tra bằng `docker compose --project-directory /airflow-data/compose --env-file /airflow-data/compose/.env exec airflow-scheduler airflow dags list-import-errors`.
- `docker compose config`, `docker build`, `abctl local install`: cần Docker/Linux.

## 2. Real AWS integration test (chưa chạy)

| # | Kiểm tra | Cách | Tiêu chí |
|---|---|---|---|
| R1 | Apply từng stack | `terraform apply` | Không lỗi; output đủ |
| R2 | Bootstrap | `lab.py logs --bootstrap` | “bootstrap complete”; Airbyte: abctl install xong; Airflow: image build, migrate |
| R3 | Health | `lab.py status --health` | Airbyte API OK; Airflow metadatabase + scheduler healthy |
| R4 | Credential | `aws ssm get-parameter ... --with-decryption` | Có password/client-id/secret Airbyte; admin-password Airflow |
| R5 | Tự tắt | `lab.py start --duration-minutes 15` | Node `stopped` sau ~15 phút; Automation thành công |
| R6 | Persistence | Tạo connection Airbyte, Variable/Connection/DAG run Airflow → stop → start | Còn nguyên; đăng nhập bằng mật khẩu cũ; Fernet key không đổi (connection giải mã được) |
| R7 | Reboot | `sudo reboot` qua SSM | Unit tự lên lại (Airbyte: kind node được `docker start`) |
| R8 | Lịch cũ | Stop thủ công, start phiên mới trước deadline cũ | Lịch cũ không tắt phiên mới |
| R9 | Idempotent | Gọi `start`/`stop` hai lần | Không lỗi, không gia hạn |
| R11 | VPC peering | Thử từng port theo [vpc-split-migration.md, mục C](vpc-split-migration.md#c-kiểm-tra-kết-nối) | Đúng bảng OPEN/CLOSED |
| R10 | SG | `Test-NetConnection`/curl từ airflow-1 tới airbyte-1:8000 | Mở; từ Internet đóng |

## 3. Real application end-to-end (chưa chạy)

[integration-guide.md](integration-guide.md): TiDB → Airbyte → S3, trigger bởi Airflow, kiểm tra bởi Airflow và Dremio; các tình huống lỗi ở mục 6 của hướng dẫn đó.
