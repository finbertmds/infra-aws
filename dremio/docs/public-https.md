# HTTPS public — dremio.finbert.ngo

Phần HTTPS nằm trong **cùng stack `terraform/` và cùng state của lab**, bật bằng
`enable_public_https = true` (mặc định tắt). Module `terraform/modules/public_https/`
được gọi từ `terraform/https.tf` và tạo:

- ACM certificate cho hostname, xác thực bằng CNAME Cloudflare.
- ALB public ở hai AZ: dùng subnet node và tạo thêm subnet `10.43.2.0/24` mặc định,
  cùng route table public/Internet Gateway của lab.
- HTTP 80 chuyển hướng HTTPS 443; TLS 1.2/1.3 kết thúc ở ALB. Hostname đã cấu hình
  được chuyển tới Web UI EC2 qua HTTP 9047 trong VPC; hostname khác nhận 404.
- Rule **SG của ALB → SG node TCP 9047**. JDBC 31010 và Flight 32010 vẫn dùng
  SSM hoặc mạng riêng, không được mở bởi module này.
- CNAME application → ALB và CNAME ACM validation, cả hai **DNS only**.
- Bucket access log riêng, private, SSE-S3, giữ log 30 ngày mặc định.

```mermaid
flowchart LR
    Browser[Trình duyệt] -->|DNS| CF[Cloudflare DNS]
    Browser -->|HTTPS 443 / ACM| ALB[Public ALB / hai AZ]
    ALB -->|HTTP 9047 / SG của ALB| Node[EC2 Dremio]
    ALB --> Logs[S3 access logs / private]
```

## Chuẩn bị

Chạy từ `dremio/`, dùng AWS profile của lab. Quyền triển khai cần thêm ACM, ELBv2,
Cloudflare DNS và quyền tạo subnet, SG, S3 log bucket/policy. Provider AWS tiếp tục
kiểm tra `account_id`. Tạo tài khoản admin Dremio qua tunnel trước khi bật public;
URL HTTPS sử dụng tài khoản Dremio đó để đăng nhập.

Cloudflare token cần **Zone → Zone → Read** và **Zone → DNS → Edit**, giới hạn
vào zone `finbert.ngo`. Đặt qua `CLOUDFLARE_API_TOKEN`, không ghi vào tfvars/Git.
Ví dụ nhập ẩn trên zsh:

```zsh
read -rs 'CLOUDFLARE_API_TOKEN?Cloudflare API token: '
export CLOUDFLARE_API_TOKEN
echo
```

Nếu dùng subnet có sẵn, subnet node cần route `0.0.0.0/0 → igw-...` trực tiếp.
Subnet sau NAT không phù hợp. `https_alb_subnet_cidr` phải trống, không chồng lấn,
nằm trong cùng VPC; sửa giá trị mặc định nếu VPC khác `10.43.0.0/16`. Terraform
kiểm tra CIDR nằm trong VPC, AZ khác node và route IGW.

## Cấu hình và chạy

Gộp mẫu [public-https.tfvars.example](../terraform/examples/public-https.tfvars.example)
vào **file hiện tại** `terraform/lab.auto.tfvars`; giữ `account_id`, loại máy,
dung lượng đĩa và cấu hình nguồn đang dùng:

```hcl
enable_public_https  = true
https_domain_name    = "dremio.finbert.ngo"
cloudflare_zone_name = "finbert.ngo"
https_alb_subnet_cidr = "10.43.2.0/24"
```

Mặc định ALB nhận Internet trên 80/443. Để chỉ nhận IP văn phòng/VPN, thêm
`https_allowed_ipv4_cidrs = ["<public-ip-cua-ban>/32"]`.
`https_alb_availability_zone = null` tự chọn AZ khác node.

```bash
terraform -chdir=terraform init
terraform -chdir=terraform validate
terraform -chdir=terraform plan -out=lab.tfplan
```

Kiểm tra plan trước khi apply. Với lab hiện có và chỉ bổ sung HTTPS, plan dự kiến
tạo tài nguyên trong `module.public_https[0]`, giữ EC2 và EBS hiện tại.

```bash
terraform -chdir=terraform apply lab.tfplan
python3 scripts/lab.py start
python3 scripts/lab.py health
terraform -chdir=terraform output -raw public_https_url
```

ACM validation, ALB và DNS có thể cần vài phút. Giữ CNAME validation để ACM tự
gia hạn. Khi target healthy, mở [https://dremio.finbert.ngo](https://dremio.finbert.ngo).

```bash
curl -I http://dremio.finbert.ngo
curl -I https://dremio.finbert.ngo
```

HTTP phải chuyển hướng HTTPS; HTTPS trả trang Dremio hoặc chuyển hướng đăng nhập.
Không cần `lab.py tunnel` để dùng URL public.

## Vận hành và chi phí

`lab.py stop` chỉ dừng EC2. ALB, DNS và ACM vẫn tồn tại; URL không phục vụ Dremio
khi node dừng. Sau `lab.py start`, chờ ALB health check nhận target healthy.
DNS không phụ thuộc public IP thay đổi của EC2. Khi EC2 được thay thế, target
attachment cập nhật theo instance mới trong cùng plan.

**ALB vẫn có phí khi EC2 stopped**: ALB theo giờ/LCU, public IPv4 và log S3 chưa
nằm trong [ước tính lab hiện tại](cost-estimation.md). Xem
[ELB pricing](https://aws.amazon.com/elasticloadbalancing/pricing/) và
[VPC pricing](https://aws.amazon.com/vpc/pricing/).

Để gỡ HTTPS, đặt `enable_public_https = false`, xem plan rồi apply. Bucket log
có `force_destroy = false` trừ khi `bucket_force_destroy = true`: nếu còn log, bước xóa bucket bị chặn. Lưu trữ log cần
giữ rồi làm trống **bucket access log** trước khi apply lại. Không dùng bucket
nguồn dữ liệu Dremio cho bước này. `destroy` toàn stack sẽ hủy cả lab.

## Xử lý lỗi

| Hiện tượng | Kiểm tra |
|---|---|
| Cloudflare authentication/permission denied | Token môi trường, đúng zone, có Zone Read và DNS Edit |
| ACM chờ validation | CNAME đúng name/content, DNS only; kiểm tra CAA nếu zone giới hạn CA |
| Subnet CIDR conflict | Chọn dải trống trong VPC hiện tại |
| ALB lỗi subnet/AZ | Hai AZ khác nhau, subnet có route IGW trực tiếp |
| HTTPS 502/503 | Node đang chạy, `lab.py health`, ALB target health và access log |
| HTTPS 404 | Dùng đúng `https_domain_name` |
| DNS record already exists | Import record có sẵn rồi chạy lại plan |

Ví dụ import application record có sẵn (chỉ khi gặp record trùng):

```bash
terraform -chdir=terraform import 'module.public_https[0].cloudflare_dns_record.dremio' '<zone_id>/<record_id>'
```

Với ACM CNAME, resource là `module.public_https[0].cloudflare_dns_record.acm_validation`.
Sau import phải chạy lại plan.

Kiểm tra target, thay region nếu lab ở nơi khác:

```bash
aws elbv2 describe-target-health --region ap-northeast-1 --target-group-arn "$(terraform -chdir=terraform output -raw https_target_group_arn)"
```

Tham khảo: [AWS ALB subnets](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/application-load-balancers.html),
[ACM HTTPS listener](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/create-https-listener.html),
[ALB access logs](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/enable-access-logging.html).
