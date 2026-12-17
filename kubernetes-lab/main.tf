locals {
  region    = "ap-southeast-2"
  bootstrap = file("${path.module}/user-data.sh")
}

provider "aws" {
  region = local.region
  default_tags {
    tags = { Project = "kubernetes-lab" }
  }
}

variable "instance_type" {
  description = "EC2 instance type compatible with the Ubuntu amd64 AMI."
  type        = string
  default     = "t3.small"
}

variable "ssh_cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.ssh_cidr)) && endswith(var.ssh_cidr, "/32")
    error_message = "Use your public IPv4 address with /32."
  }
}

variable "ssh_public_key" {
  type = string
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) ", var.ssh_public_key))
    error_message = "Provide the contents of an OpenSSH public key."
  }
}

data "aws_ami" "ubuntu" {
  owners      = ["099720109477"]
  most_recent = true
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_vpc" "lab" {
  cidr_block           = "10.43.0.0/16"
  enable_dns_hostnames = true
}

resource "aws_subnet" "lab" {
  vpc_id     = aws_vpc.lab.id
  cidr_block = "10.43.1.0/24"
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }
}

resource "aws_route_table_association" "lab" {
  subnet_id      = aws_subnet.lab.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "lab" {
  vpc_id = aws_vpc.lab.id
  ingress {
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = [var.ssh_cidr]
  }
  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_key_pair" "lab" {
  key_name_prefix = "kubernetes-lab-"
  public_key      = trimspace(var.ssh_public_key)
}

resource "aws_instance" "lab" {
  depends_on                           = [aws_route_table_association.lab]
  ami                                  = data.aws_ami.ubuntu.id
  instance_type                        = var.instance_type
  subnet_id                            = aws_subnet.lab.id
  associate_public_ip_address          = true
  vpc_security_group_ids               = [aws_security_group.lab.id]
  key_name                             = aws_key_pair.lab.key_name
  instance_initiated_shutdown_behavior = "stop"
  user_data                            = replace(local.bootstrap, "\r\n", "\n")
  user_data_replace_on_change          = true
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    encrypted             = true
    delete_on_termination = true
  }
  lifecycle {
    ignore_changes = [ami]
  }
  tags = { Name = "kubernetes-lab" }
}

output "instance_id" {
  value = aws_instance.lab.id
}

output "public_ip" {
  description = "Public IPv4 address of the Kubernetes lab EC2 instance."
  value       = aws_instance.lab.public_ip
}

output "region" {
  value = local.region
}
