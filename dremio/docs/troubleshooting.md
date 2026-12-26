# Xử lý sự cố và thao tác bảo trì — Dremio lab

Chạy lệnh từ thư mục `dremio/`. Mọi lệnh `lab.py` kiểm tra tài khoản AWS trước khi chạy.

## Chẩn đoán nhanh

```bash
python3 scripts/lab.py status --health
```

```bash
python3 scripts/lab.py logs --lines 200
```

```bash
python3 scripts/lab.py logs --bootstrap
```

Mở shell trên node (Session Manager):

```bash
aws ssm start-session --region <region> --target "$(terraform -chdir=terraform output -raw instance_id)"
```

Trên node: `sudo systemctl status dremio`, `sudo journalctl -u dremio -n 200`, `sudo docker ps`, `df -h /dremio-data`, `cat /etc/dremio-lab/dremio.env`, `sudo /usr/local/bin/dremio-lab-run --print` (xem bộ nhớ sẽ dùng, không chạy Dremio).

## Sự cố thường gặp

| Triệu chứng | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `start` báo `dremio-lab-services is not installed` | Bootstrap lần đầu lỗi (không tải được Docker/image, đĩa data chưa gắn) hoặc chưa chạy xong | `lab.py logs --bootstrap`; sửa nguyên nhân rồi `lab.py configure` |
| `start` hết thời gian chờ Web UI (exit 4 trên node) | Dremio khởi động chậm (lần đầu, sau upgrade, KV store lớn) | `lab.py logs`; chạy lại `lab.py start` (không gia hạn phiên) |
| Service restart liên tục; log có `UnknownHostException: dremio-1` hoặc `Failure retrieving hostname from node` | Hostname node đã đổi nhưng không phân giải được trong container dùng host networking | Bản sửa `dremio-lab-run` truyền `--hostname` và `--add-host <hostname>:127.0.0.1`; cập nhật Terraform rồi `lab.py configure` để cài lại helper |
| `dremio-lab-run` báo `not a mounted volume` | Ổ data chưa gắn/mount (detach thủ công, fstab lỗi) | `lsblk`, `sudo mount /dremio-data`; kiểm tra `aws_volume_attachment` trong Terraform |
| `only N MiB RAM; Dremio needs ... 16 GiB` | `instance_type` quá nhỏ (đã chặn bằng precondition, trừ khi AMI/instance đổi ngoài Terraform) | Đổi `instance_type` khi stopped, `terraform apply` |
| Truy vấn bị hủy vì heap/direct memory | Truy vấn quá nặng so với RAM (PoC: dừng ở ~750k dòng với 8 GB) | Tăng `instance_type`; thêm điều kiện lọc; xem Jobs → profile |
| Dremio dừng vì CPU cao, phải restart (giống PoC) | SQL nặng | `Restart=on-failure` tự khởi động lại; hoặc `sudo systemctl restart dremio`; cân nhắc instance nhiều vCPU hơn |
| Không thêm được nguồn S3 | Bucket không nằm trong IAM policy, hoặc chọn sai kiểu xác thực | Thêm bucket vào `s3_read_bucket_names`, `apply`; trong Dremio chọn **EC2 Metadata** |
| Không kết nối được TiDB | TiDB lab đang tắt; thiếu rule SG; khác VPC; sai user/quyền | `python3 scripts/lab.py status` trong `tidb/`; kiểm tra output `tidb_ingress_rule_id`; từ node: `timeout 3 bash -c '</dev/tcp/<tidb-ip>/4000' && echo open` |
| `tunnel` lỗi `SessionManagerPlugin is not found` | Chưa cài Session Manager plugin | Cài plugin (README, mục Yêu cầu) |
| Instance tự tắt khoảng 4 giờ sau `terraform apply` dù chưa chạy `start` | First-boot guard (cố ý) | Chạy `lab.py start` để bắt đầu phiên |
| `start` báo khóa đang bị giữ | Lệnh khác đang chạy, hoặc khóa cũ | Chờ; khóa quá 1 giờ được tự phá |
| `stop` exit 4, lịch tự tắt vẫn giữ | Instance chưa `stopped` trong `--timeout` | Chạy lại `lab.py stop`; kiểm tra EC2 console |

## Áp dụng thay đổi cấu hình (image, bộ nhớ, timeout)

### Bootstrap lần đầu lỗi sau bước tạo XFS

Bootstrap cũ có thể dừng khi tính checksum các file cấu hình chưa tồn tại ở lần
khởi tạo đầu tiên (`cat ... | sha256sum` kết hợp `set -euo pipefail`). Bản sửa
bỏ qua file chưa tồn tại. Log chỉ có dòng tạo XFS chưa đủ xác nhận lệnh gây lỗi;
bản sửa cũng ghi số dòng và exit code nếu bootstrap thất bại.

Khi node còn chạy và SSM online, cập nhật SSM document rồi chạy lại bootstrap:

