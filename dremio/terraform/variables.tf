# Input variables of the Dremio lab. Lifecycle variables (session length, stop
# timeout) live in lifecycle.tf, like in the TiDB lab.

variable "account_id" {
  description = "ID of the AWS account allowed to host the Dremio lab (12 digits)."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "The AWS account ID must have exactly 12 digits."
  }
}

variable "region" {
  description = "AWS region for every lab resource. Must be the TiDB lab region when Dremio joins the TiDB lab VPC."
  type        = string
  default     = "ap-northeast-1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "Enter a valid AWS region name, for example ap-northeast-1."
  }
}

variable "name" {
  description = "Name prefix for lab resources and value of the DremioLabCluster tag."
  type        = string
  default     = "dremio-lab"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.name))
    error_message = "The name must start with a lowercase letter and contain 3-21 lowercase letters, digits or hyphens."
  }
}

variable "environment" {
  description = "Value of the Environment tag (design document tagging rule: prod | stg | dev; lab by default)."
  type        = string
  default     = "lab"
  nullable    = false

  validation {
    condition     = contains(["lab", "dev", "stg", "prod"], var.environment)
    error_message = "environment must be one of lab, dev, stg, prod."
  }
}

# --- Compute ---------------------------------------------------------------------

variable "instance_type" {
  description = <<-EOT
    EC2 type of the single Dremio node (coordinator + executor in one process).
    Needs x86_64 and at least 16 GiB memory. Default r6i.2xlarge = 8 vCPU / 64 GiB, the lower
    bound of the executor memory Dremio recommends (64-128 GB); the PoC ran on 8 GB and failed
    on heavy queries.
  EOT
  type        = string
  default     = "r6i.2xlarge"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[.][a-z0-9]+$", var.instance_type))
    error_message = "instance_type must look like an EC2 instance type, for example r6i.2xlarge."
  }
}

variable "root_volume_gb" {
  description = "Root gp3 volume (OS, Docker engine and the Dremio image)."
  type        = number
  default     = 30
  nullable    = false

  validation {
    condition     = var.root_volume_gb >= 20 && var.root_volume_gb <= 1024 && floor(var.root_volume_gb) == var.root_volume_gb
    error_message = "root_volume_gb must be a whole number from 20 to 1024."
  }
}

variable "data_volume_gb" {
  description = "Separate encrypted gp3 data volume mounted at /dremio-data: Dremio KV metadata store, distributed store (reflections, uploads, job results), spill and logs."
  type        = number
  default     = 100
  nullable    = false

  validation {
    condition     = var.data_volume_gb >= 20 && var.data_volume_gb <= 16384 && floor(var.data_volume_gb) == var.data_volume_gb
    error_message = "data_volume_gb must be a whole number from 20 to 16384."
  }
}

variable "data_volume_iops" {
  description = "gp3 IOPS of the data volume (3000 is included in the gp3 price)."
  type        = number
  default     = 3000
  nullable    = false

  validation {
    condition     = var.data_volume_iops >= 3000 && var.data_volume_iops <= 16000 && floor(var.data_volume_iops) == var.data_volume_iops
    error_message = "data_volume_iops must be a whole number from 3000 to 16000."
  }
}

variable "data_volume_throughput" {
  description = "gp3 throughput (MiB/s) of the data volume (125 is included in the gp3 price)."
  type        = number
  default     = 125
  nullable    = false

  validation {
    condition     = var.data_volume_throughput >= 125 && var.data_volume_throughput <= 1000 && floor(var.data_volume_throughput) == var.data_volume_throughput
    error_message = "data_volume_throughput must be a whole number from 125 to 1000."
  }
}

variable "data_volume_final_snapshot" {
  description = "Take a final EBS snapshot of the data volume when Terraform destroys it (keeps metadata after destroy; the snapshot is billed until you delete it)."
  type        = bool
  default     = false
  nullable    = false
}

variable "ami_id" {
  description = "Optional AMI ID override (Amazon Linux 2023 x86_64 expected). Null uses the latest AL2023 AMI from SSM Parameter Store."
  type        = string
  default     = null

  validation {
    condition     = var.ami_id == null || can(regex("^ami-[0-9a-f]{8,17}$", var.ami_id))
    error_message = "ami_id must look like ami-0123456789abcdef0, or be null."
  }
}

