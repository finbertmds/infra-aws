variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}. Keep it at most 22 characters for the 32-character ALB name limit."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the ALB."
  type        = list(string)
}

variable "alb_security_group_id" {
  description = "ALB security group."
  type        = string
}

variable "app_port" {
  description = "Target port."
  type        = number
  default     = 3000
}

variable "idle_timeout" {
  description = "Seconds before an idle connection closes."
  type        = number
}

variable "deletion_protection" {
  description = "Block ALB deletion through the API."
  type        = bool
}

variable "ssl_policy" {
  description = "TLS security policy of the HTTPS listener."
  type        = string
}

variable "certificate_arn" {
  description = "Existing ACM certificate. null issues a new DNS-validated certificate."
  type        = string
  default     = null
}

variable "hostname" {
  description = "FQDN served by Metabase."
  type        = string
}

variable "route53_zone_name" {
  description = "Existing public hosted zone that contains hostname."
  type        = string
}

variable "access_logs_bucket" {
  description = "S3 bucket for access logs. null disables them."
  type        = string
  default     = null
}
