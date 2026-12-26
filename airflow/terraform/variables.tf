# Input variables of the Airflow lab. Lifecycle variables (session length, stop
# timeout) live in lifecycle.tf, like in the TiDB, Dremio and Airbyte labs.

variable "account_id" {
  description = "ID of the AWS account allowed to host the Airflow lab (12 digits)."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "The AWS account ID must have exactly 12 digits."
  }
}

variable "region" {
  description = "AWS region for every lab resource. Must match the Airbyte/TiDB lab region when Airflow shares their VPC."
  type        = string
  default     = "ap-northeast-1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "Enter a valid AWS region name, for example ap-northeast-1."
  }
}

variable "name" {
  description = "Name prefix for lab resources and value of the AirflowLabCluster tag."
  type        = string
  default     = "airflow-lab"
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
    EC2 type of the single Airflow node (Docker Compose: api-server, scheduler, dag-processor,
    triggerer, Celery worker, Postgres, Redis). Default m6i.large = 2 vCPU / 8 GiB: the official
    Compose stack needs >= 4 GB; lab DAGs only orchestrate (they call the Airbyte API).
  EOT
  type        = string
  default     = "m6i.large"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[.][a-z0-9]+$", var.instance_type))
    error_message = "instance_type must look like an EC2 instance type, for example m6i.large."
  }
}

variable "root_volume_gb" {
  description = "Root gp3 volume (OS only: Docker data-root and Airflow data live on the data volume)."
  type        = number
  default     = 30
  nullable    = false

  validation {
    condition     = var.root_volume_gb >= 20 && var.root_volume_gb <= 1024 && floor(var.root_volume_gb) == var.root_volume_gb
    error_message = "root_volume_gb must be a whole number from 20 to 1024."
  }
}

variable "data_volume_gb" {
  description = "Separate encrypted gp3 volume mounted at /airflow-data: Postgres metadata DB, DAGs, local logs, secrets, Docker data-root (images)."
  type        = number
  default     = 30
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

# --- Airflow -----------------------------------------------------------------------

variable "airflow_version" {
  description = "Apache Airflow version. Default 3.2.2: latest patch of 3.2, the minor running in the project's DEV environment (Airflow 3.2.0, レポート.xlsx). Must match airflow_image."
  type        = string
  default     = "3.2.2"
  nullable    = false

  validation {
    condition     = can(regex("^3[.][0-9]+[.][0-9]+$", var.airflow_version))
    error_message = "airflow_version must be an Airflow 3.x version such as 3.2.2 (this stack uses Airflow 3 components and config)."
  }
}

variable "python_version" {
  description = "Python version of the image and of the constraints file (constraints-<airflow_version>/constraints-<python_version>.txt)."
  type        = string
  default     = "3.12"
  nullable    = false

  validation {
    condition     = contains(["3.10", "3.11", "3.12", "3.13"], var.python_version)
    error_message = "python_version must be 3.10, 3.11, 3.12 or 3.13."
  }
}

variable "airflow_image" {
  description = "Official Airflow image, pinned by digest (Docker Hub apache/airflow, read 2026-12-17). Its tag must be <airflow_version>-python<python_version>."
  type        = string
  default     = "apache/airflow:3.2.2-python3.12@sha256:bbe58e3204d550ab98dbf738a42c0e6663c455357ecd0e2d1440ef9cb6a75f00"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$", var.airflow_image))
    error_message = "airflow_image must be pinned by tag and digest, for example apache/airflow:3.2.2-python3.12@sha256:<64 hex>."
  }
}

variable "extra_pip_requirements" {
  description = "Extra Python packages baked into the local image, pinned to the versions of the official constraints file (constraints-3.2.2/constraints-3.12.txt)."
  type        = list(string)
  default = [
    "apache-airflow-providers-airbyte==5.4.2",
    "apache-airflow-providers-amazon==9.29.0",
    "apache-airflow-providers-mysql==6.6.0",
  ]
  nullable = false

  validation {
    condition     = alltrue([for r in var.extra_pip_requirements : can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*(\\[[a-z0-9,_-]+\\])?==[0-9][0-9A-Za-z.+-]*$", r))])
    error_message = "Each extra_pip_requirements entry must pin an exact version (name==version)."
  }
}

variable "postgres_image" {
  description = "Postgres image of the metadata DB, pinned by digest (PostgreSQL 16, as in the official Compose file)."
  type        = string
  default     = "postgres:16.11-bookworm@sha256:a2420e9555e2224583fe84d0bb3f0b967e69354ae3a0be55a9c14e251388c4eb"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$", var.postgres_image))
    error_message = "postgres_image must be pinned by tag and digest."
  }
}

variable "redis_image" {
  description = "Redis image of the Celery broker, pinned by digest (Redis 7.2, as in the official Compose file)."
  type        = string
  default     = "redis:7.2.17-bookworm@sha256:8ee762cfc4d740ebe5f1371b108487a129cf5fd68b40156d183fc17f0ae512dc"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$", var.redis_image))
    error_message = "redis_image must be pinned by tag and digest."
  }
}

