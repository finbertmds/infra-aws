variable "name" {
  type = string
}

variable "environment" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "Private app subnets; tasks never get public IPs."
  type        = list(string)
}

variable "image" {
  description = "Image reference pinned by digest: <repo_url>@sha256:<digest>."
  type        = string
  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.image))
    error_message = "image must be pinned by digest (<repo>@sha256:<64 hex>)."
  }
}

variable "workloads" {
  description = "Workload name => definition. kind=service runs continuously; kind=task is a task definition only (scheduled or one-off)."
  type = map(object({
    kind           = string
    command        = list(string)
    cpu            = optional(number, 256)
    memory         = optional(number, 512)
    db_access      = optional(string, "runtime") # runtime | master | none
    queues_consume = optional(list(string), [])
    queues_send    = optional(list(string), [])
    bedrock        = optional(bool, false)
    auth_secret    = optional(bool, false)
    load_balanced  = optional(bool, false)
    desired_count  = optional(number, 1)
    min_count      = optional(number, 1)
    max_count      = optional(number, 2)
    autoscaling    = optional(string, "none") # none | cpu | backlog
    backlog_target = optional(number, 10)     # messages per task
    environment    = optional(map(string), {})
  }))

  validation {
    condition     = alltrue([for w in values(var.workloads) : contains(["service", "task"], w.kind) && contains(["runtime", "master", "none"], w.db_access) && contains(["none", "cpu", "backlog"], w.autoscaling)])
    error_message = "kind must be service|task, db_access runtime|master|none, autoscaling none|cpu|backlog."
  }
  validation {
    condition     = alltrue([for w in values(var.workloads) : w.autoscaling != "backlog" || length(w.queues_consume) == 1])
    error_message = "backlog autoscaling needs exactly one consumed queue."
  }
}

variable "container_port" {
  type    = number
  default = 8000
}

variable "health_check_path" {
  type    = string
  default = "/healthz"
}

variable "common_environment" {
  description = "Non-secret environment for every container."
  type        = map(string)
  default     = {}
}

variable "db" {
  type = object({
    host              = string
    port              = number
    name              = string
    app_user          = string
    app_secret_arn    = string
    master_secret_arn = string
    security_group_id = string
  })
}

variable "auth_secret_arn" {
  type = string
}

variable "extra_secrets" {
  description = "Extra env var => Secrets Manager secret ARN (plain string value), injected into LLM workloads (e.g. OPENAI_API_KEY)."
  type        = map(string)
  default     = {}
}

variable "queues" {
  description = "Output of the queues module."
  type = map(object({
    url                = string
    arn                = string
    name               = string
    dlq_url            = string
    dlq_arn            = string
    dlq_name           = string
    visibility_timeout = number
  }))
}

variable "bedrock_resource_arns" {
  description = "Foundation-model and inference-profile ARNs the bedrock workloads may invoke."
  type        = list(string)
  default     = []
}

variable "alb_target_group_arn" {
  type = string
}

variable "alb_security_group_id" {
  type = string
}

variable "alb_resource_label" {
  description = "<alb arn_suffix>/<target group arn_suffix> for ALBRequestCountPerTarget."
  type        = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "container_insights" {
  description = "Required for backlog-per-task scaling (RunningTaskCount metric)."
  type        = string
  default     = "enabled"
}

variable "enable_xray" {
  description = "Add the ADOT collector sidecar and export traces to X-Ray."
  type        = bool
  default     = false
}

variable "adot_image" {
  type    = string
  default = "public.ecr.aws/aws-observability/aws-otel-collector:v0.43.3"
}

variable "api_cpu_target" {
  type    = number
  default = 60
}

variable "api_requests_per_target" {
  type    = number
  default = 200
}

variable "create_services" {
  description = "false on the very first apply: create task definitions (to run bootstrap-db/migrate) before any service starts."
  type        = bool
  default     = true
}

variable "exec_services" {
  description = "Services with ECS Exec (shell / SSM tunnel into the running task). Keep empty in prod."
  type        = set(string)
  default     = []

  validation {
    condition     = length(setsubtract(var.exec_services, keys(var.workloads))) == 0
    error_message = "exec_services must be names of existing workloads."
  }
}
