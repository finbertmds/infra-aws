variable "project" {
  type    = string
  default = "aip"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,11}$", var.project))
    error_message = "project: 2-12 lowercase letters, digits or dashes (names include it)."
  }
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "image_repository_url" {
  description = "ECR repository URL from the shared root (output ecr_repository_url)."
  type        = string
}

variable "initial_image_digest" {
  description = "Digest (sha256:...) of the first pushed image; later deploys update the SSM parameter instead."
  type        = string
  validation {
    condition     = can(regex("^sha256:[0-9a-f]{64}$", var.initial_image_digest))
    error_message = "initial_image_digest must look like sha256:<64 hex>."
  }
}

variable "create_services" {
  description = "Set false for the first apply only (DB not bootstrapped/migrated yet): services are not created and schedules are disabled."
  type        = bool
  default     = true
}

# ---------------- network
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

# ---------------- data
variable "db" {
  type = object({
    instance_class        = optional(string, "db.t4g.micro")
    allocated_storage     = optional(number, 20)
    max_allocated_storage = optional(number, 100)
    multi_az              = optional(bool, false)
    final_snapshot        = optional(bool, false)
    backup_retention_days = optional(number, 7)
    performance_insights  = optional(bool, false)
    app_password_version  = optional(number, 1)
  })
  default = {}
}

variable "deletion_protection" {
  description = "RDS + ALB deletion protection (prod: true)."
  type        = bool
  default     = false
}

variable "secret_recovery_window_days" {
  type    = number
  default = 7
}

variable "auth_secret_version" {
  description = "Increment to rotate the token signing key (invalidates issued tokens)."
  type        = number
  default     = 1
}

# ---------------- async
variable "queues" {
  description = "SQS queues (+DLQ). Keys are the logical names used by the app (QUEUE_URL_<KEY>)."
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
  description = "SQS consumer services. Disabled consumers' queues are not offered to the API."
  type = map(object({
    queue          = string
    command        = list(string)
    enabled        = optional(bool, true)
    cpu            = optional(number, 256)
    memory         = optional(number, 512)
    min_count      = optional(number, 1) # >= 1: no scale-from-zero trigger is wired
    max_count      = optional(number, 4)
    backlog_target = optional(number, 10)
  }))
  default = {
    worker   = { queue = "reports", command = ["worker", "--queue", "reports"] }
    catalog  = { queue = "catalog", command = ["catalog"], enabled = false }
    tracking = { queue = "tracking", command = ["tracking"], enabled = false }
  }
  validation {
    condition     = alltrue([for c in values(var.consumers) : c.min_count >= 1 && c.max_count >= c.min_count])
    error_message = "consumers need min_count >= 1 and max_count >= min_count."
  }
}

variable "schedules" {
  description = "Scheduled run-task commands: key = task name passed to `aiplatform run-task`."
  type = map(object({
    expression = string
    enabled    = optional(bool, true)
  }))
  default = {
    "reconcile-stuck-jobs" = { expression = "rate(15 minutes)" }
    "relay-outbox"         = { expression = "rate(5 minutes)" }
  }
}

variable "schedule_timezone" {
  type    = string
  default = "Asia/Tokyo"
}

variable "stuck_job_minutes" {
  type    = number
  default = 15
}

variable "job_max_attempts" {
  type    = number
  default = 3
}

# ---------------- compute
variable "api" {
  type = object({
    cpu         = optional(number, 512)
    memory      = optional(number, 1024)
    min_count   = optional(number, 1)
    max_count   = optional(number, 4)
    db_pool_max = optional(number, 5)
  })
  default = {}
}

variable "log_level" {
  type    = string
  default = "INFO"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "enable_xray" {
  type    = bool
  default = false
}

# ---------------- LLM
variable "llm_provider" {
  description = "bedrock | fake | openai"
  type        = string
  default     = "bedrock"
  validation {
    condition     = contains(["bedrock", "fake", "openai"], var.llm_provider)
    error_message = "llm_provider must be bedrock, fake or openai."
  }
}

variable "bedrock_model_id" {
  description = "Foundation model ID or inference profile ID/ARN for Converse, e.g. an `au.` / `global.` Claude Haiku profile enabled in the account."
  type        = string
  default     = ""
}

variable "bedrock_region" {
  type    = string
  default = null
}

variable "bedrock_resource_arns" {
  description = "ARNs the API may invoke: the inference profile ARN plus the foundation-model ARNs in every region the profile routes to."
  type        = list(string)
  default     = []
}

variable "openai_api_key_secret_arn" {
  description = "Optional Secrets Manager secret (plain string) injected as OPENAI_API_KEY when llm_provider = openai."
  type        = string
  default     = null
}

variable "openai_base_url" {
  type    = string
  default = "https://api.openai.com/v1"
}

variable "openai_model" {
  type    = string
  default = "gpt-4o-mini"
}

# ---------------- edge / auth
variable "demo_auth" {
  description = "Enable POST /api/auth/demo-token (never in prod)."
  type        = bool
  default     = false
}

variable "expose_mcp" {
  type    = bool
  default = false
}

variable "waf_rate_limit" {
  type    = number
  default = 2000
}

variable "price_class" {
  type    = string
  default = "PriceClass_All"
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
  default = false
}

variable "alarm_emails" {
  type    = list(string)
  default = []
}

variable "exec_services" {
  description = "ECS services with ECS Exec enabled (used by scripts/db_tunnel.sh). Only the dev root sets it."
  type        = set(string)
  default     = []
}
