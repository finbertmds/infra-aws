variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "environment" {
  description = "dev or prod. prod turns on the guardrail preconditions."
  type        = string
}

variable "timezone" {
  description = "JVM time zone (JAVA_TIMEZONE)."
  type        = string
}

variable "image" {
  description = "Container image, repo@sha256:digest (or repo:tag in dev)."
  type        = string
}

variable "cpu" {
  description = "Task CPU units."
  type        = number
}

variable "memory" {
  description = "Task memory in MiB."
  type        = number
}

variable "cpu_architecture" {
  description = "X86_64 or ARM64."
  type        = string
}

variable "container_port" {
  description = "Metabase port."
  type        = number
  default     = 3000
}

variable "desired_count" {
  description = "Initial number of tasks. Ignored after creation; autoscaling or scripts own it."
  type        = number
}

variable "enable_autoscaling" {
  description = "Target tracking on CPU and memory."
  type        = bool
}

variable "min_capacity" {
  description = "Autoscaling minimum."
  type        = number
}

variable "max_capacity" {
  description = "Autoscaling maximum."
  type        = number
}

variable "autoscaling_cpu_target" {
  description = "Target average CPU percent."
  type        = number
}

variable "autoscaling_memory_target" {
  description = "Target average memory percent."
  type        = number
}

variable "health_check_grace_period" {
  description = "Seconds the ALB health check is ignored after a task starts."
  type        = number
}

variable "deployment_minimum_healthy_percent" {
  description = "100 for rolling config changes; 0 for Metabase version upgrades."
  type        = number
}

variable "deployment_maximum_percent" {
  description = "200 for rolling config changes; 100 for Metabase version upgrades."
  type        = number
}

variable "wait_for_steady_state" {
  description = "Make terraform apply wait until the service is stable."
  type        = bool
  default     = false
}

variable "enable_ecs_exec" {
  description = "Allow ECS Exec shells."
  type        = bool
}

variable "enable_container_insights" {
  description = "Container Insights on the cluster."
  type        = bool
}

variable "log_retention_days" {
  description = "Container log retention."
  type        = number
}

variable "kms_key_arn" {
  description = "KMS key for logs and secrets."
  type        = string
}

variable "app_subnet_ids" {
  description = "Private subnets for tasks."
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Task security group."
  type        = string
}

variable "target_group_arn" {
  description = "ALB target group."
  type        = string
}

variable "db_host" {
  description = "Application database host."
  type        = string
}

variable "db_port" {
  description = "Application database port."
  type        = number
}

variable "db_name" {
  description = "Application database name."
  type        = string
}

variable "db_secret_arn" {
  description = "Secret with username and password keys."
  type        = string
}

variable "encryption_key_secret_arn" {
  description = "Secret holding MB_ENCRYPTION_SECRET_KEY."
  type        = string
}

variable "site_url" {
  description = "MB_SITE_URL."
  type        = string
}

variable "app_db_pool_size" {
  description = "MB_APPLICATION_DB_MAX_CONNECTION_POOL_SIZE per task."
  type        = number
}

variable "java_max_ram_percentage" {
  description = "JVM -XX:MaxRAMPercentage."
  type        = number
}

variable "extra_environment" {
  description = "Additional non-secret MB_* settings. Base settings win on conflict."
  type        = map(string)
  default     = {}
}
