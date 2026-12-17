# Xử lý sự cố — Airbyte lab

Chạy từ `airbyte/`.

```powershell
python scripts/lab.py status --health
```

```powershell
python scripts/lab.py logs --bootstrap
```

Shell trên node:

```powershell
aws ssm start-session --target (terraform -chdir=terraform output -raw instance_id)
```

Trên node: `sudo systemctl status airbyte-lab`, `sudo journalctl -u airbyte-lab -n 200`, `sudo docker ps`, `sudo tail -n 200 /airbyte-data/logs/abctl-install.log`, `sudo docker exec airbyte-abctl-control-plane kubectl --kubeconfig /etc/kubernetes/admin.conf get pods -n airbyte-abctl`.

| Triệu chứng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `start` báo Airbyte chưa cài | Lần cài đầu (tới 30 phút) chưa xong | Chờ, `start` lại; xem `abctl-install.log` |
| `abctl checksum mismatch` | `abctl_version` và `abctl_sha256` không khớp | Lấy sha256 từ `abctl_<ver>_checksums.txt` của release |
| `Time out waiting for condition` trong log abctl | Thiếu RAM/CPU, Docker Hub chậm/rate limit | Tăng instance; chạy `configure` lại |
| API không trả lời sau reboot | Kind node không tự lên | `up` đã `docker start` và tự cài lại sau 15 phút; xem log unit |
| Pod lỗi ghi S3 log/state | IMDS không tới được từ pod, IAM | Kiểm tra hop limit 3, role `airbyte-lab-node`; `aws s3 ls s3://<state-logs>` trên node |
| Destination S3 lỗi credential | Đã nhập access key sai hoặc trống không dùng được | Để trống key (instance profile) |
| Airflow nhận HTTP 404 khi gọi `http://<ip>:8000/api/public/v1` | Ingress của abctl lọc theo host | Đặt `airbyte_ingress_host` = tên DNS private của node, `apply`, `lab.py configure`; dùng tên đó trong `airbyte_api_url` của Airflow |
| Không kết nối TiDB | Khác VPC, thiếu rule, TiDB tắt | `existing_subnet_id` = subnet TiDB; output `tidb_ingress_rule_id`; bật TiDB lab |
| `ImagePullBackOff` connector | Docker Hub rate limit | Thử lại sau; cân nhắc đăng nhập registry (`abctl --docker-*`) |
| Đầy đĩa | Image connector, log | `df -h /airbyte-data`; tăng `data_volume_gb` rồi `xfs_growfs /airbyte-data` |
| Credential không có trong SSM | `credentials-sync` lỗi (IAM/abctl) | `sudo /usr/local/bin/airbyte-lab-services credentials-sync` |

## Snapshot

```powershell
python scripts/lab.py stop
```

```powershell
aws ec2 create-snapshot --volume-id (terraform -chdir=terraform output -raw data_volume_id) --description "airbyte-lab data"
```

Khôi phục: tạo volume từ snapshot cùng AZ rồi thay `aws_ebs_volume.data` trong state (`terraform state rm` + `terraform import`) — chỉ khi đã hiểu thao tác state.

## Cài lại sạch (mất dữ liệu)

Chỉ khi chấp nhận mất toàn bộ metadata: trên node `sudo HOME=/airbyte-data/abctl-home abctl local uninstall --persisted` rồi `sudo rm -f /airbyte-data/state/installed` và `lab.py configure`.
