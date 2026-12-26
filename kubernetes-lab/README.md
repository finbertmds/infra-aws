# Kubernetes lab trên EC2 Sydney

Một EC2 Ubuntu 24.04 t3.medium trong VPC riêng ở ap-southeast-2, ổ gp3 mã hóa 30 GiB. Máy cài Docker, Minikube, kubectl và Helm. Bạn tự tạo cluster trong Lab 1. Chỉ SSH từ một IPv4 /32.

## Chuẩn bị trên macOS

Mở Terminal (zsh/bash) trong kubernetes-lab với Terraform >= 1.14 và AWS CLI đã đăng nhập. Chọn đúng profile và kiểm tra tài khoản trước khi tạo máy.

```bash
export AWS_PROFILE="ten-profile"
export AWS_DEFAULT_REGION="ap-southeast-2"
aws sts get-caller-identity
```

Tạo khóa SSH nếu chưa có (lệnh sẽ hỏi passphrase):

```bash
key="$HOME/.ssh/kubernetes-lab"
mkdir -p -m 700 "$HOME/.ssh"
[ -f "$key" ] || ssh-keygen -t ed25519 -f "$key"
```

Đặt biến cho Terraform rồi xem plan:

```bash
export TF_VAR_ssh_public_key="$(cat "$key.pub")"
export TF_VAR_ssh_cidr="$(curl -fsS https://checkip.amazonaws.com)/32"
terraform init
terraform validate
terraform test
terraform plan
```

Các biến môi trường chỉ tồn tại trong phiên Terminal hiện tại. Chạy lại phần chuẩn bị khi mở cửa sổ mới. Nếu IP mạng nhà thay đổi, cập nhật lại ssh_cidr rồi plan và apply.

### Dùng file terraform.tfvars

Bạn có thể thay hai dòng `export TF_VAR_...` ở trên bằng các lệnh sau trước khi chạy `terraform init`.

```bash
cp -n terraform.tfvars.example terraform.tfvars
cat "$key.pub"
curl -fsS https://checkip.amazonaws.com
```

Dán khóa công khai vào `ssh_public_key` và điền IP kèm `/32` vào `ssh_cidr` trong `terraform.tfvars`. Terraform tự đọc file này và ưu tiên giá trị trong file hơn biến môi trường. Git đã bỏ qua file này.

## Khi muốn tạo tài nguyên tính phí

```bash
terraform apply
```

Sau khi apply xong, lấy IP và SSH vào máy:

```bash
id="$(terraform output -raw instance_id)"
aws ec2 wait instance-running --instance-ids "$id"
ip="$(aws ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)"
ssh -i "$key" -L 8080:127.0.0.1:8080 "ubuntu@$ip"
```

Trên Ubuntu, kiểm tra cài đặt và cột LEFT của timer. Nếu SSH trước khi cài xong, đăng xuất rồi vào lại để nhận quyền nhóm docker.

```bash
cloud-init status --wait
systemctl list-timers --all lab-stop.timer
docker version
minikube start --driver=docker --cpus=2 --memory=1900mb
kubectl get nodes
```

Chạy lại minikube start khi cần sau khi bật máy. Để xem ứng dụng từ máy Mac, chạy `kubectl port-forward svc/my-service 8080:80` với tên và cổng Service tương ứng trên Ubuntu rồi mở http://localhost:8080 trên máy Mac.

## Quản lý phiên

Timer systemd tính 4 giờ từ lúc boot, gồm cả thời gian cài đặt. Đóng SSH không làm dừng máy. Reboot hoặc Stop rồi Start sẽ tính lại 4 giờ. Khi hết giờ Ubuntu yêu cầu poweroff và EC2 chuyển sang stopped. Timer phụ thuộc vào hệ điều hành. Nếu cloud-init lỗi trước khi tạo timer hoặc máy treo, cần Stop thủ công. Kiểm tra /var/log/cloud-init-output.log nếu cài đặt lỗi.

Trong Terminal với cùng profile và region, chạy từng khối theo nhu cầu.

```bash
id="$(terraform output -raw instance_id)"
```

Dừng sớm:

```bash
aws ec2 stop-instances --instance-ids "$id"
aws ec2 wait instance-stopped --instance-ids "$id"
```

Bật lại, rồi chạy lại từ dòng `aws ec2 wait instance-running` ở trên vì IP có thể đổi:

```bash
aws ec2 start-instances --instance-ids "$id"
```

Lần đầu nên kiểm tra trạng thái sau 4 giờ bằng EC2 Console tại Sydney. EBS vẫn tính phí khi stopped. Giữ file state cục bộ. Khi học xong, sao lưu dữ liệu cần giữ trước khi chạy `terraform destroy`. Thao tác này hoặc thay thế EC2 khi thay đổi user-data sẽ xóa ổ gốc cùng cluster.