variable "compose_version" {
  description = "Docker Compose v2+ CLI plugin release installed on the node (Amazon Linux 2023 does not package it). v5.8.1 was the latest release on 2026-12-17."
  type        = string
  default     = "v5.8.1"
  nullable    = false

  validation {
    condition     = can(regex("^v[0-9]+[.][0-9]+[.][0-9]+$", var.compose_version))
    error_message = "compose_version must look like v5.8.1."
  }
}

variable "compose_sha256" {
  description = "SHA-256 of docker-compose-linux-x86_64 of compose_version (from the release checksums). The bootstrap refuses a download that does not match."
  type        = string
  default     = "cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.compose_sha256))
    error_message = "compose_sha256 must be 64 lowercase hex characters."
  }
}

variable "celery_worker_concurrency" {
  description = "Celery worker concurrency (tasks run at the same time on the single worker)."
  type        = number
  default     = 8
  nullable    = false

  validation {
    condition     = var.celery_worker_concurrency >= 1 && var.celery_worker_concurrency <= 64 && floor(var.celery_worker_concurrency) == var.celery_worker_concurrency
    error_message = "celery_worker_concurrency must be a whole number from 1 to 64."
  }
}

variable "parallelism" {
  description = "Airflow [core] parallelism: task instances running at the same time across the installation."
  type        = number
  default     = 16
  nullable    = false

  validation {
    condition     = var.parallelism >= 1 && var.parallelism <= 256 && floor(var.parallelism) == var.parallelism
    error_message = "parallelism must be a whole number from 1 to 256."
  }
}

variable "remote_logging" {
  description = "Ship task logs to the S3 logs bucket (design: remote_log_conn_id=aws_s3, instance role credentials). Local copies stay on the data volume."
  type        = bool
  default     = true
  nullable    = false
}

variable "task_drain_seconds" {
  description = "On stop, how long the Celery worker may finish running tasks (warm shutdown) after the scheduler stopped. Unfinished tasks are retried per their retries setting."
  type        = number
  default     = 120
  nullable    = false

  validation {
    condition     = var.task_drain_seconds >= 0 && var.task_drain_seconds <= 1800 && floor(var.task_drain_seconds) == var.task_drain_seconds
    error_message = "task_drain_seconds must be a whole number from 0 to 1800."
  }
}

variable "airflow_stop_timeout_seconds" {
  description = "Time each of the scheduler, api-server, Postgres and Redis gets to stop (docker compose stop -t) during a graceful stop."
  type        = number
  default     = 60
  nullable    = false

  validation {
    condition     = var.airflow_stop_timeout_seconds >= 10 && var.airflow_stop_timeout_seconds <= 300 && floor(var.airflow_stop_timeout_seconds) == var.airflow_stop_timeout_seconds
    error_message = "airflow_stop_timeout_seconds must be a whole number from 10 to 300."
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
    Set it to place Airflow in an existing subnet (the subnet shared by the Airbyte/TiDB labs) so
    Airflow reaches Airbyte, TiDB and Dremio over private IPs.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.existing_subnet_id == null || can(regex("^subnet-[0-9a-f]{8,17}$", var.existing_subnet_id))
    error_message = "existing_subnet_id must look like subnet-0123456789abcdef0, or be null."
  }
}

variable "associate_public_ip" {
  description = "Give the node a public IPv4 (outbound only). Set false only in a subnet with NAT."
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
  description = "IPv4 CIDR of the dedicated VPC. Default avoids TiDB lab 10.42, Dremio lab 10.43, Airbyte lab 10.44 and the platform VPCs 10.10/10.20/10.30."
  type        = string
  default     = "10.45.0.0/16"
  nullable    = false

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28
    error_message = "vpc_cidr must be a valid IPv4 CIDR with a prefix from /16 to /28."
  }
}

