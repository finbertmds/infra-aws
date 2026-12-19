variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "retention_days" {
  description = "Days before log objects expire."
  type        = number
}

variable "force_destroy" {
  description = "Allow Terraform to delete the bucket with objects in it. Keep false in prod."
  type        = bool
  default     = false
}
