locals {
  # Public SSM parameter maintained by AWS for the DLAMI Base OSS Nvidia Driver GPU AMI.
  dlami_ssm_parameter = "/aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id"
  ami_id              = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.dlami[0].insecure_value

  lab_user = "ubuntu"
  hf_home  = "/home/ubuntu/gpu-lab/hf-cache"

  # Qwen 2.5 VL OCR stack. Ubuntu 22.04 ships Python 3.10.
  # torch cu124 wheels bundle the CUDA 12.4 runtime and need NVIDIA driver >= 525 (CUDA 12 minor-version compatibility).
  qwen_ocr = {
    # The repo is cloned on the instance after boot; Terraform does not sync any code.
    app_dir             = "/home/ubuntu/labs/ai-engineering-hub/qwen-2.5VL-ocr"
    venv_dir            = "/home/ubuntu/venvs/qwen-ocr"
    torch_index_url     = "https://download.pytorch.org/whl/cu124"
    torch_version       = "2.6.0+cu124"
    torchvision_version = "0.21.0+cu124"
    min_driver_major    = 525
    transformers        = "4.51.3"
    accelerate          = "1.6.0"
    huggingface_hub     = "0.36.0"
    streamlit           = "1.50.0"
    pillow              = "11.3.0"
    openai              = "1.109.1"
  }

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    lab_user = local.lab_user
    hf_home  = local.hf_home
    qwen     = local.qwen_ocr
  })
}

data "aws_ssm_parameter" "dlami" {
  count = var.ami_id == null ? 1 : 0
  name  = local.dlami_ssm_parameter
}

data "aws_subnet" "selected" {
  id = var.subnet_id
}

resource "aws_security_group" "lab" {
  name_prefix = "ec2-gpu-lab-"
  description = "GPU lab: SSH from one /32 only. Streamlit stays on 127.0.0.1 behind an SSH tunnel."
  vpc_id      = data.aws_subnet.selected.vpc_id

  tags = { Name = "ec2-gpu-lab-${var.lab_name}" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.lab.id
  description       = "SSH from the operator IP"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ssh_cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.lab.id
  description       = "Outbound for apt, pip and Hugging Face downloads"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_instance" "lab" {
  ami                                  = local.ami_id
  instance_type                        = var.instance_type
  subnet_id                            = var.subnet_id
  associate_public_ip_address          = var.associate_public_ip_address
  vpc_security_group_ids               = [aws_security_group.lab.id]
  key_name                             = var.key_name
  instance_initiated_shutdown_behavior = "stop"
  user_data                            = local.user_data
  user_data_replace_on_change          = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "ec2-gpu-lab-${var.lab_name}-root" }
  }

  # A newer DLAMI published to SSM must not silently replace the instance and its model cache.
  lifecycle {
    ignore_changes = [ami]
  }

  tags = { Name = "ec2-gpu-lab-${var.lab_name}" }
}
