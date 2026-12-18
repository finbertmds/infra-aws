# Bốn bài thực hành Explore AWS với Terraform

Mỗi bài là một cấu hình Terraform có state riêng. Chạy `apply` và `destroy` trong đúng thư mục bài tập. Bạn có thể dọn xong một bài trước khi bắt đầu bài kế tiếp.

| Thư mục | Tài nguyên chính | Kiểm tra |
| --- | --- | --- |
| [`ec2/`](ec2/main.tf) | Amazon Linux 2023 trên EC2 `t3.micro` | Instance `running`, sau đó `terminated` |
| [`lambda/`](lambda/main.tf) | Web app Python với Lambda Function URL | HTTP 200 và nội dung HTML |
| [`dynamodb/`](dynamodb/main.tf) | Bảng on-demand có khóa phân vùng chuỗi `id` | Bảng `ACTIVE`, ghi và đọc một mục |
| [`rds/`](rds/main.tf) | RDS PostgreSQL Single-AZ `db.t4g.micro` | DB instance `available` |

Xem [hướng dẫn AWS Budgets](budgets/README.md) để thiết lập cảnh báo chi phí cho tài khoản dùng làm bài.

## Chuẩn bị

Cài Terraform từ 1.14 đến trước 2.0, AWS CLI v2 và `curl`. Chọn profile của tài khoản dùng làm bài. Region mặc định là Sydney (`ap-northeast-1`). Dùng cùng giá trị `TF_VAR_aws_region` cho Terraform và lệnh kiểm tra AWS CLI.

```sh
export AWS_PROFILE=default
export TF_VAR_aws_region=ap-northeast-1
aws sts get-caller-identity --region "$TF_VAR_aws_region"
```

Từ thư mục `explore-aws/`, chọn bài bằng `cd ec2`, `cd lambda`, `cd dynamodb` hoặc `cd rds`, rồi chạy:

```sh
terraform init
terraform validate
terraform plan
terraform apply -auto-approve
```

Xem tài khoản và nội dung plan trước khi đồng ý tạo tài nguyên. EC2, RDS, Secrets Manager và các dịch vụ liên quan có thể phát sinh phí. Dùng cùng profile, Region và biến đầu vào trong suốt vòng đời của bài.

## Kiểm tra và dọn dẹp

Chạy các lệnh bên dưới từ thư mục của bài tương ứng. `terraform destroy -auto-approve` chỉ xử lý tài nguyên trong state của thư mục đó.

### EC2

Instance nằm trong subnet riêng. Security group không mở cổng vào và instance không có IP công cộng.

```sh
instance_id=$(terraform output -raw instance_id)
aws ec2 wait instance-running --instance-ids "$instance_id" --region "$TF_VAR_aws_region"
aws ec2 describe-instances --instance-ids "$instance_id" --region "$TF_VAR_aws_region" --query 'Reservations[0].Instances[0].State.Name' --output text
terraform destroy -auto-approve
aws ec2 wait instance-terminated --instance-ids "$instance_id" --region "$TF_VAR_aws_region"
```

AWS yêu cầu cả khởi chạy lẫn chấm dứt instance để hoàn thành hoạt động EC2. [Hướng dẫn Explore AWS](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans-activities.html)

### Lambda

Function URL công khai và trả về một trang HTML tĩnh. Bất kỳ ai có URL đều có thể gửi yêu cầu. CloudWatch giữ log 7 ngày.

```sh
url=$(terraform output -raw function_url)
curl --fail --show-error --include "$url"
terraform destroy -auto-approve
```

### DynamoDB

Mục thử nghiệm nằm trong bảng của bài này và bị xóa khi dọn bảng.

```sh
table_name=$(terraform output -raw table_name)
aws dynamodb describe-table --table-name "$table_name" --region "$TF_VAR_aws_region" --query 'Table.TableStatus' --output text
aws dynamodb put-item --table-name "$table_name" --region "$TF_VAR_aws_region" --item '{"id":{"S":"demo-1"},"message":{"S":"Xin chao DynamoDB"}}'
aws dynamodb get-item --table-name "$table_name" --region "$TF_VAR_aws_region" --consistent-read --key '{"id":{"S":"demo-1"}}'
terraform destroy -auto-approve
```

### RDS PostgreSQL

RDS lưu mật khẩu quản trị trong Secrets Manager. DB nằm trong VPC riêng và security group không mở cổng vào. Dùng API RDS để xác nhận trạng thái từ máy local. Khi dọn bài, DB bị xóa và Terraform bỏ qua snapshot cuối.

```sh
db_id=$(terraform output -raw db_identifier)
aws rds describe-db-instances --db-instance-identifier "$db_id" --region "$TF_VAR_aws_region" --query 'DBInstances[0].{status:DBInstanceStatus,public:PubliclyAccessible,endpoint:Endpoint.Address}'
terraform destroy -auto-approve
```

## Đối chiếu Explore AWS

Mở **Explore AWS → Earn AWS credits** trên AWS Console của tài khoản làm bài để xem trạng thái và **Billing → Credits** để xem số credit. [Hướng dẫn AWS Free Tier](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans-activities.html)

Bạn cũng có thể đọc trạng thái bằng AWS CLI. API Free Tier dùng `us-east-1` cho thao tác này. [AWS Free Tier API](https://docs.aws.amazon.com/aws-cost-management/latest/APIReference/Welcome.html)

```sh
aws freetier list-account-activities --region us-east-1 \
  --query 'activities[].[title,status]' --output table
```
