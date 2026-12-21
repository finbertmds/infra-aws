# EC2 GPU lab

Một EC2 GPU tạm thời để chạy các lab cần GPU, **mỗi lần một lab**. Lab đầu tiên: [`qwen-2.5VL-ocr/app.py`](https://github.com/finbertmds/ai-engineering-hub/tree/main/qwen-2.5VL-ocr) với `Qwen/Qwen2.5-VL-7B-Instruct`.

Terraform chỉ dựng hạ tầng và chuẩn bị môi trường. Không đồng bộ code: sau khi máy lên, bạn `git clone` project ngay trên EC2 và chạy từ đó.

| Thành phần | Mặc định |
| --- | --- |
| Instance | `g6.xlarge` On-Demand: 1x NVIDIA L4 24 GB VRAM, 4 vCPU, 16 GiB RAM |
| AMI | AWS Deep Learning Base OSS Nvidia Driver GPU AMI (Ubuntu 22.04, x86_64), lấy từ SSM `/aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id`; ghi đè được bằng `ami_id` |
| Ổ đĩa | Root `gp3` 100 GiB, mã hóa, `delete_on_termination = true`; chứa cả Hugging Face cache |
| Mạng | Subnet có sẵn của bạn; security group chỉ mở TCP 22 từ một `/32` |
| Truy cập app | Streamlit bind `127.0.0.1:8501`, mở qua SSH tunnel |
| Metadata | IMDSv2 bắt buộc (`http_tokens = "required"`) |
| Tự dừng | `gpu-lab-autostop.timer`, `OnBootSec=4h` → `systemctl poweroff` → EC2 `stopped` |

## Các file

| File | Nội dung |
| --- | --- |
| `terraform.tf` | Phiên bản Terraform/provider, provider AWS theo `var.region` |
| `variables.tf` | Region, subnet, instance type, dung lượng EBS, `ami_id`, key pair, `ssh_cidr` |
| `main.tf` | Tra AMI từ SSM, security group, EC2, phiên bản package cố định của lab Qwen OCR |
| `cloud-init.yaml.tftpl` | User data, render bằng `templatefile()` |
| `outputs.tf` | Instance ID, IP, lệnh SSH và SSH tunnel |
| `terraform.tfvars.example` | Mẫu input |

## Cloud-init làm gì

Thứ tự trong `/opt/gpu-lab/bin/gpu-lab-bootstrap`, mỗi bước in `[gpu-lab] STEP: ...` vào `/var/log/cloud-init-output.log`:

1. Bật `gpu-lab-autostop.timer` **trước mọi bước chậm hoặc dễ lỗi**.
2. Kiểm tra `nvidia-smi` và driver có sẵn trong DLAMI (không cài driver mới), yêu cầu driver ≥ 525.
3. `apt-get install` `git`, `rsync`, `ca-certificates`, `python3-venv`, `python3-pip`, `tmux`, `fonts-noto-cjk` (font `NotoSansCJK-Regular.ttc` mà app dùng khi vẽ bounding box).
4. Tạo venv `/home/ubuntu/venvs/qwen-ocr` dưới user `ubuntu`.
5. Cài cặp PyTorch có CUDA cố định từ `https://download.pytorch.org/whl/cu124`: `torch==2.6.0+cu124`, `torchvision==0.21.0+cu124`. Wheel cu124 mang sẵn CUDA runtime 12.4, chạy với driver ≥ 525 của DLAMI.
6. Cài các package theo import thực tế của app, cố định phiên bản: `transformers==4.51.3` (có `Qwen2_5_VLForConditionalGeneration`), `accelerate==1.6.0`, `huggingface_hub==0.36.0`, `streamlit==1.50.0` (hỗ trợ `width="stretch"` mà app dùng), `pillow==11.3.0`, `openai==1.109.1`. Torch bị khóa bằng constraints nên pip không nâng cấp nó.
7. Kiểm tra `torch.cuda.is_available()`, BF16 (`torch.cuda.is_bf16_supported()` + matmul BF16), SDPA BF16 trên CUDA và import `Qwen2_5_VLForConditionalGeneration`.

Nếu một bước lỗi, log có dòng `[gpu-lab] ERROR: bootstrap FAILED at step '...'`, file `/var/lib/gpu-lab/bootstrap.status` ghi bước lỗi và `cloud-init status` báo `error`. Timer tự dừng vẫn chạy vì đã bật ở bước 1.

Checkpoint **không** tải lúc boot. HF cache đặt ở `/home/ubuntu/gpu-lab/hf-cache` (biến `HF_HOME`) trên root EBS, không phải instance store NVMe của g6 (`/opt/dlami/nvme`, mất khi Stop).

Cloud-init cũng cài sẵn:

- `qwen-ocr-run`: chạy Streamlit trên `127.0.0.1:8501` qua wrapper `/opt/gpu-lab/qwen-ocr/qwen_ocr_launch.py`. `app.py` đang hardcode `attn_implementation="flash_attention_2"`. Wrapper giữ nguyên file app, chỉ ép `attn_implementation="sdpa"` (đổi bằng `QWEN_ATTN_IMPL`). App vẫn tự load BF16 trên CUDA, nên không phải build `flash-attn`.
- `gpu-lab-check`: chạy lại toàn bộ bước kiểm tra GPU/venv và in giờ tắt máy.

## Chuẩn bị

- Terraform ≥ 1.14, AWS CLI đã đăng nhập đúng account/profile.
- Quota **Running On-Demand G and VT instances** ở Region đã chọn ≥ 4 vCPU cho `g6.xlarge` (account mới thường là 0, cần xin tăng trong Service Quotas).
- Một EC2 key pair có sẵn trong Region và file private key trên máy.
- Một subnet có route `0.0.0.0/0` tới Internet Gateway, ở AZ có bán `g6.xlarge`. Ngày 2026-12-19, ở `ap-northeast-1` chỉ có `ap-northeast-1a` và `ap-northeast-1c`, không có `1d`. Kiểm tra lại bằng lệnh:

```bash
aws ec2 describe-instance-type-offerings --region ap-northeast-1 --location-type availability-zone --filters Name=instance-type,Values=g6.xlarge --query 'InstanceTypeOfferings[].Location' --output text
```

```bash
aws ec2 describe-subnets --region ap-northeast-1 --query 'Subnets[].[SubnetId,AvailabilityZone,VpcId,MapPublicIpOnLaunch]' --output table
```

- Kiểm tra AMI mà Terraform sẽ dùng:

```bash
aws ssm get-parameter --region ap-northeast-1 --name /aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id --query Parameter.Value --output text
```

## Tạo hạ tầng

```bash
cd ec2-gpu-lab
cp terraform.tfvars.example terraform.tfvars   # điền subnet_id, key_name, ssh_private_key_path, ssh_cidr
curl -s https://checkip.amazonaws.com          # IP của bạn, thêm /32 vào ssh_cidr
terraform init
terraform validate
terraform plan -out tfplan
```

Xem kỹ plan (1 security group + 2 rule + 1 EC2), rồi mới tạo tài nguyên tính phí:

```bash
terraform apply tfplan
terraform output
```

Output gồm `instance_id`, `public_ip`, `private_ip`, `ssh_command`, `ssh_tunnel_command`. Thời gian bootstrap thường khoảng 10–20 phút (apt + khoảng vài GB wheel PyTorch/CUDA).

## Sau khi SSH

```bash
ssh -i ~/.ssh/my-keypair.pem ubuntu@<public_ip>      # hoặc: $(terraform output -raw ssh_command)
```

Trên EC2, kiểm tra giờ tắt máy ngay:

```bash
systemctl list-timers --all gpu-lab-autostop.timer
```

Cột `LEFT` là thời gian còn lại, `NEXT` là giờ tắt. Đợi bootstrap xong rồi kiểm tra môi trường:

```bash
cloud-init status --wait
cat /var/lib/gpu-lab/bootstrap.status
grep '\[gpu-lab\]' /var/log/cloud-init-output.log
gpu-lab-check
```

## Clone project và chạy Qwen OCR

Trên EC2:

```bash
cd ~/labs
git clone https://github.com/finbertmds/ai-engineering-hub.git
cd ai-engineering-hub/qwen-2.5VL-ocr
git log --oneline -1
```

Clone chỉ lấy những gì **đã push** lên GitHub. Commit local chưa push hoặc thay đổi chưa commit sẽ không có trên EC2. Nếu repo private, dùng `gh auth login` hoặc một fine-grained token chỉ đọc khi clone. Đừng lưu token vào repo hay vào user data. Lấy bản mới về sau bằng `git pull`.

Chạy app trong `tmux` để app không dừng khi SSH rớt:

```bash
tmux new -s qwen
qwen-ocr-run
```

Thoát tmux mà app vẫn chạy: `Ctrl-b d`. Vào lại: `tmux attach -t qwen`. Dừng app: `Ctrl-c` trong tmux.

Lần chạy đầu, spinner "Loading model..." sẽ tải checkpoint khoảng 16–17 GB (BF16, 5 shard safetensors) vào `HF_HOME`. Khi tải xong, model load lên GPU khoảng 16–17 GB VRAM. Các lần sau đọc từ cache trên EBS. Muốn xem tiến độ tải riêng trước khi mở app (tùy chọn):

```bash
~/venvs/qwen-ocr/bin/hf download Qwen/Qwen2.5-VL-7B-Instruct
du -sh "$HF_HOME"
```

Trên máy local, mở SSH tunnel ở terminal khác rồi vào http://localhost:8501:

```bash
ssh -i ~/.ssh/my-keypair.pem -N -L 8501:127.0.0.1:8501 ubuntu@<public_ip>   # = terraform output -raw ssh_tunnel_command
```

Theo dõi VRAM trên EC2: `watch -n 2 nvidia-smi`.

## Thử Full Page OCR và Text Spotting

Có thể dùng bất kỳ ảnh JPG/PNG có chữ nào trên máy bạn, ví dụ ảnh chụp hóa đơn hoặc screenshot. Hoặc tạo một ảnh mẫu trên EC2 rồi tải về:

```bash
~/venvs/qwen-ocr/bin/python - <<'EOF'
from PIL import Image, ImageDraw, ImageFont
img = Image.new("RGB", (1200, 600), "white")
d = ImageDraw.Draw(img)
font = ImageFont.truetype("NotoSansCJK-Regular.ttc", 40)
lines = ["INVOICE #2026-1219", "Qwen 2.5 VL OCR test on AWS g6.xlarge", "Tổng cộng: 1.250.000 VND", "日本語テキスト認識テスト"]
for i, t in enumerate(lines):
    d.text((60, 60 + i * 120), t, fill="black", font=font)
img.save("/home/ubuntu/labs/sample-ocr.png")
print("saved /home/ubuntu/labs/sample-ocr.png")
EOF
```

```bash
scp -i ~/.ssh/my-keypair.pem ubuntu@<public_ip>:labs/sample-ocr.png .
```

Trong UI:

1. **Full Page OCR**: sidebar → *Upload an image* → chọn ảnh → giữ mode *Full Page OCR* → **Extract Text**. Kết quả là văn bản thuần ở mục *Extracted Text*.
2. **Text Spotting**: chọn mode *Text Spotting* → **Spot Text**. Kết quả là ảnh có bounding box xanh lá kèm JSON `bbox_2d`/`text_content` bên phải.

Log ở cửa sổ tmux phải có dòng `[gpu-lab] ... attn_implementation=sdpa`. App để `max_new_tokens=4096` và không giới hạn `max_pixels`. Ảnh rất lớn có thể chạy lâu hoặc hết VRAM trên L4 (`CUDA out of memory`). Khi đó, thu nhỏ ảnh (ví dụ cạnh dài ≤ 2000 px) rồi thử lại.

## Tự dừng sau 4 tiếng

- `gpu-lab-autostop.timer` dùng `OnBootSec=4h` và đã `enable --now` từ user data, nên tự kích hoạt lại ở mỗi lần boot. Khi hết giờ, `gpu-lab-autostop.service` gọi `systemctl poweroff`. Vì `instance_initiated_shutdown_behavior = "stop"`, EC2 chuyển sang `stopped` và EBS (cùng HF cache, venv, repo đã clone) được giữ lại.
- 4 giờ tính từ lúc **OS boot**, gồm cả thời gian cài package và tải model, không phải từ lúc bạn SSH.
- **Reboot hoặc Stop rồi Start sẽ bắt đầu lại bộ đếm 4 giờ.** Đóng SSH không làm dừng máy.
- Timer chạy trong OS. Nếu máy treo hoặc cloud-init hỏng trước bước 1, hãy Stop thủ công.
- Kiểm tra giờ tắt bất cứ lúc nào: `systemctl list-timers --all gpu-lab-autostop.timer`. Tắt sớm: `sudo systemctl start gpu-lab-autostop.service`.

## Stop, Start, dọn lab

Chạy trên máy local:

```bash
ID=$(terraform output -raw instance_id)
aws ec2 stop-instances --region ap-northeast-1 --instance-ids "$ID"
aws ec2 start-instances --region ap-northeast-1 --instance-ids "$ID"
aws ec2 wait instance-running --region ap-northeast-1 --instance-ids "$ID"
terraform apply -refresh-only -auto-approve && terraform output ssh_tunnel_command   # IP công khai đổi sau Start
```

Sau khi Start, cloud-init không chạy lại bootstrap, timer tự bật lại, còn venv/cache/repo vẫn nguyên. Chỉ cần SSH, `tmux new -s qwen`, rồi `qwen-ocr-run`.

**Chi phí:** khi `stopped`, EC2 không tính giờ chạy nhưng **EBS gp3 100 GiB vẫn tính phí** (khoảng 8–10 USD/tháng tùy Region), cộng với Public IPv4 nếu máy đang chạy. Học xong thì dọn hết:

```bash
terraform destroy
```

Lệnh này xóa EC2, root EBS (gồm HF cache và repo đã clone) và security group. Key pair và subnet có sẵn được giữ nguyên.

Lưu ý: đổi `cloud-init.yaml.tftpl`, các phiên bản package trong `main.tf`, `instance_type` (đổi tại chỗ, cần stop) hoặc `subnet_id` sẽ khiến plan thay thế hoặc sửa EC2. Đổi user data sẽ **tạo EC2 mới** (`user_data_replace_on_change = true`) và mất cache. AMI mới trên SSM không tự thay máy (`ignore_changes = [ami]`). Muốn lên AMI mới thì chạy `terraform apply -replace=aws_instance.lab`.

## Đổi lab và cấu hình VRAM đề xuất

Một EC2 phục vụ một lab mỗi lần. Clone lab khác vào `~/labs`, tạo venv riêng trong `~/venvs/<lab>`, dừng app cũ trước khi chạy app mới (dùng chung GPU). Nếu lab cần GPU lớn hơn, đổi `instance_type`/`root_volume_size` trong `terraform.tfvars` rồi `plan`/`apply`.

Ước lượng VRAM: **tham số × 2 byte (BF16)** cho trọng số, cộng thêm 20–30% cho vision token, KV cache và activation. Kích thước checkpoint lấy theo model card trên Hugging Face:

| Model | Tham số | Trọng số BF16 | Cấu hình đề xuất | Root EBS |
| --- | --- | --- | --- | --- |
| `Qwen/Qwen2.5-VL-3B-Instruct` | ~3.8B | ~7.5 GB | `g6.xlarge` (L4 24 GB), dư nhiều | 100 GiB |
| `Qwen/Qwen2.5-VL-7B-Instruct` (lab này) | ~8.3B | ~16.6 GB | `g6.xlarge` (L4 24 GB). Còn ~6 GB cho ảnh/token. Ảnh lớn thì giới hạn kích thước. `g6.2xlarge` nếu cần 32 GiB RAM | 100 GiB |
| `Qwen/Qwen2.5-VL-32B-Instruct` | ~33.5B | ~67 GB | BF16: `g6e.12xlarge` (4x L40S, 192 GB) hoặc `g6.12xlarge` (4x L4, 96 GB, chật). Bản `-AWQ` (~20 GB): `g6e.xlarge` (L40S 48 GB) | 200 GiB |
| `Qwen/Qwen2.5-VL-72B-Instruct` | ~73.4B | ~147 GB | BF16: `g6e.12xlarge` (4x L40S, 192 GB) hoặc `p5`/`p4d`. Bản `-AWQ` (~40 GB): `g6e.xlarge` chật, nên dùng `g6e.2xlarge`/`g6e.12xlarge` | 300 GiB |

Ghi chú khi chọn GPU:

- `g6e.xlarge`: 1x L40S 48 GB, 4 vCPU, 32 GiB RAM. `g6.12xlarge`: 4x L4 (tổng 96 GB). `g6e.12xlarge`: 4x L40S (tổng 192 GB). App dùng `device_map="auto"`, nên tự chia model qua nhiều GPU trong một máy.
- L4, L40S, A10G, A100 và H100 đều hỗ trợ BF16 và SDPA. T4 (`g4dn`) **không** hỗ trợ BF16, nên `gpu-lab-check` sẽ báo lỗi.
- Bản AWQ cần thêm package `autoawq` và phải sửa `checkpoint` trong app. Đó là thay đổi của lab, không phải của hạ tầng này.
- Mỗi loại instance cần quota vCPU tương ứng (G/VT hoặc P) và phải có trong AZ của subnet. Kiểm tra bằng lệnh `describe-instance-type-offerings` ở trên.

## Đã kiểm tra và cần EC2 thật để xác nhận

| Hạng mục | Cách kiểm tra |
| --- | --- |
| HCL format, cú pháp, kiểu biến, render `templatefile()` | `terraform fmt -check -recursive`, `terraform init -backend=false`, `terraform validate`, `terraform plan` |
| AMI từ SSM, AZ có `g6.xlarge`, quota | `terraform plan`/`apply` trên account thật |
| Driver DLAMI, cài torch cu124, BF16/SDPA, import Qwen2.5-VL | Bootstrap trên EC2 thật: `gpu-lab-check`, log cloud-init |
| Tải checkpoint, Full Page OCR, Text Spotting, VRAM thực tế | Chạy app trên EC2 thật qua SSH tunnel |
| Timer tắt máy sau 4 giờ → `stopped` | Quan sát trên EC2 Console sau 4 giờ, lần đầu nên kiểm tra thủ công |
