variable "account_id" {
  description = "ID of the AWS account allowed to host the TiDB lab (12 digits)."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "The AWS account ID must have exactly 12 digits."
  }
}

variable "region" {
  description = "AWS region for every lab resource."
  type        = string
  default     = "ap-southeast-2"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "Enter a valid AWS region name, for example ap-southeast-2."
  }
}

variable "name" {
  description = "Name prefix for lab resources and value of the TidbLabCluster tag."
  type        = string
  default     = "tidb-lab"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.name))
    error_message = "The name must start with a lowercase letter and contain 3-21 lowercase letters, digits or hyphens."
  }
}

variable "roles" {
  description = <<-EOT
    EC2 nodes per TiDB role. Keys: pd, tikv, tidb (required, count >= 1), tiflash, tiproxy (optional).
    Node keys are "<role>-<index>" starting at 1, so raising a count only adds nodes.
    Creating an EC2 node does not add it to the TiDB cluster; run deploy/scale-out afterwards.
  EOT
  type = map(object({
    count           = number
    instance_type   = string
    root_volume_gb  = number
    data_volume_gb  = number
    data_iops       = optional(number, 3000)
    data_throughput = optional(number, 125)
  }))
  nullable = false

  default = {
    pd      = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
    tikv    = { count = 1, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
    tidb    = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
    tiflash = { count = 0, instance_type = "r5.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
    tiproxy = { count = 0, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
  }

  validation {
    condition     = alltrue([for role in keys(var.roles) : contains(["pd", "tikv", "tidb", "tiflash", "tiproxy"], role)])
    error_message = "Role keys must be among pd, tikv, tidb, tiflash and tiproxy."
  }

  validation {
    condition     = alltrue([for role in ["pd", "tikv", "tidb"] : contains(keys(var.roles), role) && try(var.roles[role].count >= 1, false)])
    error_message = "Roles pd, tikv and tidb are required and each needs count >= 1."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : r.count >= 0 && r.count <= 9 && floor(r.count) == r.count])
    error_message = "Each role count must be a whole number from 0 to 9."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : can(regex("^[a-z][a-z0-9-]*[.][a-z0-9]+$", r.instance_type))])
    error_message = "Each instance_type must look like an EC2 instance type, for example t3.large."
  }

  validation {
    condition = alltrue([for r in values(var.roles) :
      r.root_volume_gb >= 8 && r.root_volume_gb <= 1024 &&
      r.data_volume_gb >= 10 && r.data_volume_gb <= 16384 &&
      floor(r.root_volume_gb) == r.root_volume_gb && floor(r.data_volume_gb) == r.data_volume_gb
    ])
    error_message = "root_volume_gb must be 8-1024 GiB and data_volume_gb 10-16384 GiB (whole numbers)."
  }

  validation {
    condition = alltrue([for r in values(var.roles) :
      r.data_iops >= 3000 && r.data_iops <= 16000 &&
      r.data_throughput >= 125 && r.data_throughput <= 1000
    ])
    error_message = "gp3 data_iops must be 3000-16000 and data_throughput 125-1000 MiB/s."
  }
}

variable "availability_zone" {
  description = "Availability Zone for the single lab subnet. Null selects the first available AZ in the region."
  type        = string
  default     = null

  validation {
    condition     = var.availability_zone == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9][a-z]$", var.availability_zone))
    error_message = "Enter a valid Availability Zone name, for example ap-southeast-2a, or leave it null."
  }
}

variable "vpc_cidr" {
  description = "IPv4 CIDR block of the dedicated lab VPC."
  type        = string
  default     = "10.42.0.0/16"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28
    error_message = "vpc_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "subnet_cidr" {
  description = "IPv4 CIDR block of the public lab subnet; must sit inside vpc_cidr."
  type        = string
  default     = "10.42.1.0/24"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0)) && tonumber(split("/", var.subnet_cidr)[1]) >= 16 && tonumber(split("/", var.subnet_cidr)[1]) <= 28
    error_message = "subnet_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "ami_id" {
  description = "Optional AMI ID override. Null uses the latest Canonical Ubuntu 22.04 amd64 AMI from SSM Parameter Store."
  type        = string
  default     = null

  validation {
    condition     = var.ami_id == null || can(regex("^ami-[0-9a-f]{8,17}$", var.ami_id))
    error_message = "ami_id must look like ami-0123456789abcdef0, or be null."
  }
}

variable "extra_tags" {
  description = "Additional tags merged into the common tags of every resource."
  type        = map(string)
  default     = {}
  nullable    = false
}
