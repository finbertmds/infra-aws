# HTTPS public — airbyte.finbert.ngo

Bật bằng `enable_public_https = true` (mặc định tắt), cùng stack và cùng state của lab.
Module `terraform/modules/public_https/` tạo:

- ACM certificate và CNAME xác thực trên Cloudflare, chờ đến khi certificate hợp lệ.
- CNAME `airbyte.finbert.ngo` → ALB trên Cloudflare (**DNS only**).
- ALB public ở hai AZ (thêm một subnet), HTTP 80 chuyển hướng sang HTTPS 443.
- Rule SG của ALB → node TCP 8000. Node không mở cổng nào trực tiếp ra Internet.
- Bucket access log riêng, giữ 30 ngày.

## Chuẩn bị

Token Cloudflare cần **Zone → Zone → Read** và **Zone → DNS → Edit** trên zone `finbert.ngo`.
Chỉ đặt trong biến môi trường, không ghi vào tfvars/Git:

```zsh
read -rs 'CLOUDFLARE_API_TOKEN?Cloudflare API token: '
export CLOUDFLARE_API_TOKEN
```

Thêm vào `terraform/lab.auto.tfvars` (mẫu: [public-https.tfvars.example](../terraform/examples/public-https.tfvars.example)):

```hcl
admin_email          = "admin@example.com"
enable_public_https  = true
https_domain_name    = "airbyte.finbert.ngo"
cloudflare_zone_name = "finbert.ngo"
```

Nếu dùng `existing_subnet_id`, đặt `https_alb_subnet_cidr` là một dải trống trong VPC đó;
subnet của node phải có route trực tiếp tới Internet Gateway.

## Chạy

```bash
terraform -chdir=terraform init
```

```bash
terraform -chdir=terraform plan -out=lab.tfplan
```

```bash
terraform -chdir=terraform apply lab.tfplan
```

```bash
terraform -chdir=terraform output -raw public_https_url
```

ALB trả 502/503 cho tới khi Airbyte cài xong (lần đầu tới 30 phút). Bật HTTPS trên lab đang có:
chạy thêm `python3 scripts/lab.py configure` để Airbyte nhận URL mới (cài lại chart, giữ dữ liệu).

## Bảo mật

- Endpoint `/api/v1/instance_configuration/setup` của Airbyte **không yêu cầu đăng nhập**, kể cả sau
  khi đã setup: ai gọi được cũng đổi được email admin. ALB trả 403 cho đường dẫn này; node tự hoàn
  tất setup qua localhost, nên `admin_email` là bắt buộc.
- Plan bị từ chối nếu tắt auth (`auth_enabled = false`) mà vẫn mở cho `0.0.0.0/0`.
- Nên giới hạn IP: `https_allowed_ipv4_cidrs = ["<public-ip-cua-ban>/32"]`.
- Cookie có cờ `Secure`. Tunnel `http://localhost:8000` vẫn đăng nhập được bằng Chrome/Firefox;
  Safari có thể từ chối cookie này, khi đó dùng URL HTTPS.

## Chi phí và gỡ bỏ

**ALB vẫn tính phí khi EC2 đã stop** (theo giờ + LCU + public IPv4). Đặt `enable_public_https = false`
rồi apply để gỡ. Bucket log còn dữ liệu sẽ chặn bước xóa, trừ khi `bucket_force_destroy = true`
(biến này áp dụng cho cả bucket state/logs và destination).

## Xử lý lỗi

| Hiện tượng | Kiểm tra |
|---|---|
| Cloudflare authentication error | `CLOUDFLARE_API_TOKEN`, đúng zone, đủ hai quyền |
| Apply chờ ACM lâu | CNAME validation đúng và DNS only; bản ghi CAA của zone |
| DNS record already exists | Import record cũ hoặc xóa nó, rồi plan lại |
| HTTPS 502/503 | `lab.py status --health`; target health của `https_target_group_arn` |
| HTTPS 404 | Hostname khác `https_domain_name` |