variable "subnet_cidr" {
  description = "IPv4 CIDR of the dedicated public subnet; must sit inside vpc_cidr."
  type        = string
  default     = "10.45.1.0/24"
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

# --- Integration -------------------------------------------------------------------

variable "airbyte_api_url" {
  description = "Airbyte public API base URL (airbyte stack output airbyte_api_url, e.g. http://airbyte.data-platform.internal:8000/api/public/v1). Null: no Airbyte connection is configured."
  type        = string
  default     = null

  validation {
    condition     = var.airbyte_api_url == null || can(regex("^https?://[^/\\s]+(/[^\\s]*)?$", var.airbyte_api_url))
    error_message = "airbyte_api_url must be an http(s) URL such as http://10.42.1.20:8000/api/public/v1, or null."
  }
}

variable "airbyte_credentials_parameter_prefix" {
  description = "SSM path where the airbyte stack stores client-id/client-secret (airbyte output credentials_parameter_prefix). The node reads them at every start to build the airbyte_default connection. Leave null when Airbyte runs with auth_enabled = false: airbyte_default then calls the API without a token."
  type        = string
  default     = null

  validation {
    condition     = var.airbyte_credentials_parameter_prefix == null || can(regex("^/[A-Za-z0-9_./-]+[^/]$", var.airbyte_credentials_parameter_prefix))
    error_message = "airbyte_credentials_parameter_prefix must be an SSM path like /airbyte-lab/airbyte-lab/credentials, or null."
  }
}

variable "airbyte_credentials_role_arn" {
  description = "Only when Airbyte lives in ANOTHER account: role the node assumes to read client-id/client-secret there (airbyte output credentials_reader_role_arn). Null: read them with the node role from this account."
  type        = string
  default     = null

  validation {
    condition     = var.airbyte_credentials_role_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", var.airbyte_credentials_role_arn))
    error_message = "airbyte_credentials_role_arn must be an IAM role ARN, or null."
  }

  validation {
    condition     = var.airbyte_credentials_role_arn == null || var.airbyte_credentials_parameter_prefix != null
    error_message = "airbyte_credentials_role_arn also needs airbyte_credentials_parameter_prefix."
  }
}

variable "airbyte_security_group_id" {
  description = "Security group of the Airbyte node (airbyte output security_group_id), same VPC. When set, this stack adds ONE rule to it: TCP airbyte_port from the Airflow security group. Airbyte code and state are untouched."
  type        = string
  default     = null

  validation {
    condition     = var.airbyte_security_group_id == null || can(regex("^sg-[0-9a-f]{8,17}$", var.airbyte_security_group_id))
    error_message = "airbyte_security_group_id must look like sg-0123456789abcdef0, or be null."
  }
}

variable "airbyte_port" {
  description = "Airbyte UI/API port opened to Airflow."
  type        = number
  default     = 8000
  nullable    = false

  validation {
    condition     = var.airbyte_port >= 1 && var.airbyte_port <= 65535 && floor(var.airbyte_port) == var.airbyte_port
    error_message = "airbyte_port must be a TCP port number."
  }
}

variable "tidb_security_group_id" {
  description = "Optional TiDB security group (same VPC). When set, this stack adds ONE rule: TCP tidb_sql_port from the Airflow security group (MySQL provider tasks)."
  type        = string
  default     = null

  validation {
    condition     = var.tidb_security_group_id == null || can(regex("^sg-[0-9a-f]{8,17}$", var.tidb_security_group_id))
    error_message = "tidb_security_group_id must look like sg-0123456789abcdef0, or be null."
  }
}

variable "tidb_sql_port" {
  description = "TiDB SQL port opened to Airflow (4000 for TiDB, 6000 for TiProxy)."
  type        = number
  default     = 4000
  nullable    = false

  validation {
    condition     = var.tidb_sql_port >= 1 && var.tidb_sql_port <= 65535 && floor(var.tidb_sql_port) == var.tidb_sql_port
    error_message = "tidb_sql_port must be a TCP port number."
  }
}

variable "dremio_security_group_id" {
  description = "Optional Dremio security group (same VPC). When set, this stack adds rules for TCP 9047 (REST API) and 32010 (Arrow Flight) from the Airflow security group."
  type        = string
  default     = null

  validation {
    condition     = var.dremio_security_group_id == null || can(regex("^sg-[0-9a-f]{8,17}$", var.dremio_security_group_id))
    error_message = "dremio_security_group_id must look like sg-0123456789abcdef0, or be null."
  }
}

# --- S3 ----------------------------------------------------------------------------

variable "bucket_force_destroy" {
  description = "Let terraform destroy delete the DAG and logs buckets even if they still hold objects."
  type        = bool
  default     = false
  nullable    = false
}

variable "validation_s3_bucket_names" {
  description = "Existing buckets Airflow tasks may read (read-only), e.g. the Airbyte destination bucket checked by the sample DAG."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for b in var.validation_s3_bucket_names : can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", b))])
    error_message = "validation_s3_bucket_names must contain valid S3 bucket names."
  }
}

variable "extra_tags" {
  description = "Additional tags merged into the common tags of every resource."
  type        = map(string)
  default     = {}
  nullable    = false
}