```bash
terraform -chdir=terraform plan -out=lab.tfplan
terraform -chdir=terraform apply lab.tfplan
python3 scripts/lab.py configure
python3 scripts/lab.py start
python3 scripts/lab.py health
```

Kiểm tra plan trước khi apply. `configure` có thể cài nốt các script còn thiếu;
`start` sau đó khởi động Dremio và đặt lịch tự tắt. Nếu EC2 đã bị first-boot guard
tắt khi helper chưa được cài, bật EC2 từ console, chờ SSM online rồi thực hiện các
bước trên. Không format lại ổ data để xử lý lỗi checksum.

### Cập nhật cấu hình thông thường

User data chỉ chạy ở lần boot đầu, nên sau khi đổi biến:

```bash
terraform -chdir=terraform apply
```

```bash
python3 scripts/lab.py start
```

```bash
python3 scripts/lab.py configure
```

`configure` chạy lại bootstrap ở chế độ `configure` và chỉ restart Dremio khi `dremio.env`, unit hoặc `dremio-lab-run` thay đổi.

## Snapshot và khôi phục dữ liệu

Snapshot nhất quán nhất khi Dremio đã dừng:

```bash
python3 scripts/lab.py stop
```

```bash
aws ec2 create-snapshot --region <region> --volume-id "$(terraform -chdir=terraform output -raw data_volume_id)" --description "dremio-lab data before <change>" --tag-specifications 'ResourceType=snapshot,Tags=[{Key=Project,Value=dremio-lab}]'
```

Khôi phục: tạo volume từ snapshot trong cùng AZ, rồi thay volume trong state (`terraform import` vào `aws_ebs_volume.data` sau khi `terraform state rm`) — chỉ làm khi đã hiểu rõ thao tác state. Snapshot tính phí theo dung lượng dùng ($0.055/GB-tháng ở Sydney).

## Nâng cấp Dremio

1. Đọc release notes và hướng dẫn upgrade của phiên bản đích (Dremio yêu cầu sao lưu trước; nâng cấp metadata là một chiều).
2. Snapshot ổ data như trên.
3. Lấy digest chính thức của tag mới trên Docker Hub (`dremio/dremio-oss:<tag>`), đặt `dremio_image = "dremio/dremio-oss:<tag>@sha256:<digest>"`.
4. `terraform apply`, `lab.py start`, `lab.py configure`, theo dõi `lab.py logs`.

## Tăng dung lượng ổ data

```bash
terraform -chdir=terraform apply -var data_volume_gb=200
```

Sau khi EBS modification sang trạng thái `optimizing`, trên node: `sudo xfs_growfs /dremio-data`. Không giảm được dung lượng EBS.

## Kiểm chứng tự tắt bằng phiên rút ngắn

```bash
python3 scripts/lab.py start --duration-minutes 15
```

Trong lúc chờ: tạo một view hoặc space trong Dremio (để kiểm tra persistence). Sau ~15 phút:

```bash
python3 scripts/lab.py status
```

Kỳ vọng: node `stopped`, session `state=active` với deadline đã qua (lịch đã tự xóa sau khi chạy), lịch `not found`. Chạy `start` lại, đăng nhập bằng admin cũ, thấy view/space vừa tạo. Có thể xem lịch sử Automation trong SSM console (`<name>-stop`).

## Hủy toàn bộ

Destroy Dremio **trước** TiDB nếu Dremio nằm trong subnet TiDB lab.

Nếu `lab.auto.tfvars` đã có `bucket_force_destroy = true` (có sẵn trong file mẫu) và đã apply thì bỏ qua lệnh bật cờ dưới đây.

Chạy lệnh này **khi EC2 đang chạy, trước `lab.py stop`**: EC2 đã stop không còn public IP, nên apply sẽ đòi tạo lại EC2.

Cho phép Terraform tự xóa sạch bucket (bucket lab và log ALB nếu bật HTTPS). Lệnh này chưa xóa gì, chỉ bật cờ `force_destroy`; object và mọi version cũ bị **xóa vĩnh viễn** ở bước destroy ngay sau. Cần giữ file nào thì tải về trước (`aws s3 sync`). Muốn giữ bucket thì bỏ qua lệnh này: destroy sẽ báo lỗi ở bucket còn object.

```bash
terraform -chdir=terraform apply -auto-approve -var bucket_force_destroy=true -target=aws_s3_bucket.lab -target='module.public_https[0].aws_s3_bucket.access_logs'
```

```bash
python3 scripts/lab.py stop
```

```bash
terraform -chdir=terraform destroy -auto-approve
```

Snapshot thủ công không bị Terraform xóa. Tham số SSM `/dremio-lab/<name>/session` do CLI tạo, xóa thủ công nếu muốn:

```bash
aws ssm delete-parameter --region <region> --name /dremio-lab/dremio-lab/session
```
