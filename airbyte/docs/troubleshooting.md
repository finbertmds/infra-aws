# Xử lý sự cố — Airbyte lab

Chạy từ `airbyte/`.

```bash
python3 scripts/lab.py status --health
```

```bash
python3 scripts/lab.py logs --bootstrap
```

Shell trên node:

```bash
aws ssm start-session --target "$(terraform -chdir=terraform output -raw instance_id)"
```

Trên node: `sudo systemctl status airbyte-lab`, `sudo journalctl -u airbyte-lab -n 200`, `sudo docker ps`, `sudo tail -n 200 /airbyte-data/logs/abctl-install.log`, `sudo docker exec airbyte-abctl-control-plane kubectl --kubeconfig /etc/kubernetes/admin.conf get pods -n airbyte-abctl`.

| Triệu chứng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `localhost:8000` từ chối kết nối | Tunnel đã đóng hoặc Airbyte chưa sẵn sàng | Giữ `lab.py tunnel` mở ở terminal riêng; kiểm tra `status --health` trước khi truy cập |
| `no space left on device` nhưng EBS còn trống, cài đặt bị kẹt | `/tmp` là tmpfs; archive `images-tar-*` của kind chiếm hết RAM-backed filesystem | Kiểm tra `df -hT /tmp /airbyte-data`; script đã đặt `TMPDIR=/airbyte-data/tmp` cho abctl. Với node cũ, cập nhật script/bootstrap bằng Terraform và `lab.py configure` sau khi dừng lần cài lỗi; chỉ dọn file tạm khi process tạo nó đã dừng |
| `start` báo Airbyte chưa cài | Lần cài đầu (tới 30 phút) chưa xong | Chờ, `start` lại; xem `abctl-install.log` |
| `abctl checksum mismatch` | `abctl_version` và `abctl_sha256` không khớp | Lấy sha256 từ `abctl_<ver>_checksums.txt` của release |
| `Time out waiting for condition` trong log abctl | Thiếu RAM/CPU, Docker Hub chậm/rate limit | Tăng instance; chạy `configure` lại |
| API không trả lời sau reboot | Kind node không tự lên | `up` đã `docker start` và tự cài lại sau 15 phút; xem log unit |
| Pod lỗi ghi S3 log/state | IMDS không tới được từ pod, IAM | Kiểm tra hop limit 3, role `airbyte-lab-node`; `aws s3 ls s3://<state-logs>` trên node |
| Destination S3 lỗi credential | Đã nhập access key sai hoặc trống không dùng được | Để trống key (instance profile) |
| Airflow nhận HTTP 404 khi gọi `http://<ip>:8000/api/public/v1` | Ingress của abctl lọc theo host | Đặt `airbyte_ingress_host` = `private_dns_name` (`airbyte.data-platform.internal`), `apply`, `lab.py configure`; dùng tên đó trong `airbyte_api_url` của Airflow |
| Không kết nối TiDB | Chưa peering, ID cũ, TiDB tắt | `terraform output links` của `data-platform-network/` phải có `airbyte-tidb`; apply lại nếu SG/subnet đã đổi; bật TiDB lab |
| `ImagePullBackOff` connector | Docker Hub rate limit | Thử lại sau; cân nhắc đăng nhập registry (`abctl --docker-*`) |
| Đầy đĩa | Image connector, log | `df -h /airbyte-data`; tăng `data_volume_gb` rồi `xfs_growfs /airbyte-data` |
| Credential không có trong SSM | `credentials-sync` lỗi (IAM/abctl) | `sudo /usr/local/bin/airbyte-lab-services credentials-sync` |

## Lỗi đăng nhập lần đầu

Triệu chứng: trình duyệt hiện **hộp thoại đăng nhập của chính nó**, nhập đúng email/mật khẩu rồi UI dừng với `Minified React error #185` ([airbytehq/airbyte#76834](https://github.com/airbytehq/airbyte/issues/76834)).

Nguyên nhân: Airbyte 2.1 trả `401` kèm `WWW-Authenticate: Basic`. Đăng nhập qua hộp thoại đó không tạo cookie phiên, nên `POST /api/oauth/access_token` trả `400`; UI gọi logout lặp vô hạn. [values.yml.tftpl](../terraform/templates/values.yml.tftpl) đã tắt Basic auth (`MICRONAUT_SECURITY_BASIC_AUTH_ENABLED`), chỉ còn form đăng nhập của Airbyte.

1. Lab cài trước bản sửa này: `terraform apply`, rồi `python3 scripts/lab.py configure`.
2. Kiểm tra: header `www-authenticate` của `POST /api/v1/users/get` không còn `Basic`.
3. Thoát hẳn trình duyệt rồi mở lại (hoặc dùng cửa sổ ẩn danh), vì trình duyệt nhớ mật khẩu Basic tới khi thoát.
4. Đăng nhập báo sai email: email phải trùng `admin_email`. Chạy lại trên node nếu log báo `could not set the admin email`: `sudo /usr/local/bin/airbyte-lab-services setup-admin`.

## Snapshot

```bash
python3 scripts/lab.py stop
```

```bash
aws ec2 create-snapshot --volume-id "$(terraform -chdir=terraform output -raw data_volume_id)" --description "airbyte-lab data"
```

Khôi phục: tạo volume từ snapshot cùng AZ rồi thay `aws_ebs_volume.data` trong state (`terraform state rm` + `terraform import`) — chỉ khi đã hiểu thao tác state.

## Cài lại sạch (mất dữ liệu)

Chỉ khi chấp nhận mất toàn bộ metadata: trên node `sudo HOME=/airbyte-data/abctl-home abctl local uninstall --persisted` rồi `sudo rm -f /airbyte-data/state/installed` và `lab.py configure`.