# --- Dremio ----------------------------------------------------------------------

variable "dremio_image" {
  description = <<-EOT
    Dremio Community (OSS) container image, pinned by digest so every boot runs the same bits.
    Default: dremio/dremio-oss 26.0.5 (the newest OSS tag on Docker Hub, checked 2026-12-17),
    manifest-list digest read from Docker Hub. Upgrading Dremio is a one-way metadata change:
    back up /dremio-data first (see docs/troubleshooting.md).
  EOT
  type        = string
  default     = "dremio/dremio-oss:26.0.5@sha256:b030b5dbffe2c789de51543763551c6b1fb6737c1030172a3a2d3b83c031588a"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$", var.dremio_image))
    error_message = "dremio_image must be pinned by digest, for example dremio/dremio-oss:26.0.5@sha256:<64 hex>."
  }
}

variable "dremio_memory" {
  description = <<-EOT
    Optional fixed JVM memory in MiB. Null (default) sizes memory at every start from the
    instance RAM: reserve max(2 GiB, 1/8 RAM) for OS and Docker, heap = 1/4 of the rest
    (2-16 GiB), direct memory = the remainder. Set both values to override.
  EOT
  type = object({
    heap_mb   = number
    direct_mb = number
  })
  default = null

  validation {
    condition = var.dremio_memory == null || try(
      var.dremio_memory.heap_mb >= 2048 && var.dremio_memory.heap_mb <= 65536 &&
      var.dremio_memory.direct_mb >= 2048 && var.dremio_memory.direct_mb <= 1048576 &&
      floor(var.dremio_memory.heap_mb) == var.dremio_memory.heap_mb &&
      floor(var.dremio_memory.direct_mb) == var.dremio_memory.direct_mb,
      false
    )
    error_message = "dremio_memory.heap_mb must be 2048-65536 and direct_mb 2048-1048576 (whole MiB), or dremio_memory null."
  }
}

variable "dremio_stop_timeout_seconds" {
  description = "Time Dremio gets to shut down gracefully (docker stop -t) before it is killed."
  type        = number
  default     = 120
  nullable    = false

  validation {
    condition     = var.dremio_stop_timeout_seconds >= 30 && var.dremio_stop_timeout_seconds <= 600 && floor(var.dremio_stop_timeout_seconds) == var.dremio_stop_timeout_seconds
    error_message = "dremio_stop_timeout_seconds must be a whole number from 30 to 600."
  }
}

variable "first_boot_guard" {
  description = "On the very first boot (right after terraform apply, before any session exists) schedule an OS shutdown after session_duration_minutes. `lab.py start` cancels it because the AWS-side schedule takes over."
  type        = bool
  default     = true
  nullable    = false
}

# --- Network ---------------------------------------------------------------------

variable "existing_subnet_id" {
  description = <<-EOT
    Null (default): create a dedicated VPC with one public subnet, IGW and S3 gateway endpoint.
    Set it to place Dremio in an existing subnet instead, e.g. the TiDB lab subnet
    (`terraform -chdir=../tidb/terraform output -raw subnet_id`). The subnet needs outbound
    Internet (public IP + IGW, or NAT) for SSM and Docker Hub.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.existing_subnet_id == null || can(regex("^subnet-[0-9a-f]{8,17}$", var.existing_subnet_id))
    error_message = "existing_subnet_id must look like subnet-0123456789abcdef0, or be null."
  }
}

variable "associate_public_ip" {
  description = "Give the node a public IPv4 (outbound only: no inbound rule is ever opened to the Internet). Set false only in an existing subnet that has a NAT Gateway or VPC endpoints."
  type        = bool
  default     = true
  nullable    = false
}

variable "availability_zone" {
  description = "AZ of the dedicated subnet. Null selects the first available AZ. Ignored with existing_subnet_id."
  type        = string
  default     = null

  validation {
    condition     = var.availability_zone == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9][a-z]$", var.availability_zone))
    error_message = "Enter a valid Availability Zone name, for example ap-northeast-1a, or leave it null."
  }
}

