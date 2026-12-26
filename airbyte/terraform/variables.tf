# Input variables of the Airbyte lab. Lifecycle variables (session length,
# stop timeout) live in lifecycle.tf, like in the TiDB and Dremio labs.

variable "account_id" {
  description = "ID of the AWS account allowed to host the Airbyte lab (12 digits)."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "The AWS account ID must have exactly 12 digits."
  }
}

variable "region" {
  description = "AWS region for every lab resource. Must match the TiDB lab region when Airbyte joins the TiDB lab VPC."
  type        = string
  default     = "ap-northeast-1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "Enter a valid AWS region name, for example ap-northeast-1."
  }
}

variable "name" {
  description = "Name prefix for lab resources and value of the AirbyteLabCluster tag."
  type        = string
  default     = "airbyte-lab"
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
    EC2 type of the single Airbyte node (abctl: kind cluster with every Airbyte service and
    the connector pods of running syncs). Default m6i.xlarge = 4 vCPU / 16 GiB, the size of the
    worker node in the design document (m5.xlarge). Airbyte needs at least 4 CPUs / 8 GB
    (2 CPUs / 8 GB with low_resource_mode).
  EOT
  type        = string
  default     = "m6i.xlarge"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[.][a-z0-9]+$", var.instance_type))
    error_message = "instance_type must look like an EC2 instance type, for example m6i.xlarge."
  }
}

variable "low_resource_mode" {
  description = "Install Airbyte with `abctl local install --low-resource-mode` (2 CPUs / 8 GB; Connector Builder unavailable)."
  type        = bool
  default     = false
  nullable    = false
}

variable "root_volume_gb" {
  description = "Root gp3 volume (OS only: Docker data-root and Airbyte data live on the data volume)."
  type        = number
  default     = 30
  nullable    = false

  validation {
    condition     = var.root_volume_gb >= 20 && var.root_volume_gb <= 1024 && floor(var.root_volume_gb) == var.root_volume_gb
    error_message = "root_volume_gb must be a whole number from 20 to 1024."
  }
}

variable "data_volume_gb" {
  description = "Separate encrypted gp3 volume mounted at /airbyte-data: Docker data-root (kind node, images), abctl home (Airbyte Postgres metadata DB volume)."
  type        = number
  default     = 100
  nullable    = false

  validation {
    condition     = var.data_volume_gb >= 50 && var.data_volume_gb <= 16384 && floor(var.data_volume_gb) == var.data_volume_gb
    error_message = "data_volume_gb must be a whole number from 50 to 16384 (Airbyte and connector images need tens of GB)."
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
  description = "Take a final EBS snapshot of the data volume when Terraform destroys it (keeps the metadata DB after destroy; billed until deleted)."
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

# --- Airbyte -----------------------------------------------------------------------

variable "abctl_version" {
  description = "abctl release installed on the node (GitHub airbytehq/abctl). v0.30.4 was the latest release on 2026-12-17."
  type        = string
  default     = "v0.30.4"
  nullable    = false

  validation {
    condition     = can(regex("^v[0-9]+[.][0-9]+[.][0-9]+$", var.abctl_version))
    error_message = "abctl_version must look like v0.30.4."
  }
}

variable "abctl_sha256" {
  description = "SHA-256 of abctl-<version>-linux-amd64.tar.gz from the release's abctl_<version>_checksums.txt. The bootstrap refuses a download that does not match."
  type        = string
  default     = "bcd46d55d5e515fc2ccc92cd67d493825640c2977fb2d3dd81a5c965ef545534"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.abctl_sha256))
    error_message = "abctl_sha256 must be 64 lowercase hex characters."
  }
}

variable "airbyte_chart_version" {
  description = <<-EOT
    Airbyte Helm chart V2 version passed to `abctl local install --chart-version` (chart version =
    platform version since 2.x). Default 2.1.1: latest patch of 2.1, the version running in the
    project's DEV environment (Airbyte 2.1.0, レポート.xlsx). Upgrading is one-way: snapshot first.
  EOT
  type        = string
  default     = "2.1.1"
  nullable    = false

  validation {
    condition     = can(regex("^2[.][0-9]+[.][0-9]+$", var.airbyte_chart_version))
    error_message = "airbyte_chart_version must be a Helm chart V2 version such as 2.1.1 (abctl >= 0.30 installs chart V2)."
  }
}

