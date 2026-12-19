variable "project_name" {
  description = "Project name, first path segment."
  type        = string
}

variable "environment" {
  description = "Environment name, second path segment."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key that encrypts the secrets."
  type        = string
}

variable "recovery_window_days" {
  description = "Days a deleted secret can be restored."
  type        = number
}

variable "encryption_key_version" {
  description = "Bump only during a planned key rotation. A new value makes existing encrypted Metabase settings unreadable unless rotate-encryption-key is run first."
  type        = number
  default     = 1
}
