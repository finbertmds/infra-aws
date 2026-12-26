# HTTPS public — airflow.finbert.ngo

Bật bằng `enable_public_https = true` (mặc định tắt), cùng stack và cùng state của lab.
Module `terraform/modules/public_https/` tạo:

- ACM certificate và CNAME xác thực trên Cloudflare, chờ đến khi certificate hợp lệ.
- CNAME `airflow.finbert.ngo` → ALB trên Cloudflare (**DNS only**).
- ALB public ở hai AZ (thêm một subnet), HTTP 80 chuyển hướng sang HTTPS 443.
- Rule SG của ALB → node TCP 8080. Node không mở cổng nào trực tiếp ra Internet.
- Bucket access log riêng, giữ 30 ngày.

Trên node, api-server chuyển từ `127.0.0.1:8080` sang nghe mọi interface, tin header
`X-Forwarded-*` của ALB và nhận `[api] base_url = https://airflow.finbert.ngo`.

## Chuẩn bị

Token Cloudflare cần **Zone → Zone → Read** và **Zone → DNS → Edit** trên zone `finbert.ngo`.
Chỉ đặt trong biến môi trường, không ghi vào tfvars/Git:

```zsh
read -rs 'CLOUDFLARE_API_TOKEN?Cloudflare API token: '
export CLOUDFLARE_API_TOKEN
```

Thêm vào `terraform/lab.auto.tfvars` (mẫu: [public-https.tfvars.example](../terraform/examples/public-https.tfvars.example)):

```hcl
enable_public_https  = true
https_domain_name    = "airflow.finbert.ngo"
cloudflare_zone_name = "finbert.ngo"
```

Nếu dùng `existing_subnet_id`, đặt `https_alb_subnet_cidr` là một dải trống trong VPC đó, khác dải
của ALB Airbyte/Dremio; subnet của node phải có route trực tiếp tới Internet Gateway.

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

ALB trả 502/503 cho tới khi Airflow chạy xong (lần đầu khoảng 10-15 phút).

**Bật hoặc tắt HTTPS trên lab đang có:** Terraform không chạy lại user data, nên sau `apply` phải chạy
lệnh sau khi node đang bật. Nếu không, api-server vẫn chỉ nghe localhost và ALB trả 502.

```bash
python3 scripts/lab.py configure
```

## Bảo mật

- Trang đăng nhập Airflow mở ra Internet. Nên giới hạn IP:
  `https_allowed_ipv4_cidrs = ["<public-ip-cua-ban>/32"]`.
- User `admin` có mật khẩu ngẫu nhiên trong SSM (xem [README](../README.md#lấy-thông-tin-đăng-nhập-ban-đầu-an-toàn)).
- ALB trả 403 cho `/execution`: API này chỉ dành cho worker, gọi qua mạng Compose nội bộ.
- Tunnel `http://localhost:8080` vẫn dùng được cho REST API, nhưng khi chưa đăng nhập, UI chuyển hướng
  sang `https://airflow.finbert.ngo` vì `base_url` là URL public.

## Chi phí và gỡ bỏ

**ALB vẫn tính phí khi EC2 đã stop** (theo giờ + LCU + public IPv4). Đặt `enable_public_https = false`,
apply rồi chạy `lab.py configure` để gỡ. Bucket log còn dữ liệu sẽ chặn bước xóa, trừ khi
`bucket_force_destroy = true` (biến này áp dụng cho cả bucket DAG và logs).

## Xử lý lỗi

| Hiện tượng | Kiểm tra |
|---|---|
| Cloudflare authentication error | `CLOUDFLARE_API_TOKEN`, đúng zone, đủ hai quyền |
| Apply chờ ACM lâu | CNAME validation đúng và DNS only; bản ghi CAA của zone |
| DNS record already exists | Import record cũ hoặc xóa nó, rồi plan lại |
| HTTPS 502/503 | Đã chạy `lab.py configure` chưa; `lab.py status --health`; target health của `https_target_group_arn` |
| HTTPS 404 | Hostname khác `https_domain_name` |
