variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "internet_gateway_id" {
  description = "VPC origins need an IGW in the VPC; passed to order creation."
  type        = string
}

variable "alb_arn" {
  type = string
}

variable "alb_dns_name" {
  type = string
}

variable "alb_listener_arn" {
  type = string
}

variable "alb_security_group_id" {
  type = string
}

variable "expose_mcp" {
  description = "Route /mcp and /mcp/* through CloudFront. MCP always enforces bearer auth; keep false until tokens are issued for MCP clients."
  type        = bool
  default     = false
}

variable "origin_read_timeout" {
  description = "Seconds CloudFront waits between bytes from the ALB (max 60 without a quota increase). SSE heartbeat is 15 s."
  type        = number
  default     = 60
}

variable "waf_rate_limit" {
  description = "Requests per 5 minutes per IP."
  type        = number
  default     = 2000
}

variable "price_class" {
  type    = string
  default = "PriceClass_All"
}

variable "domain_name" {
  description = "Optional custom domain for the app distribution (needs hosted_zone_id)."
  type        = string
  default     = null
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
