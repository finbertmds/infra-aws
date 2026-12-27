variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "allowed_account_ids" {
  description = "Account(s) this environment may be applied to. Set in terraform.tfvars (not committed)."
  type        = list(string)
  default     = []
}

variable "project" {
  type    = string
  default = "dataint"
}

variable "tags" {
  type    = map(string)
  default = {}
}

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

# Exists only in dev: stg and prd always use TLS.
variable "tidb_tls" {
  description = "Use TLS to TiDB. False sends the password handshake and all data unencrypted; only for the private TiDB lab with test data."
  type        = bool
  default     = true
}

variable "tidb_ca_s3_uri" {
  type    = string
  default = ""
}

variable "glue_version" {
  type    = string
  default = "6.0"
}

variable "dataset_overrides" {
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

variable "alarm_emails" {
  type    = list(string)
  default = []
}

variable "log_retention_days" {
  type    = number
  default = 90
}
