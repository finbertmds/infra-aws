variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "deletion_window_days" {
  description = "Waiting period before a scheduled key deletion completes."
  type        = number
}