variable "airbyte_port" {
  description = "Host port of the Airbyte UI and API (abctl --port)."
  type        = number
  default     = 8000
  nullable    = false

  validation {
    condition     = var.airbyte_port >= 1024 && var.airbyte_port <= 65535 && floor(var.airbyte_port) == var.airbyte_port
    error_message = "airbyte_port must be an unprivileged TCP port (1024-65535)."
  }
}

variable "airbyte_ingress_host" {
  description = <<-EOT
    Optional FQDN passed to `abctl local install --host` (abctl then also accepts localhost and
    host.docker.internal). Null (default): no --host. If Airflow gets HTTP 404 when calling the API by
    private IP, set it to the node's private DNS name (ip-10-42-1-20.<region>.compute.internal) and
    use that name in the airflow stack's airbyte_api_url.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.airbyte_ingress_host == null || can(regex("^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$", var.airbyte_ingress_host))
    error_message = "airbyte_ingress_host must be a lowercase host name (no scheme, no port), or null."
  }
}

variable "admin_email" {
  description = <<-EOT
    Email of the Airbyte admin (login name). The node completes the Airbyte first-run setup with it
    (the /setup page never appears) and stores it in SSM as <credentials_parameter_prefix>/email.
    Later changes: terraform apply, then `lab.py configure`. Null: set the email on the /setup page.
    Required with enable_public_https. Airbyte generates the password; it never enters Terraform.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.admin_email == null || can(regex("^[A-Za-z0-9._%+-]+@([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?[.])+[A-Za-z]{2,}$", var.admin_email))
    error_message = "admin_email must be an email address such as admin@example.com, or null."
  }
}

variable "auth_enabled" {
  description = "Airbyte login (Helm value global.auth.enabled). False: anyone who reaches the UI is admin, so it is refused together with an HTTPS endpoint open to the whole Internet."
  type        = bool
  default     = true
  nullable    = false
}

variable "max_sync_workers" {
  description = "Airbyte worker.maxSyncWorkers: syncs running at the same time (chart default 5). 2 keeps a 16 GiB node from running out of memory."
  type        = number
  default     = 2
  nullable    = false

  validation {
    condition     = var.max_sync_workers >= 1 && var.max_sync_workers <= 20 && floor(var.max_sync_workers) == var.max_sync_workers
    error_message = "max_sync_workers must be a whole number from 1 to 20."
  }
}

variable "use_s3_storage" {
  description = "Store Airbyte logs, state and workload output in the S3 state/logs bucket (global.storage.type = s3, instanceProfile auth), as in the design document. False keeps them in the bundled MinIO on the data volume."
  type        = bool
  default     = true
  nullable    = false
}

variable "sync_drain_seconds" {
  description = "On stop, how long to wait for running sync jobs to finish before the kind node is stopped (interrupted syncs are retried by Airbyte on the next run)."
  type        = number
  default     = 120
  nullable    = false

  validation {
    condition     = var.sync_drain_seconds >= 0 && var.sync_drain_seconds <= 1800 && floor(var.sync_drain_seconds) == var.sync_drain_seconds
    error_message = "sync_drain_seconds must be a whole number from 0 to 1800."
  }
}

variable "airbyte_stop_timeout_seconds" {
  description = "Time the kind node container (Airbyte, Postgres, Temporal) gets to shut down (docker stop -t) before it is killed."
  type        = number
  default     = 180
  nullable    = false

  validation {
    condition     = var.airbyte_stop_timeout_seconds >= 30 && var.airbyte_stop_timeout_seconds <= 900 && floor(var.airbyte_stop_timeout_seconds) == var.airbyte_stop_timeout_seconds
    error_message = "airbyte_stop_timeout_seconds must be a whole number from 30 to 900."
  }
}

variable "first_boot_guard" {
  description = "On the very first boot (right after terraform apply, before any session exists) schedule an OS shutdown after session_duration_minutes. `lab.py start` cancels it."
  type        = bool
  default     = true
  nullable    = false
}

# --- Network ---------------------------------------------------------------------

variable "existing_subnet_id" {
  description = <<-EOT
    Null (default): create a dedicated VPC with one public subnet, IGW and S3 gateway endpoint.
    Set it to place Airbyte in an existing subnet, e.g. the TiDB lab subnet
    (`terraform -chdir=../tidb/terraform output -raw subnet_id`), so Airbyte, Airflow, Dremio and
    TiDB talk over private IPs. The subnet needs outbound Internet (public IP + IGW, or NAT).
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.existing_subnet_id == null || can(regex("^subnet-[0-9a-f]{8,17}$", var.existing_subnet_id))
    error_message = "existing_subnet_id must look like subnet-0123456789abcdef0, or be null."
  }
}

