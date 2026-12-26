# Chuyển sang mỗi hệ thống một VPC, rồi mỗi hệ thống một account

Thiết kế: [network-design.md](network-design.md). Stack kết nối: [../data-platform-network/README.md](../data-platform-network/README.md). Các bước dưới đây **chưa chạy thật trên AWS**; đọc kỹ `plan` trước mỗi lần `apply`.

## A. Dời Airflow ra khỏi VPC của Airbyte

Hiện trạng (state local ngày 2026-12-26): Airbyte ở VPC riêng 10.44.0.0/16, AZ `ap-northeast-1a`; Airflow nằm nhờ trong subnet của Airbyte. TiDB và Dremio chưa deploy.

EC2 của Airflow bị thay mới. Ổ data (metadata DB, secrets, DAG, Docker) được giữ và gắn sang EC2 mới, **với điều kiện ở nguyên AZ**. Airflow và `airflow.finbert.ngo` ngừng phục vụ trong lúc chuyển.

1. Dừng Airflow và snapshot ổ data:

   ```bash
   (cd airflow && python3 scripts/lab.py stop)
   ```

   ```bash
   aws ec2 create-snapshot --region ap-northeast-1 --description "before VPC split" --volume-id "$(terraform -chdir=airflow/terraform output -raw data_volume_id)"
   ```

   Chờ snapshot `completed` rồi mới đi tiếp.

2. Sửa `airflow/terraform/lab.auto.tfvars`:

   ```hcl
   # xóa: existing_subnet_id, airbyte_security_group_id
   availability_zone     = "ap-northeast-1a" # AZ của ổ data hiện tại
   https_alb_subnet_cidr = "10.45.2.0/24"
   # airbyte_api_url: phải khớp `terraform -chdir=airbyte/terraform output -raw airbyte_api_url`
   # giữ nguyên: validation_s3_bucket_names
   ```

3. Lập plan. Phải có `-replace` cho ALB: Terraform sẽ cố sửa subnet của ALB tại chỗ, trong khi ALB không dời sang VPC khác được. Cần `CLOUDFLARE_API_TOKEN` như khi bật HTTPS.

   ```bash
   terraform -chdir=airflow/terraform plan -replace='module.public_https[0].aws_lb.airflow' -out=lab.tfplan
   ```

   Trong plan:

   | Tài nguyên | Phải thấy |
   |---|---|
   | `aws_ebs_volume.data` | **Không** bị replace hay destroy. Nếu có: dừng lại, kiểm tra `availability_zone` |
   | `aws_instance.airflow`, `aws_security_group.airflow`, `aws_volume_attachment.data` | replace |
   | `aws_vpc.lab[0]` và subnet, IGW, route | create |
   | `module.public_https[0].aws_lb.airflow`, target group, SG và subnet ALB | replace |
   | `aws_vpc_security_group_ingress_rule.integration["airbyte"]` | destroy (stack network tạo rule thay thế) |

4. Apply plan đó:

   ```bash
   terraform -chdir=airflow/terraform apply lab.tfplan
   ```

5. Nối hai VPC. Tạo `data-platform-network/terraform/lab.auto.tfvars` với `airbyte` và `airflow` (output `subnet_id`, `security_group_id` của từng stack), rồi:

   ```bash
   terraform -chdir=data-platform-network/terraform init
   ```

   ```bash
   terraform -chdir=data-platform-network/terraform apply
   ```

6. Bật lại và kiểm tra (mục C), sau đó chạy DAG `lab_health_check` rồi `airbyte_sync`:

   ```bash
   (cd airflow && python3 scripts/lab.py start && python3 scripts/lab.py health)
   ```

**Quay lui:** destroy stack network, khôi phục ba biến cũ ở bước 2, plan lại với cùng `-replace`, apply. Ổ data vẫn dùng được vì AZ không đổi.

TiDB và Dremio chưa deploy nên không phải dời: chỉ cần deploy với VPC mặc định. Trước đó, đổi `region` trong `tidb/terraform/lab.auto.tfvars` từ `ap-southeast-2` sang `ap-northeast-1`: SG không tham chiếu được qua peering khác region.

## B. Chuyển một hệ thống sang account khác

1. **Dựng stack ở account mới**: đổi `account_id`, cùng region, `vpc_cidr` không trùng với VPC nào khác, state riêng. Để tránh phí truyền giữa các AZ, chọn cùng **AZ ID** (ví dụ `apne1-az4`): tên AZ như `ap-northeast-1a` có thể trỏ tới AZ vật lý khác nhau giữa hai account.
2. **Chuyển dữ liệu**: chia sẻ snapshot EBS hoặc copy S3. Snapshot mã hóa bằng khóa mặc định `aws/ebs` không chia sẻ được; phải copy sang khóa KMS của bạn trước. Tên bucket có account ID, nên bucket ở account mới có tên mới.
3. **Mạng**: trong stack network, đổi `account_id`, `subnet_id`, `security_group_id` của hệ thống đó và thêm `profile` hoặc `assume_role_arn`. Peering, route và rule được tạo lại.
4. **IAM**, chỉ bật khi hai bên khác account:

   | Luồng | Phía Airbyte | Phía còn lại |
   |---|---|---|
   | Airflow đọc credential API | `credentials_reader_role_arns = ["<airflow node_role_arn>"]` | `airbyte_credentials_role_arn = "<airbyte credentials_reader_role_arn>"`, giữ `airbyte_credentials_parameter_prefix` |
   | Airflow kiểm tra file đích | `destination_reader_role_arns = ["<airflow node_role_arn>"]` | `validation_s3_bucket_names` như cũ |
   | Dremio đọc file đích | `destination_reader_role_arns = [..., "<dremio node_role_arn>"]` | `s3_read_bucket_names` như cũ |

   Hai dòng đầu chỉ cần khi Airbyte bật auth và DAG có kiểm tra S3. Sau khi đổi, chạy `python3 scripts/lab.py configure` ở Airflow.
5. Cập nhật private IP mới ở nơi dùng: `airbyte_api_url` của Airflow, host TiDB trong Airbyte và Dremio.

## C. Kiểm tra kết nối

Mở shell trên node bên gọi:

```bash
aws ssm start-session --region ap-northeast-1 --target "$(terraform -chdir=airflow/terraform output -raw instance_id)"
```

Trong shell đó, thử từng port đích bằng private IP:

```bash
timeout 5 bash -c '</dev/tcp/<private-ip-dich>/8000' && echo OPEN || echo CLOSED
```

| Từ | Tới | Mong đợi |
|---|---|---|
| airflow-1 | airbyte-1:8000 | OPEN |
| airflow-1 | tidb-1:4000 | OPEN |
| airflow-1 | dremio-1:9047, 32010 | OPEN |
| airbyte-1 | tidb-1:4000 | OPEN |
| dremio-1 | tidb-1:4000 | OPEN |
| dremio-1 | airbyte-1:8000 | CLOSED (không có link) |

CLOSED ngoài dự kiến: trước hết so IP với output hiện tại của stack đích. Private IP giữ nguyên qua stop/start nhưng **đổi khi EC2 bị tạo lại**; khi đó sửa `airbyte_api_url`, apply Airflow rồi chạy `python3 scripts/lab.py configure`. Tiếp theo kiểm tra node đích đã start và service đã lên, sau đó `terraform -chdir=data-platform-network/terraform plan` có báo drift không.
