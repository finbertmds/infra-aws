variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "alb_arn" {
  description = "ALB to protect."
  type        = string
}

variable "rate_limit" {
  description = "Requests per 5 minutes per IP before blocking."
  type        = number
}

variable "log_retention_days" {
  description = "WAF log retention."
  type        = number
}

variable "kms_key_arn" {
  description = "KMS key for the WAF log group."
  type        = string
}