variable "associate_public_ip" {
  description = "Give the node a public IPv4 (outbound only: no inbound rule is ever opened to the Internet). Set false only in a subnet with NAT."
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
  description = "IPv4 CIDR of the dedicated VPC. Default avoids TiDB lab 10.42, Dremio lab 10.43, Airflow lab 10.45 and the platform VPCs 10.10/10.20/10.30."
  type        = string
  default     = "10.44.0.0/16"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28
    error_message = "vpc_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "subnet_cidr" {
  description = "IPv4 CIDR of the dedicated public subnet; must sit inside vpc_cidr."
  type        = string
  default     = "10.44.1.0/24"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0)) && tonumber(split("/", var.subnet_cidr)[1]) >= 16 && tonumber(split("/", var.subnet_cidr)[1]) <= 28
    error_message = "subnet_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "enable_s3_gateway_endpoint" {
  description = "Add a (free) S3 gateway endpoint to the dedicated VPC. Ignored with existing_subnet_id."
  type        = bool
  default     = true
  nullable    = false
}

variable "client_ingress_cidrs" {
  description = "Private IPv4 CIDRs allowed to reach the Airbyte UI/API port. Empty by default (SSM port forwarding). /0 is refused. Airflow access is granted by the airflow stack on this stack's security group instead."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.client_ingress_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")])
    error_message = "client_ingress_cidrs must be IPv4 CIDRs and must not be /0 (Airbyte must not be public)."
  }
}

# --- TiDB integration ------------------------------------------------------------

variable "tidb_security_group_id" {
  description = <<-EOT
    Optional security group of the TiDB SQL endpoint in the SAME VPC as Airbyte (TiDB lab:
    `terraform -chdir=../tidb/terraform output -raw security_group_id`). When set, this stack adds
    ONE ingress rule to that group: TCP tidb_sql_port from the Airbyte security group (connector
    pods leave the node with its address). TiDB code and state are untouched.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.tidb_security_group_id == null || can(regex("^sg-[0-9a-f]{8,17}$", var.tidb_security_group_id))
    error_message = "tidb_security_group_id must look like sg-0123456789abcdef0, or be null."
  }
}

variable "tidb_sql_port" {
  description = "TiDB SQL port opened to Airbyte (4000 for TiDB, 6000 for TiProxy)."
  type        = number
  default     = 4000
  nullable    = false

  validation {
    condition     = var.tidb_sql_port >= 1 && var.tidb_sql_port <= 65535 && floor(var.tidb_sql_port) == var.tidb_sql_port
    error_message = "tidb_sql_port must be a TCP port number."
  }
}

# --- S3 ----------------------------------------------------------------------------

variable "bucket_force_destroy" {
  description = "Let terraform destroy delete the state/logs and destination buckets even if they still hold objects."
  type        = bool
  default     = false
  nullable    = false
}

variable "s3_source_bucket_names" {
  description = "Existing buckets in this account that Airbyte S3 source connectors may read (read-only), e.g. for the S3 -> TiDB flow."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for b in var.s3_source_bucket_names : can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", b))])
    error_message = "s3_source_bucket_names must contain valid S3 bucket names (no ARNs, no wildcards)."
  }
}

# --- Cross-account access (only when Airflow/Dremio live in another account) --------

variable "destination_reader_role_arns" {
  description = "Node roles in OTHER accounts (Airflow, Dremio) that may read the destination bucket. Empty: no cross-account access. In the same account the reader's own role policy is enough."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for arn in var.destination_reader_role_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", arn))])
    error_message = "destination_reader_role_arns must contain IAM role ARNs such as arn:aws:iam::123456789012:role/airflow-lab-node (no wildcards)."
  }
}

variable "credentials_reader_role_arns" {
  description = "Airflow node roles in OTHER accounts that may read the Airbyte client-id/client-secret. When set, a <name>-credentials-reader role is created; pass output credentials_reader_role_arn to the airflow stack."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for arn in var.credentials_reader_role_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", arn))])
    error_message = "credentials_reader_role_arns must contain IAM role ARNs such as arn:aws:iam::123456789012:role/airflow-lab-node (no wildcards)."
  }
}

variable "extra_tags" {
  description = "Additional tags merged into the common tags of every resource."
  type        = map(string)
  default     = {}
  nullable    = false
}
