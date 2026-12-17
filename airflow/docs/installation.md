# Cài đặt Airflow trên node (bootstrap)

| # | Bước | Ở đâu | Idempotent |
|---|---|---|---|
| 1 | Hostname, first-boot guard | user data (first-boot) | — |
| 2 | SSM agent | bootstrap | Có |
| 3 | Mount `/airflow-data` (format xfs chỉ khi trống, fstab UUID `nofail`) | bootstrap | Có |
| 4 | `daemon.json` data-root `/airflow-data/docker`, drop-in `RequiresMountsFor`, `dnf install docker` | bootstrap | Có |
| 5 | Docker Compose plugin v5.8.1 từ GitHub, kiểm tra sha256 | bootstrap | Có (chỉ khi version khác) |
| 6 | Ghi `compose/docker-compose.yaml`, `compose/.env` (không secret), `compose/image/{Dockerfile,requirements.txt}`, `airflow-lab-services`, unit `airflow-lab.service`, timer `airflow-lab-dag-sync.timer` | bootstrap | Có |
| 7 | First-boot: `systemctl start --no-block airflow-lab`; configure: `airflow-lab-services up` nếu unit chạy | bootstrap | Có |
| 8 | `up`: thư mục + chown 50000; **secrets**: file 0600 có → dùng; không có → lấy từ SSM; không có → sinh (`openssl rand`) rồi chép SSM | services | Có (không bao giờ sinh lại) |
| 9 | Ghi `secrets/airflow.env` (Fernet, JWT, API secret, DB URL, admin password, `AIRFLOW_CONN_AIRBYTE_DEFAULT` từ SSM Airbyte) và `secrets/postgres.env` | services | Có |
| 10 | Build `airflow-lab:3.2.2-<hash>` (base image digest + `pip install apache-airflow==3.2.2 -r requirements.txt --constraint …`) nếu chưa có | services | Có |
| 11 | Sync DAG từ S3 | services | Có |
| 12 | `docker compose run --rm airflow-init` (`airflow db migrate`, tạo `admin` **chỉ khi chưa có**) — một lần cho mỗi version (marker `state/db-migrated-<version>`) | services | Có |
| 13 | `docker compose up -d`; chờ `/api/v2/monitor/health` báo metadatabase + scheduler healthy | services | Có |

Thứ tự phụ thuộc: Docker chỉ chạy khi `/airflow-data` đã mount; Postgres/Redis healthy trước các service Airflow (`depends_on: service_healthy`); migrate trước `up`.

## Đảm bảo khi reboot / stop-start

| Yêu cầu | Cơ chế |
|---|---|
| Không init lại DB | Marker theo version; `db migrate` idempotent |
| Không mất DAG | DAG trong S3 + bản sao EBS |
| Không mất Connection/Variable/DAG run | Postgres trên EBS |
| Không đổi encryption key | Fernet key trong file 0600 trên EBS + SSM; không sinh lại |
| Không reset admin | init chỉ tạo khi user chưa tồn tại |
| Chỉ một scheduler | Compose có đúng một service scheduler, không `replicas` |
| Service chỉ chạy khi DB/volume sẵn sàng | `RequiresMountsFor`, `depends_on: service_healthy`, `airflow-lab-services` từ chối chạy khi `/airflow-data` chưa mount |

## Nâng cấp Airflow

Không trộn 2.x/3.x. Đổi đồng thời `airflow_version`, `airflow_image` (tag + digest mới), `extra_pip_requirements` (theo constraints mới); `terraform apply`; snapshot; `lab.py start`; `lab.py configure` → build image mới, marker version mới → `db migrate` → recreate.
