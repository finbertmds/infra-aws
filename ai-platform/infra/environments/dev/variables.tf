variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "allowed_account_ids" {
  description = "Guard against applying to the wrong account."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "project" {
  type    = string
  default = "aip"
}

variable "image_repository_url" {
  description = "terraform -chdir=infra/shared output -raw ecr_repository_url"
  type        = string
}

variable "initial_image_digest" {
  description = "sha256 digest of the first pushed image (later deploys write SSM, not this variable)."
  type        = string
}

variable "create_services" {
  description = "First apply only: -var create_services=false, then run bootstrap-db + migrate, then apply again."
  type        = bool
  default     = true
}

variable "vpc_cidr" {
  type    = string
  default = "10.60.0.0/16"
}

variable "nat_mode" {
  type    = string
  default = "single"
}

variable "interface_endpoints" {
  type    = list(string)
  default = []
}

variable "db" {
  type = object({
    instance_class        = optional(string, "db.t4g.micro")
    allocated_storage     = optional(number, 20)
    max_allocated_storage = optional(number, 100)
    multi_az              = optional(bool, false)
    final_snapshot        = optional(bool, false)
    backup_retention_days = optional(number, 3)
    performance_insights  = optional(bool, false)
    app_password_version  = optional(number, 1)
  })
  default = {}
}

variable "deletion_protection" {
  type    = bool
  default = false
}

variable "api" {
  type = object({
    cpu         = optional(number, 512)
    memory      = optional(number, 1024)
    min_count   = optional(number, 1)
    max_count   = optional(number, 2)
    db_pool_max = optional(number, 5)
  })
  default = {}
}

variable "queues" {
  type = map(object({
    visibility_timeout = optional(number, 120)
    retention_seconds  = optional(number, 345600)
    max_receive_count  = optional(number, 5)
  }))
  default = {
    reports  = {}
    catalog  = {}
    tracking = {}
  }
}

variable "consumers" {
  type = map(object({
    queue          = string
    command        = list(string)
    enabled        = optional(bool, true)
    cpu            = optional(number, 256)
    memory         = optional(number, 512)
    min_count      = optional(number, 1)
    max_count      = optional(number, 4)
    backlog_target = optional(number, 10)
  }))
  default = {
    worker   = { queue = "reports", command = ["worker", "--queue", "reports"] }
    catalog  = { queue = "catalog", command = ["catalog"], enabled = false }
    tracking = { queue = "tracking", command = ["tracking"], enabled = false }
  }
}

variable "schedules" {
  type = map(object({
    expression = string
    enabled    = optional(bool, true)
  }))
  default = {
    "reconcile-stuck-jobs" = { expression = "rate(15 minutes)" }
    "relay-outbox"         = { expression = "rate(5 minutes)" }
  }
}

variable "enable_xray" {
  type    = bool
  default = false
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "llm_provider" {
  type    = string
  default = "bedrock"
}

variable "bedrock_model_id" {
  type    = string
  default = ""
}

variable "bedrock_resource_arns" {
  type    = list(string)
  default = []
}

variable "openai_api_key_secret_arn" {
  type    = string
  default = null
}

variable "demo_auth" {
  type    = bool
  default = true
}

variable "expose_mcp" {
  type    = bool
  default = false
}

variable "domain_name" {
  type    = string
  default = null
}

variable "landing_domain_name" {
  type    = string
  default = null
}

variable "hosted_zone_id" {
  type    = string
  default = null
}

variable "enable_landing" {
  type    = bool
  default = false
}

variable "force_destroy_buckets" {
  type    = bool
  default = true
}

variable "alarm_emails" {
  type    = list(string)
  default = []
}

variable "exec_services" {
  description = "ECS services with ECS Exec, needed by scripts/db_tunnel.sh. [] turns it off. Not available in prod."
  type        = set(string)
  default     = ["worker"]
}
