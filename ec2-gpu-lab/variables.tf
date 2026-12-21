variable "region" {
  description = "AWS Region for the GPU lab. The instance type must be offered in the subnet's Availability Zone."
  type        = string
  default     = "ap-northeast-1"
}

variable "subnet_id" {
  description = "Existing subnet with a route to the Internet (Internet Gateway for SSH from your IP). The security group is created in this subnet's VPC."
  type        = string

  validation {
    condition     = can(regex("^subnet-[0-9a-f]{8,17}$", var.subnet_id))
    error_message = "Provide an existing subnet ID such as subnet-0123456789abcdef0."
  }
}

variable "associate_public_ip_address" {
  description = "Give the instance a public IPv4 address. Keep true when SSH goes over the Internet to a subnet with an Internet Gateway route."
  type        = bool
  default     = true
}

variable "instance_type" {
  description = "x86_64 NVIDIA GPU instance type. g6.xlarge = 1x L4 24 GB VRAM, 4 vCPU, 16 GiB RAM."
  type        = string
  default     = "g6.xlarge"

  validation {
    condition     = can(regex("^(g4dn|g5|g6|g6e|gr6|p3|p4d|p4de|p5|p5e|p5en)\\.[0-9a-z]+$", var.instance_type))
    error_message = "Use an x86_64 NVIDIA GPU instance family supported by the DLAMI (g4dn, g5, g6, g6e, gr6, p3, p4d, p5...)."
  }
}

variable "root_volume_size" {
  description = "Root gp3 EBS size in GiB. Holds the OS, venvs and the Hugging Face cache. Must be at least the AMI snapshot size."
  type        = number
  default     = 100

  validation {
    condition     = var.root_volume_size >= 75 && var.root_volume_size <= 2048
    error_message = "Use 75-2048 GiB. The DLAMI snapshot plus a 7B BF16 checkpoint needs room."
  }
}

variable "ami_id" {
  description = "Optional AMI override. When null, the latest AWS DLAMI Base OSS Nvidia Driver GPU (Ubuntu 22.04, x86_64) is read from the public SSM parameter."
  type        = string
  default     = null

  validation {
    condition     = var.ami_id == null || can(regex("^ami-[0-9a-f]{8,17}$", var.ami_id))
    error_message = "ami_id must look like ami-0123456789abcdef0, or be null."
  }
}

variable "key_name" {
  description = "Name of an existing EC2 key pair in the chosen Region."
  type        = string
}

variable "ssh_private_key_path" {
  description = "Local path of the private key for key_name. Only used to render the SSH and tunnel commands in the outputs."
  type        = string
  default     = "~/.ssh/ec2-gpu-lab.pem"
}

variable "ssh_cidr" {
  description = "Your public IPv4 address with /32. The only source allowed to reach TCP 22."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.ssh_cidr)) && endswith(var.ssh_cidr, "/32") && var.ssh_cidr != "0.0.0.0/32"
    error_message = "Use your public IPv4 address with /32, for example 203.0.113.10/32."
  }
}

variable "lab_name" {
  description = "Short name of the lab currently served by this instance. Used in tags and the Name tag."
  type        = string
  default     = "qwen-ocr"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,30}$", var.lab_name))
    error_message = "Use lowercase letters, digits and dashes, at most 31 characters."
  }
}
