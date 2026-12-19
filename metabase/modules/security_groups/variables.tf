variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

variable "alb_ingress_cidrs" {
  description = "IPv4 CIDRs allowed to reach the ALB on 80 and 443."
  type        = list(string)
}

variable "app_port" {
  description = "Container port."
  type        = number
  default     = 3000
}
