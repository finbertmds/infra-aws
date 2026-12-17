# Kiến trúc tích hợp và phân tích luồng dữ liệu

Sơ đồ tổng thể, data flow, control flow, network: [MASTER_PLAN.md §2-§5](MASTER_PLAN.md#2-overall-architecture). Tài liệu này phân tích từng lớp theo tài liệu gốc và nêu rõ cái gì **không** kết nối với nhau.

## 1. Các lớp

| Lớp | Thành phần (tài liệu) | Lab | Nguồn |
|---|---|---|---|
| Data source | SaaS / RDBMS / file; trong test DEV: TiDB, S3, MySQL | Cấu hình trên Airbyte UI | HLD F-03; レポート `6.` |
| Ingestion | Airbyte Worker (connector) | `airbyte/` | HLD §6 |
| Orchestration | Airflow Scheduler/Worker | `airflow/` | HLD §5 |
| Storage | TiDB (HTAP), S3 destination, S3 state/logs, S3 DAG/logs | `tidb/`, bucket của từng stack | HLD §4.3 |
| Query | TiDB SQL (F-06/F-07), Dremio (PoC) | `tidb/`, `dremio/` | HLD §3.1; PoC |
| Visualization | “在庫・売上ダッシュボード” (không nêu công cụ) | Ngoài phạm vi | PoC `1.目的・範囲` D8; HLD §1.2 (dashboard ngoài phạm vi) |

## 2. Luồng theo 12 bước của HLD §8.1 và ánh xạ lab

| # | Bước (HLD) | Thành phần lab | Luồng | Ghi chú |
|---|---|---|---|---|
| 1 | Đăng ký DAG | `aws s3 cp` → bucket dags → timer sync | Điều khiển | Terraform upload DAG mẫu |
| 2 | Airflow đọc/ghi meta DB | Postgres container | Nội bộ | |
| 3 | Scheduler đọc lịch | scheduler | Nội bộ | DAG mẫu `schedule=None` |
| 4 | Tạo worker | Celery worker (cố định 1) | Nội bộ | Không KEDA |
| 5 | Gọi API sync | DAG `airbyte_sync` → `:8000/api/public/v1/jobs` | **Điều khiển** | OAuth client credentials |
| 6-8 | Lưu job, đọc job, tạo worker | Airbyte server, Temporal, workload-launcher (kind) | Nội bộ | Postgres nội bộ |
| 9 | Airflow sync DAG/log S3 | timer sync, remote logging | Điều khiển | |
| 10 | Airbyte ghi log/state S3 | `global.storage.type=s3` | Dữ liệu vận hành | |
| 11 | Đọc nguồn | connector pod | **Dữ liệu** | |
| 12 | Ghi đích TiDB/S3 | connector pod → TiDB :4000 / S3 | **Dữ liệu** | |

Không có trong tài liệu và không được giả định: Airflow đọc/ghi dữ liệu nghiệp vụ trực tiếp; Airflow điều khiển Dremio; Dremio ghi dữ liệu; Airbyte đọc từ Dremio. Các rule SG Airflow → TiDB/Dremio chỉ là tùy chọn cho DAG tương lai.

## 3. Giao thức, port, xác thực, trách nhiệm lập lịch

| Kết nối | Protocol / port | Xác thực | Ai chủ động |
|---|---|---|---|
| Airflow → Airbyte | HTTP 8000, `/api/public/v1` (`/applications/token`, `/health`, `/jobs`, `/jobs/{id}`) | Client ID/Secret (OAuth client credentials, token 15 phút) do `abctl local credentials` sinh, lưu SSM | Airflow (lập lịch) |
| Airbyte → TiDB | MySQL 4000 | User TiDB tạo riêng cho Airbyte, mật khẩu nhập trên Airbyte UI (lưu mã hóa trong DB Airbyte) | Airbyte (theo job) |
| Airbyte → S3 | HTTPS 443 | Instance profile (IMDSv2) | Airbyte |
| Airflow → S3 | HTTPS 443 | Instance profile (`aws_default`) | Airflow |
| Dremio → TiDB / S3 | MySQL 4000 / HTTPS | User TiDB riêng / instance profile | Người dùng Dremio |
| Người vận hành → UI | SSM port forwarding | IAM (+ MFA theo `iam-mfa/`), rồi login ứng dụng | Người |

Trách nhiệm lập lịch: **chỉ Airflow** lập lịch sync (Airbyte connection để “Manual” khi do Airflow điều khiển, tránh chạy hai lần). Lab không bật lịch nào mặc định (DAG paused, `schedule=None`).

## 4. Kiến trúc từng stack

- Airbyte: [../airbyte/docs/architecture.md](../airbyte/docs/architecture.md)
- Airflow: [../airflow/docs/architecture.md](../airflow/docs/architecture.md)
- Dremio: [../dremio/docs/architecture.md](../dremio/docs/architecture.md)
- TiDB: [../tidb/infra.md](../tidb/infra.md)

## 5. So sánh phương án triển khai (Option A/B/C)

| Tiêu chí | **A. Airbyte 1 EC2 + Airflow 1 EC2 riêng** | B. Chung 1 EC2 | C. Managed (MWAA + EKS/Helm) |
|---|---|---|---|
| Chi phí 4h×20 ngày (Sydney) | $32.8 + $16.3 = **$49.1** | m6i.2xlarge ≈ $45 | MWAA tính phí theo giờ suốt thời gian môi trường tồn tại (không stop được) + EKS control plane $73/tháng (theo file chi phí gốc) + node → nhiều trăm USD/tháng (giá MWAA Sydney chưa tra cứu) |
| CPU/RAM | 4/16 + 2/8, tách bạch | 8/32 chung | Theo dịch vụ |
| Tranh chấp tài nguyên | Không (sync job không lấn scheduler) | Có: connector pod của kind ăn RAM của Airflow | Không |
| Cô lập | Tốt (SG, IAM, tag riêng) | Kém (một role cho cả hai) | Tốt |
| Persistence | EBS riêng mỗi stack | Một EBS | Managed |
| Vận hành | 2 stack giống TiDB/Dremio | 1 stack nhưng bootstrap phức tạp | Cao (EKS) / MWAA không stop được |
| Start/stop độc lập | Có | Không | MWAA không stop; EKS control plane tính tiền liên tục |
| Bảo mật | Không ingress, rule SG→SG | Như A nhưng chung role | Tốt nhưng cần NAT/endpoint |
| Mở rộng | Đổi instance type từng stack | Giới hạn 1 máy | Tốt nhất |
| Hợp tài liệu | Tách Airflow/Airbyte như HLD (2 tài khoản/2 VPC) | Trái nguyên tắc tách của HLD | Giống DEV (EKS) |

Chọn **A**: đúng nguyên tắc tách hệ thống của HLD, start/stop độc lập, chi phí gần B, và dùng chung toàn bộ pattern vận hành của TiDB/Dremio. Chi tiết lựa chọn trong từng stack: `airbyte/PLAN.md` §5, `airflow/PLAN.md` §5.