variable "vpc_cidr" {
  description = "IPv4 CIDR of the dedicated VPC. Default avoids the TiDB lab (10.42.0.0/16) and the data platform VPCs (10.10/10.20/10.30.0.0/16) so peering stays possible."
  type        = string
  default     = "10.43.0.0/16"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28
    error_message = "vpc_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "subnet_cidr" {
  description = "IPv4 CIDR of the dedicated public subnet; must sit inside vpc_cidr."
  type        = string
  default     = "10.43.1.0/24"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0)) && tonumber(split("/", var.subnet_cidr)[1]) >= 16 && tonumber(split("/", var.subnet_cidr)[1]) <= 28
    error_message = "subnet_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "enable_s3_gateway_endpoint" {
  description = "Add a (free) S3 gateway endpoint to the dedicated VPC so S3 reads stay on the AWS network. Ignored with existing_subnet_id."
  type        = bool
  default     = true
  nullable    = false
}

variable "client_ingress_cidrs" {
  description = "Private IPv4 CIDRs (VPN, peered VPC, BI tool hosts) allowed to reach Dremio Web UI 9047, JDBC/ODBC 31010 and Arrow Flight 32010. Empty by default: use SSM port forwarding. /0 is refused."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.client_ingress_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")])
    error_message = "client_ingress_cidrs must be IPv4 CIDRs and must not be /0 (Dremio must not be public)."
  }
}

variable "client_ingress_security_group_ids" {
  description = "Security groups (same VPC or peered VPC in the same region) allowed to reach Dremio ports 9047, 31010 and 32010."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for id in var.client_ingress_security_group_ids : can(regex("^sg-[0-9a-f]{8,17}$", id))])
    error_message = "client_ingress_security_group_ids must contain IDs like sg-0123456789abcdef0."
  }
}

# --- TiDB integration ------------------------------------------------------------

variable "tidb_security_group_id" {
  description = <<-EOT
    Optional security group of the TiDB SQL endpoint in the SAME VPC as Dremio (TiDB lab:
    `terraform -chdir=../tidb/terraform output -raw security_group_id`). When set, this stack
    adds ONE ingress rule to that group: TCP tidb_sql_port from the Dremio security group.
    The rule is owned by this stack and removed by its destroy; TiDB code and state are untouched.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.tidb_security_group_id == null || can(regex("^sg-[0-9a-f]{8,17}$", var.tidb_security_group_id))
    error_message = "tidb_security_group_id must look like sg-0123456789abcdef0, or be null."
  }
}

variable "tidb_sql_port" {
  description = "TiDB SQL port opened to Dremio (4000 for TiDB, 6000 for TiProxy)."
  type        = number
  default     = 4000
  nullable    = false

  validation {
    condition     = var.tidb_sql_port >= 1 && var.tidb_sql_port <= 65535 && floor(var.tidb_sql_port) == var.tidb_sql_port
    error_message = "tidb_sql_port must be a TCP port number."
  }
}

# --- S3 sources ------------------------------------------------------------------

variable "create_lab_bucket" {
  description = "Create a private, encrypted lab bucket that Dremio can read as an S3 source (the PoC read files from S3)."
  type        = bool
  default     = true
  nullable    = false
}

variable "bucket_force_destroy" {
  description = "Let terraform destroy delete the lab bucket and the HTTPS access log bucket even if they still hold objects."
  type        = bool
  default     = false
  nullable    = false
}

variable "lab_bucket_allow_write" {
  description = "Also allow Dremio to write/delete objects in the lab bucket (CTAS, reflections on S3). The PoC used S3 read-only."
  type        = bool
  default     = false
  nullable    = false
}

variable "s3_read_bucket_names" {
  description = "Names of existing buckets in this account that Dremio may list and read (read-only)."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for b in var.s3_read_bucket_names : can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", b))])
    error_message = "s3_read_bucket_names must contain valid S3 bucket names (no ARNs, no wildcards)."
  }
}

variable "extra_tags" {
  description = "Additional tags merged into the common tags of every resource."
  type        = map(string)
  default     = {}
  nullable    = false
}
