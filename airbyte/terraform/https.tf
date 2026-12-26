# Optional HTTPS entry point. The lab root owns all resources in one state;
# disabling this module removes public access without replacing EC2 or EBS.
module "public_https" {
  source = "./modules/public_https"
  count  = var.enable_public_https ? 1 : 0

  lab = {
    vpc_id            = local.vpc_id
    subnet_id         = local.subnet_id
    instance_id       = aws_instance.airbyte.id
    security_group_id = aws_security_group.airbyte.id
    lab_config = {
      account_id = var.account_id
      region     = var.region
      name       = var.name
      ports      = { web = var.airbyte_port }
    }
  }

  domain_name               = var.https_domain_name
  cloudflare_zone_name      = var.cloudflare_zone_name
  alb_subnet_cidr           = var.https_alb_subnet_cidr
  alb_availability_zone     = var.https_alb_availability_zone
  allowed_ipv4_cidrs        = var.https_allowed_ipv4_cidrs
  access_log_retention_days = var.https_access_log_retention_days
  force_destroy_logs        = var.bucket_force_destroy

  # Subnet route table must be associated before the child looks it up by subnet.
  depends_on = [aws_route_table_association.public, aws_route.public_internet]
}

variable "enable_public_https" {
  description = "Expose the Airbyte Web UI through an internet-facing ALB with ACM and Cloudflare DNS. Disabled by default; requires CLOUDFLARE_API_TOKEN when enabled. ALB charges continue while the node is stopped."
  type        = bool
  default     = false
  nullable    = false
}

variable "https_domain_name" {
  description = "HTTPS hostname in cloudflare_zone_name. Used when enable_public_https is true."
  type        = string
  default     = "airbyte.finbert.ngo"
  nullable    = false
}

variable "cloudflare_zone_name" {
  description = "Existing Cloudflare zone for the application and ACM validation CNAMEs."
  type        = string
  default     = "finbert.ngo"
  nullable    = false
}

variable "https_alb_subnet_cidr" {
  description = "Unused /27 or larger IPv4 range inside the lab VPC for the second ALB subnet."
  type        = string
  default     = "10.44.2.0/24"
  nullable    = false
}

variable "https_alb_availability_zone" {
  description = "AZ of the second ALB subnet. Null selects an available AZ different from the node."
  type        = string
  default     = null
}

variable "https_allowed_ipv4_cidrs" {
  description = "IPv4 clients allowed to access the ALB on 80/443; public Internet by default. The node port itself is never opened to these CIDRs."
  type        = set(string)
  default     = ["0.0.0.0/0"]
  nullable    = false
}

variable "https_access_log_retention_days" {
  description = "Retention period of the private, encrypted ALB access logs."
  type        = number
  default     = 30
  nullable    = false
}

output "public_https_url" {
  description = "Airbyte Web UI public URL; null when optional HTTPS is disabled."
  value       = var.enable_public_https ? module.public_https[0].url : null
}

output "https_target_group_arn" {
  description = "ALB target group ARN for diagnosing HTTPS 502/503 responses."
  value       = var.enable_public_https ? module.public_https[0].target_group_arn : null
}

output "https_access_log_bucket" {
  description = "Private ALB access log bucket; null when optional HTTPS is disabled."
  value       = var.enable_public_https ? module.public_https[0].access_log_bucket : null
}
