variable "project" {
  description = "Short project code used in every resource name (lowercase, hyphen allowed)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 chars of [a-z0-9-] starting with a letter."
  }
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "stg", "prd"], var.environment)
    error_message = "environment must be dev, stg or prd."
  }
}

variable "repo_root" {
  description = "Path of the glue/ repository root (scripts, configs, SQL, dist)."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

# ---------------------------------------------------------------- storage
variable "bucket_name_suffix" {
  type    = string
  default = ""
}

variable "force_destroy_buckets" {
  type    = bool
  default = false
}

variable "uploader_principal_arns" {
  type    = list(string)
  default = []
}

variable "archive_expiration_days" {
  type    = number
  default = 2555
}

# ---------------------------------------------------------------- network
variable "create_vpc" {
  type    = bool
  default = false
}

variable "vpc_cidr" {
  type    = string
  default = "10.40.0.0/16"
}

variable "azs" {
  type    = list(string)
  default = ["ap-northeast-1a", "ap-northeast-1c"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.40.0.0/22", "10.40.4.0/22"]
}

variable "existing_vpc_id" {
  type    = string
  default = ""
}

variable "existing_subnet_ids" {
  type    = list(string)
  default = []
}

variable "existing_route_table_ids" {
  type    = list(string)
  default = []
}

variable "interface_endpoints" {
  type    = list(string)
  default = ["secretsmanager", "logs"]
}

variable "enable_nat_gateway" {
  type    = bool
  default = false
}

variable "tidb_endpoint_service_name" {
  type    = string
  default = ""
}

variable "tidb_private_dns_enabled" {
  type    = bool
  default = false
}

variable "tidb_cidr_blocks" {
  type    = list(string)
  default = []
}

variable "tidb_tls" {
  description = "Use TLS to TiDB. May be false only in dev, for a TiDB lab without a certificate."
  type        = bool
  default     = true
  nullable    = false

  validation {
    condition     = var.tidb_tls || var.environment == "dev"
    error_message = "tidb_tls = false is allowed only in the dev environment."
  }
}

variable "tidb_ca_s3_uri" {
  type    = string
  default = ""
}

# ---------------------------------------------------------------- glue / workflow
variable "glue_version" {
  type    = string
  default = "6.0"
}

variable "dataset_overrides" {
  description = "Per-environment overrides by dataset: { enabled, worker_type, number_of_workers }."
  type = map(object({
    enabled           = optional(bool, true)
    worker_type       = optional(string)
    number_of_workers = optional(number)
  }))
  default = {}
}

variable "enable_triggers" {
  type    = bool
  default = false
}

# ---------------------------------------------------------------- monitoring
variable "alarm_emails" {
  type    = list(string)
  default = []
}

variable "log_retention_days" {
  type    = number
  default = 90
}
