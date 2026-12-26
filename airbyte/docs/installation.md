# Cài đặt Airbyte trên node (bootstrap)

## Trình tự

| # | Bước | Ở đâu | Idempotent |
|---|---|---|---|
| 1 | Hostname, first-boot guard (`shutdown -h +240`) | user data (chỉ first-boot) | — |
| 2 | Bật SSM agent (có sẵn trên AL2023) | bootstrap | Có |
| 3 | Chờ ổ `/dev/sdf` (tối đa 600 s), format xfs **chỉ khi chưa có filesystem**, fstab theo UUID `nofail`, mount `/airbyte-data` | bootstrap | Có |
| 4 | `/etc/docker/daemon.json` với `data-root=/airbyte-data/docker` (chỉ khi chưa có file), drop-in `RequiresMountsFor`, sysctl inotify cho kind | bootstrap | Có |
| 5 | `dnf install docker` nếu thiếu, bật `docker.service` | bootstrap | Có |
| 6 | Tải `abctl-v0.30.4-linux-amd64.tar.gz` từ GitHub, kiểm tra sha256, cài `/usr/local/bin/abctl` nếu khác version | bootstrap | Có |
| 7 | Ghi `values.yaml`, `/etc/airbyte-lab/airbyte.env`, `airbyte-lab-services`, unit `airbyte-lab.service` (enabled) | bootstrap | Có |
| 8 | First-boot: `systemctl start --no-block airbyte-lab.service`; configure: chạy `airbyte-lab-services up` nếu unit đang chạy | bootstrap | Có |
| 9 | `up`: nếu chưa có kind node hoặc version/values khác marker → `HOME=/airbyte-data/abctl-home abctl local install --chart-version 2.1.1 --port 8000 --values ... --insecure-cookies --no-browser`; nếu đã cài → `docker start airbyte-abctl-control-plane` | `airbyte-lab-services` | Có (abctl “updates an existing installation”) |
| 10 | Chờ `/api/v1/health` hoặc `/api/public/v1/health` | `airbyte-lab-services` | — |
| 11 | Nếu có `admin_email`: hoàn tất setup lần đầu / cập nhật email admin qua API trên localhost | `airbyte-lab-services` | Có (bỏ qua khi đã đúng) |
| 12 | `abctl local credentials` → SSM SecureString (chỉ ghi khi thay đổi; file tạm 0600 trong `/run`, xóa ngay) | `airbyte-lab-services` | Có |

Log: `journalctl -t airbyte-lab-bootstrap`, `/var/log/cloud-init-output.log`, `journalctl -u airbyte-lab`, `/airbyte-data/logs/abctl-install.log` (`python3 scripts/lab.py logs --bootstrap`).

## Vì sao dữ liệu tồn tại qua stop/start

- abctl lưu volume của Postgres (metadata DB: workspace, source/destination, connection, sync state, job history) trong `~/.airbyte/abctl/data`, được mount vào kind node làm `local-path-provisioner`. `HOME` của abctl là `/airbyte-data/abctl-home` → dữ liệu nằm trên EBS.
- Kind node (container Docker) cùng etcd và image nằm trong Docker data-root `/airbyte-data/docker` → cluster, secret `airbyte-auth-secrets` (mật khẩu admin, client API) giữ nguyên.
- Không có bước nào gọi `abctl local uninstall`, reset mật khẩu hay xóa PV.
- Chưa kiểm chứng trên AWS: kind node có tự lên sau reboot hay không (docs Airbyte không ghi); `up` luôn `docker start` node và, nếu API không lên trong 15 phút, chạy lại `abctl local install` (giữ dữ liệu).

## Đổi mật khẩu admin

Qua SSM Session Manager trên node:

```bash
sudo HOME=/airbyte-data/abctl-home abctl local credentials --password '<mat-khau-moi>'
```

```bash
sudo /usr/local/bin/airbyte-lab-services credentials-sync
```

Không ghi mật khẩu vào file trong repository. Email admin do biến Terraform `admin_email` quản lý; đặt bằng `abctl --email` sẽ bị ghi đè ở lần start sau.

## Nâng cấp Airbyte

1. Đọc ghi chú phát hành và hướng dẫn upgrade của Airbyte cho version đích (chart V2).
2. `python3 scripts/lab.py stop`, snapshot ổ data ([troubleshooting.md](troubleshooting.md#snapshot)).
3. Đổi `airbyte_chart_version` (và `abctl_version` + `abctl_sha256` nếu cần), `terraform apply`.
4. `python3 scripts/lab.py start`, rồi `python3 scripts/lab.py configure` (marker khác → `abctl local install` với chart mới).
