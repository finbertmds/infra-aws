variable "lab" {
  description = "Resources of the existing Airbyte root module; no state files or credentials are passed."
  type = object({
    vpc_id            = string
    subnet_id         = string
    instance_id       = string
    security_group_id = string
    lab_config = object({
      account_id = string
      region     = string
      name       = string
      ports      = object({ web = number })
    })
  })
  nullable = false
}

variable "domain_name" {
  description = "Public HTTPS hostname, a subdomain of cloudflare_zone_name."
  type        = string
  default     = "airbyte.finbert.ngo"
  nullable    = false

  validation {
    condition = (
      can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name)) &&
      endswith(var.domain_name, ".${var.cloudflare_zone_name}")
    )
    error_message = "domain_name must be a lowercase subdomain of cloudflare_zone_name, such as airbyte.finbert.ngo."
  }
}

variable "cloudflare_zone_name" {
  description = "Existing Cloudflare DNS zone. Authentication uses CLOUDFLARE_API_TOKEN, never a tfvars value."
  type        = string
  default     = "finbert.ngo"
  nullable    = false

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.cloudflare_zone_name))
    error_message = "cloudflare_zone_name must be a lowercase DNS zone name."
  }
}

variable "alb_subnet_cidr" {
  description = "Unused IPv4 CIDR inside the lab VPC for the second ALB subnet. Must not overlap any existing subnet; /27 or larger."
  type        = string
  default     = "10.44.2.0/24"
  nullable    = false

  validation {
    condition = can(cidrnetmask(var.alb_subnet_cidr)) && try(
      tonumber(split("/", var.alb_subnet_cidr)[1]) >= 16 &&
      tonumber(split("/", var.alb_subnet_cidr)[1]) <= 27,
      false,
    )
    error_message = "alb_subnet_cidr must be an IPv4 CIDR with prefix /16 through /27."
  }
}

variable "alb_availability_zone" {
  description = "AZ for the second ALB subnet. Null chooses an available AZ different from the lab node's AZ."
  type        = string
  default     = null
}

variable "allowed_ipv4_cidrs" {
  description = "IPv4 clients allowed on the ALB's 80/443 listeners. Public Internet by default; use office/VPN CIDRs to restrict access. Never opens native Airbyte ports to these CIDRs."
  type        = set(string)
  default     = ["0.0.0.0/0"]
  nullable    = false

  validation {
    condition     = length(var.allowed_ipv4_cidrs) > 0 && alltrue([for c in var.allowed_ipv4_cidrs : can(cidrnetmask(c))])
    error_message = "allowed_ipv4_cidrs must contain at least one valid IPv4 CIDR."
  }
}

variable "access_log_retention_days" {
  description = "Days to retain ALB access logs in the private encrypted S3 log bucket."
  type        = number
  default     = 30
  nullable    = false

  validation {
    condition     = var.access_log_retention_days >= 1 && var.access_log_retention_days <= 3650 && floor(var.access_log_retention_days) == var.access_log_retention_days
    error_message = "access_log_retention_days must be a whole number between 1 and 3650."
  }
}

variable "force_destroy_logs" {
  description = "Let Terraform delete the access log bucket even if it still holds logs."
  type        = bool
  default     = false
  nullable    = false
}
