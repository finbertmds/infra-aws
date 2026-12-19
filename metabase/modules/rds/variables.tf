variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "environment" {
  description = "dev or prod. prod turns on the guardrail preconditions."
  type        = string
}

variable "subnet_ids" {
  description = "Isolated DB subnet IDs."
  type        = list(string)
}

variable "db_security_group_id" {
  description = "Security group for the instance."
  type        = string
}

variable "engine_version" {
  description = "PostgreSQL version, major.minor."
  type        = string
}

variable "instance_class" {
  description = "RDS instance class."
  type        = string
}

variable "db_name" {
  description = "Database name used by Metabase."
  type        = string
  default     = "metabase"
}

variable "db_username" {
  description = "Login used by Metabase. It is the RDS master user, scoped to an instance that only Metabase uses."
  type        = string
  default     = "metabase"
}

variable "password_version" {
  description = "Increment to rotate the database password."
  type        = number
  default     = 1
}

variable "db_secret_id" {
  description = "Secrets Manager secret that receives {username, password}."
  type        = string
}

variable "allocated_storage" {
  description = "Initial storage in GB."
  type        = number
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling in GB."
  type        = number
}

variable "kms_key_arn" {
  description = "KMS key for storage and Performance Insights."
  type        = string
}

variable "multi_az" {
  description = "Synchronous standby in a second AZ."
  type        = bool
}

variable "backup_retention_days" {
  description = "Automated backup retention."
  type        = number
}

variable "backup_window" {
  description = "Daily backup window, UTC."
  type        = string
}

variable "maintenance_window" {
  description = "Weekly maintenance window, UTC."
  type        = string
}

variable "deletion_protection" {
  description = "Block deletion through the API."
  type        = bool
}

variable "skip_final_snapshot" {
  description = "Skip the snapshot when the instance is deleted."
  type        = bool
}

variable "performance_insights" {
  description = "Enable Performance Insights (7-day free retention)."
  type        = bool
}

variable "monitoring_interval" {
  description = "Enhanced Monitoring interval in seconds (0 disables it)."
  type        = number
  default     = 0
}

variable "log_retention_days" {
  description = "Retention of the exported PostgreSQL and upgrade logs."
  type        = number
}
