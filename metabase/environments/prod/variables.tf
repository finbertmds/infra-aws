# This file is identical in environments/dev and environments/prod.
# scripts/check-env-config.sh fails CI if they differ.
# Production-only rules live in environments/prod/guardrails.tf.

# -----------------------------------------------------------------------------
# General
# -----------------------------------------------------------------------------

variable "project_name" {
  description = "Project name, first part of every resource name ({project_name}-{environment}-{resource})."
  type        = string
  default     = "metabase"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,15}$", var.project_name))
    error_message = "project_name must be 2-16 characters: lowercase letters, digits, hyphens, starting with a letter (keeps ALB and target group names within 32 characters)."
  }
}

variable "environment" {
  description = "Environment name. Must match the root module directory (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "aws_region" {
  description = "AWS region for all regional resources."
  type        = string
  default     = "ap-northeast-1"

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.aws_region))
    error_message = "aws_region must look like ap-northeast-1."
  }
}

variable "timezone" {
  description = "IANA time zone for Metabase (JAVA_TIMEZONE) and the DEV off-hours schedule."
  type        = string
  default     = "Asia/Tokyo"

  validation {
    condition     = can(regex("^[A-Za-z]+(/[A-Za-z0-9_+-]+)*$", var.timezone))
    error_message = "timezone must be an IANA name such as Asia/Tokyo."
  }
}

variable "allowed_account_ids" {
  description = "AWS account IDs this environment may be deployed to. The provider refuses any other account."
  type        = list(string)

  validation {
    condition     = length(var.allowed_account_ids) > 0 && alltrue([for a in var.allowed_account_ids : can(regex("^[0-9]{12}$", a))])
    error_message = "allowed_account_ids must contain at least one 12-digit account ID."
  }
}

# -----------------------------------------------------------------------------
# Networking
# -----------------------------------------------------------------------------

variable "vpc_cidr" {
  description = "VPC IPv4 CIDR. Must not overlap other VPCs, VPNs or peered networks."
  type        = string

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 20
    error_message = "vpc_cidr must be a valid IPv4 CIDR between /16 and /20."
  }
}

variable "az_count" {
  description = "Number of Availability Zones (subnets per tier)."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3 (ALB and RDS subnet groups need at least 2)."
  }
}

variable "availability_zone_ids" {
  description = "AZ IDs in order, one per az_count (IDs name the same physical zone in every account). Update when aws_region changes."
  type        = list(string)
  default     = ["apne1-az4", "apne1-az1"]

  validation {
    condition     = length(var.availability_zone_ids) == var.az_count && length(distinct(var.availability_zone_ids)) == length(var.availability_zone_ids)
    error_message = "availability_zone_ids must list az_count distinct AZ IDs."
  }

  validation {
    condition     = alltrue([for id in var.availability_zone_ids : can(regex("^[a-z]+[0-9]+-az[0-9]+$", id))])
    error_message = "availability_zone_ids entries must look like apne1-az4."
  }
}

variable "nat_gateway_mode" {
  description = "single: one NAT Gateway shared by all AZs. per_az: one NAT Gateway in each AZ."
  type        = string
  default     = "single"

  validation {
    condition     = contains(["single", "per_az"], var.nat_gateway_mode)
    error_message = "nat_gateway_mode must be single or per_az."
  }
}

variable "enable_interface_endpoints" {
  description = "Create interface VPC endpoints (about 10.22 USD per endpoint per AZ per month in Tokyo)."
  type        = bool
  default     = false
}

variable "interface_endpoint_services" {
  description = "Interface endpoint service suffixes used when enable_interface_endpoints is true."
  type        = list(string)
  default     = ["ecr.api", "ecr.dkr", "logs", "secretsmanager"]
}

variable "enable_vpc_flow_logs" {
  description = "Deliver VPC Flow Logs to the S3 log bucket."
  type        = bool
  default     = false
}

variable "flow_logs_traffic_type" {
  description = "Traffic captured by flow logs: ACCEPT, REJECT or ALL."
  type        = string
  default     = "REJECT"

  validation {
    condition     = contains(["ACCEPT", "REJECT", "ALL"], var.flow_logs_traffic_type)
    error_message = "flow_logs_traffic_type must be ACCEPT, REJECT or ALL."
  }
}

# -----------------------------------------------------------------------------
# Metabase
# -----------------------------------------------------------------------------

variable "metabase_image" {
  description = "Metabase image. Prod requires an ECR digest: <account>.dkr.ecr.<region>.amazonaws.com/<repo>@sha256:<64 hex>."
  type        = string

  validation {
    condition     = length(trimspace(var.metabase_image)) > 0 && !endswith(var.metabase_image, ":latest")
    error_message = "metabase_image must be set and must not use the latest tag."
  }
}

variable "metabase_version" {
  description = "Metabase release in the image, for example v0.66.1. Used for tags and upgrade detection."
  type        = string

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.metabase_version))
    error_message = "metabase_version must look like v0.66.1."
  }
}

variable "metabase_hostname" {
  description = "Fully qualified host name for Metabase. Must be inside route53_zone_name when using Route 53."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.metabase_hostname))
    error_message = "metabase_hostname must be a lowercase FQDN."
  }

  validation {
    condition     = var.dns_provider != "route53" || try(endswith(var.metabase_hostname, ".${trimsuffix(var.route53_zone_name, ".")}") || var.metabase_hostname == trimsuffix(var.route53_zone_name, "."), false)
    error_message = "metabase_hostname must be inside route53_zone_name."
  }

  validation {
    condition     = var.dns_provider != "cloudflare" || try(endswith(var.metabase_hostname, ".${var.cloudflare_zone_name}"), false)
    error_message = "metabase_hostname must be a subdomain of cloudflare_zone_name when dns_provider is cloudflare."
  }
}

variable "metabase_app_db_pool_size" {
  description = "Application database connection pool size per task (MB_APPLICATION_DB_MAX_CONNECTION_POOL_SIZE)."
  type        = number
  default     = 15

  validation {
    condition     = var.metabase_app_db_pool_size >= 5 && var.metabase_app_db_pool_size <= 50
    error_message = "metabase_app_db_pool_size must be between 5 and 50."
  }
}

variable "metabase_java_max_ram_percentage" {
  description = "JVM heap as a percentage of task memory (-XX:MaxRAMPercentage)."
  type        = number
  default     = 75

  validation {
    condition     = var.metabase_java_max_ram_percentage >= 50 && var.metabase_java_max_ram_percentage <= 85
    error_message = "metabase_java_max_ram_percentage must be between 50 and 85."
  }
}

variable "metabase_extra_environment" {
  description = "Additional non-secret Metabase settings, for example MB_EMAIL_SMTP_HOST. Never put secrets here."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for k in keys(var.metabase_extra_environment) :
      !startswith(k, "MB_DB_") && k != "MB_ENCRYPTION_SECRET_KEY" && !can(regex("(?i)(PASS|SECRET|TOKEN|KEY)", k))
    ])
    error_message = "metabase_extra_environment must not set MB_DB_*, MB_ENCRYPTION_SECRET_KEY, or any name containing PASS, SECRET, TOKEN or KEY."
  }
}

# -----------------------------------------------------------------------------
# ECS Fargate
# -----------------------------------------------------------------------------

variable "ecs_cpu" {
  description = "Task CPU units."
  type        = number

  validation {
    condition     = contains([256, 512, 1024, 2048, 4096, 8192, 16384], var.ecs_cpu)
    error_message = "ecs_cpu must be a Fargate value: 256, 512, 1024, 2048, 4096, 8192 or 16384."
  }
}

variable "ecs_memory" {
  description = "Task memory in MiB. Must be valid for ecs_cpu."
  type        = number

  validation {
    condition     = var.ecs_memory >= 1024 && var.ecs_memory % 1024 == 0
    error_message = "ecs_memory must be a multiple of 1024 MiB and at least 1024 (Metabase needs a 1 GiB+ heap)."
  }

  validation {
    condition = contains(lookup({
      "256"   = [512, 1024, 2048]
      "512"   = [1024, 2048, 3072, 4096]
      "1024"  = [for g in range(2, 9) : g * 1024]
      "2048"  = [for g in range(4, 17) : g * 1024]
      "4096"  = [for g in range(8, 31) : g * 1024]
      "8192"  = [for g in range(16, 61, 4) : g * 1024]
      "16384" = [for g in range(32, 121, 8) : g * 1024]
    }, tostring(var.ecs_cpu), []), var.ecs_memory)
    error_message = "ecs_memory is not a valid Fargate memory size for ecs_cpu."
  }
}

variable "ecs_cpu_architecture" {
  description = "X86_64 or ARM64."
  type        = string
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.ecs_cpu_architecture)
    error_message = "ecs_cpu_architecture must be X86_64 or ARM64."
  }
}

variable "ecs_desired_count" {
  description = "Tasks when the service is created. Later changes come from autoscaling or scripts."
  type        = number

  validation {
    condition     = var.ecs_desired_count >= 0 && var.ecs_desired_count <= 10
    error_message = "ecs_desired_count must be between 0 and 10."
  }

  validation {
    condition     = var.ecs_min_capacity <= var.ecs_desired_count && var.ecs_desired_count <= var.ecs_max_capacity
    error_message = "ecs_desired_count must be between ecs_min_capacity and ecs_max_capacity."
  }
}

variable "ecs_enable_autoscaling" {
  description = "Enable target tracking autoscaling on CPU and memory."
  type        = bool
  default     = false
}

variable "ecs_min_capacity" {
  description = "Autoscaling minimum tasks."
  type        = number
  default     = 1

  validation {
    condition     = var.ecs_min_capacity >= 0
    error_message = "ecs_min_capacity must be 0 or more."
  }
}

variable "ecs_max_capacity" {
  description = "Autoscaling maximum tasks."
  type        = number
  default     = 2

  validation {
    condition     = var.ecs_max_capacity >= 1 && var.ecs_max_capacity <= 10
    error_message = "ecs_max_capacity must be between 1 and 10."
  }
}

variable "ecs_autoscaling_cpu_target" {
  description = "Target average CPU percent for autoscaling."
  type        = number
  default     = 60

  validation {
    condition     = var.ecs_autoscaling_cpu_target >= 20 && var.ecs_autoscaling_cpu_target <= 90
    error_message = "ecs_autoscaling_cpu_target must be between 20 and 90."
  }
}

variable "ecs_autoscaling_memory_target" {
  description = "Target average memory percent for autoscaling."
  type        = number
  default     = 75

  validation {
    condition     = var.ecs_autoscaling_memory_target >= 20 && var.ecs_autoscaling_memory_target <= 90
    error_message = "ecs_autoscaling_memory_target must be between 20 and 90."
  }
}

variable "ecs_health_check_grace_period" {
  description = "Seconds to ignore ALB health checks after a task starts (Metabase startup and migrations)."
  type        = number
  default     = 300

  validation {
    condition     = var.ecs_health_check_grace_period >= 60 && var.ecs_health_check_grace_period <= 900
    error_message = "ecs_health_check_grace_period must be between 60 and 900."
  }
}

variable "ecs_deployment_minimum_healthy_percent" {
  description = "100 for config changes. Set to 0 only for a Metabase version upgrade (see docs/deployment.md)."
  type        = number
  default     = 100

  validation {
    condition     = contains([0, 50, 100], var.ecs_deployment_minimum_healthy_percent)
    error_message = "ecs_deployment_minimum_healthy_percent must be 0, 50 or 100."
  }

  validation {
    condition     = var.ecs_deployment_minimum_healthy_percent != 0 || var.ecs_deployment_maximum_percent == 100
    error_message = "Upgrade mode (minimum healthy 0) requires ecs_deployment_maximum_percent = 100 so old and new Metabase versions never run together."
  }
}

variable "ecs_deployment_maximum_percent" {
  description = "200 for config changes. Set to 100 only for a Metabase version upgrade."
  type        = number
  default     = 200

  validation {
    condition     = contains([100, 200], var.ecs_deployment_maximum_percent)
    error_message = "ecs_deployment_maximum_percent must be 100 or 200."
  }
}

variable "enable_ecs_exec" {
  description = "Allow interactive shells into tasks with ECS Exec."
  type        = bool
  default     = false
}

variable "enable_container_insights" {
  description = "Enable Container Insights on the cluster."
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# RDS PostgreSQL
# -----------------------------------------------------------------------------

variable "rds_engine_version" {
  description = "PostgreSQL major.minor version for the application database."
  type        = string
  default     = "17.7"

  validation {
    condition     = can(regex("^1[5-8]\\.[0-9]+$", var.rds_engine_version))
    error_message = "rds_engine_version must be PostgreSQL 15-18 in major.minor form."
  }
}

variable "rds_instance_class" {
  description = "RDS instance class."
  type        = string

  validation {
    condition     = can(regex("^db\\.[a-z0-9]+\\.[a-z0-9]+$", var.rds_instance_class))
    error_message = "rds_instance_class must look like db.t4g.micro."
  }
}

variable "rds_multi_az" {
  description = "Run a synchronous standby in a second AZ."
  type        = bool
  default     = false
}

variable "rds_allocated_storage" {
  description = "Initial gp3 storage in GB."
  type        = number

  validation {
    condition     = var.rds_allocated_storage >= 20 && var.rds_allocated_storage <= 1000
    error_message = "rds_allocated_storage must be between 20 and 1000 GB."
  }
}

variable "rds_max_allocated_storage" {
  description = "Storage autoscaling ceiling in GB."
  type        = number

  validation {
    condition     = var.rds_max_allocated_storage <= 2000
    error_message = "rds_max_allocated_storage must be 2000 GB or less."
  }

  validation {
    condition     = var.rds_max_allocated_storage >= var.rds_allocated_storage
    error_message = "rds_max_allocated_storage must be greater than or equal to rds_allocated_storage."
  }
}

variable "rds_backup_retention_days" {
  description = "Automated backup retention in days."
  type        = number
  default     = 7

  validation {
    condition     = var.rds_backup_retention_days >= 1 && var.rds_backup_retention_days <= 35
    error_message = "rds_backup_retention_days must be between 1 and 35."
  }
}

variable "rds_backup_window" {
  description = "Daily backup window in UTC. Default 17:00-18:00 UTC is 02:00-03:00 JST."
  type        = string
  default     = "17:00-18:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$", var.rds_backup_window))
    error_message = "rds_backup_window must be hh:mm-hh:mm."
  }
}

variable "rds_maintenance_window" {
  description = "Weekly maintenance window in UTC. Default is Monday 03:30-04:30 JST. Must not overlap the backup window."
  type        = string
  default     = "sun:18:30-sun:19:30"

  validation {
    condition     = can(regex("^(mon|tue|wed|thu|fri|sat|sun):[0-2][0-9]:[0-5][0-9]-(mon|tue|wed|thu|fri|sat|sun):[0-2][0-9]:[0-5][0-9]$", var.rds_maintenance_window))
    error_message = "rds_maintenance_window must be ddd:hh:mm-ddd:hh:mm."
  }
}

variable "rds_deletion_protection" {
  description = "Block deletion of the instance through the API."
  type        = bool
  default     = false
}

variable "rds_skip_final_snapshot" {
  description = "Skip the final snapshot when the instance is deleted."
  type        = bool
  default     = true
}

variable "rds_performance_insights" {
  description = "Enable Performance Insights with the free 7-day retention."
  type        = bool
  default     = true
}

variable "rds_monitoring_interval" {
  description = "RDS Enhanced Monitoring interval in seconds: 0 (off), 1, 5, 10, 15, 30 or 60."
  type        = number
  default     = 0

  validation {
    condition     = contains([0, 1, 5, 10, 15, 30, 60], var.rds_monitoring_interval)
    error_message = "rds_monitoring_interval must be 0, 1, 5, 10, 15, 30 or 60."
  }
}

variable "rds_password_version" {
  description = "Increment to generate and store a new application database password."
  type        = number
  default     = 1

  validation {
    condition     = var.rds_password_version >= 1 && floor(var.rds_password_version) == var.rds_password_version
    error_message = "rds_password_version must be a positive integer."
  }
}

# -----------------------------------------------------------------------------
# ALB
# -----------------------------------------------------------------------------

variable "alb_deletion_protection" {
  description = "Block deletion of the ALB through the API."
  type        = bool
  default     = false
}

variable "alb_idle_timeout" {
  description = "ALB idle timeout in seconds. Long-running Metabase queries need more than the 60 s default."
  type        = number
  default     = 300

  validation {
    condition     = var.alb_idle_timeout >= 60 && var.alb_idle_timeout <= 4000
    error_message = "alb_idle_timeout must be between 60 and 4000."
  }
}

variable "enable_alb_access_logs" {
  description = "Write ALB access logs to the S3 log bucket."
  type        = bool
  default     = false
}

variable "log_bucket_retention_days" {
  description = "Days to keep ALB access logs and flow logs in S3."
  type        = number
  default     = 90

  validation {
    condition     = var.log_bucket_retention_days >= 1
    error_message = "log_bucket_retention_days must be at least 1."
  }
}

# -----------------------------------------------------------------------------
# DNS and TLS
# -----------------------------------------------------------------------------

variable "dns_provider" {
  description = "DNS management: route53 creates AWS records; cloudflare creates application and ACM validation CNAMEs in the environment root; external exports records for manual creation."
  type        = string
  default     = "route53"

  validation {
    condition     = contains(["route53", "cloudflare", "external"], var.dns_provider)
    error_message = "dns_provider must be route53, cloudflare or external."
  }
}

variable "cloudflare_zone_name" {
  description = "Existing Cloudflare zone containing metabase_hostname. Required when dns_provider is cloudflare."
  type        = string
  default     = null

  validation {
    condition     = var.dns_provider != "cloudflare" || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.cloudflare_zone_name))
    error_message = "cloudflare_zone_name must be a lowercase domain such as finbert.ngo when dns_provider is cloudflare."
  }
}

variable "route53_zone_name" {
  description = "Existing public Route 53 hosted zone. Required only when dns_provider is route53."
  type        = string
  default     = null

  validation {
    condition     = var.dns_provider != "route53" || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}\\.?$", var.route53_zone_name))
    error_message = "route53_zone_name must be a domain name such as example.com when dns_provider is route53."
  }
}

variable "acm_certificate_arn" {
  description = "Existing ACM certificate in aws_region. null issues a new DNS-validated certificate."
  type        = string
  default     = null

  validation {
    condition     = var.acm_certificate_arn == null || can(regex("^arn:aws[a-z-]*:acm:[a-z0-9-]+:[0-9]{12}:certificate/.+$", var.acm_certificate_arn))
    error_message = "acm_certificate_arn must be null or an ACM certificate ARN."
  }
}

variable "alb_ssl_policy" {
  description = "TLS policy of the HTTPS listener."
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"

  validation {
    condition     = startswith(var.alb_ssl_policy, "ELBSecurityPolicy-TLS13-")
    error_message = "alb_ssl_policy must be a TLS 1.3-capable policy (ELBSecurityPolicy-TLS13-*)."
  }
}

# -----------------------------------------------------------------------------
# Security
# -----------------------------------------------------------------------------

variable "alb_ingress_cidrs" {
  description = "IPv4 CIDRs allowed to reach the ALB. Empty means nobody can connect."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.alb_ingress_cidrs : try(c == "${cidrhost(c, 0)}/${split("/", c)[1]}" && can(cidrnetmask(c)), false)])
    error_message = "Every alb_ingress_cidrs entry must be a canonical IPv4 network CIDR (for example 153.242.169.0/24 or 153.242.169.1/32)."
  }

  validation {
    condition     = !contains(var.alb_ingress_cidrs, "0.0.0.0/0") || (var.allow_public_ingress && length(trimspace(var.public_ingress_approval_ref)) > 0)
    error_message = "0.0.0.0/0 in alb_ingress_cidrs requires allow_public_ingress = true and a non-empty public_ingress_approval_ref."
  }
}

variable "allow_public_ingress" {
  description = "Must be true to allow 0.0.0.0/0 in alb_ingress_cidrs."
  type        = bool
  default     = false
}

variable "public_ingress_approval_ref" {
  description = "Change or ticket reference approving unrestricted public access. Required with allow_public_ingress."
  type        = string
  default     = ""
}

variable "enable_waf" {
  description = "Attach an AWS WAF web ACL to the ALB."
  type        = bool
  default     = false
}

variable "waf_rate_limit" {
  description = "WAF requests per 5 minutes per IP before blocking."
  type        = number
  default     = 2000

  validation {
    condition     = var.waf_rate_limit >= 100 && var.waf_rate_limit <= 2000000000
    error_message = "waf_rate_limit must be at least 100."
  }
}

variable "kms_deletion_window_days" {
  description = "Waiting period before the environment KMS key is deleted."
  type        = number
  default     = 30

  validation {
    condition     = var.kms_deletion_window_days >= 7 && var.kms_deletion_window_days <= 30
    error_message = "kms_deletion_window_days must be between 7 and 30."
  }
}

variable "secret_recovery_window_days" {
  description = "Days a deleted secret can be restored."
  type        = number
  default     = 30

  validation {
    condition     = var.secret_recovery_window_days >= 7 && var.secret_recovery_window_days <= 30
    error_message = "secret_recovery_window_days must be between 7 and 30."
  }
}

# -----------------------------------------------------------------------------
# ECR
# -----------------------------------------------------------------------------

variable "ecr_image_retention_count" {
  description = "Number of images kept in the environment repository."
  type        = number
  default     = 10

  validation {
    condition     = var.ecr_image_retention_count >= 1 && var.ecr_image_retention_count <= 1000
    error_message = "ecr_image_retention_count must be between 1 and 1000."
  }
}

variable "ecr_scan_on_push" {
  description = "Scan images for vulnerabilities on push."
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# Monitoring
# -----------------------------------------------------------------------------

variable "log_retention_days" {
  description = "CloudWatch Logs retention for container and WAF logs."
  type        = number
  default     = 7

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a CloudWatch Logs retention value."
  }
}

variable "alarm_email_addresses" {
  description = "Email addresses subscribed to the alarm SNS topic."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for e in var.alarm_email_addresses : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "alarm_email_addresses must contain valid email addresses."
  }
}

variable "alarm_5xx_threshold" {
  description = "Target 5xx responses per 5 minutes that raise an alarm."
  type        = number
  default     = 10

  validation {
    condition     = var.alarm_5xx_threshold >= 1
    error_message = "alarm_5xx_threshold must be at least 1."
  }
}

# -----------------------------------------------------------------------------
# Backup
# -----------------------------------------------------------------------------

variable "pre_deploy_snapshot" {
  description = "Pipeline and Makefile take a manual RDS snapshot before apply. Exposed as an output; creates no resource."
  type        = bool
  default     = false
}

variable "manual_snapshot_retention_count" {
  description = "Manual pre-deploy snapshots kept by scripts/rds-snapshot.sh; older ones are deleted."
  type        = number
  default     = 5

  validation {
    condition     = var.manual_snapshot_retention_count >= 1 && var.manual_snapshot_retention_count <= 50
    error_message = "manual_snapshot_retention_count must be between 1 and 50."
  }
}

# -----------------------------------------------------------------------------
# Budget
# -----------------------------------------------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD for this environment."
  type        = number

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

variable "budget_alert_emails" {
  description = "Recipients of budget notifications (1-10)."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) >= 1 && length(var.budget_alert_emails) <= 10 && alltrue([for e in var.budget_alert_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "budget_alert_emails must contain 1 to 10 valid email addresses."
  }
}

variable "budget_alert_thresholds" {
  description = "Actual-spend percentages that send a notification. 100% actual and 100% forecast always notify."
  type        = list(number)
  default     = [80, 100]

  validation {
    condition     = alltrue([for t in var.budget_alert_thresholds : t > 0 && t <= 200])
    error_message = "budget_alert_thresholds must be between 1 and 200."
  }
}

# -----------------------------------------------------------------------------
# Resource tags
# -----------------------------------------------------------------------------

variable "owner" {
  description = "Owner tag: team or person responsible."
  type        = string

  validation {
    condition     = length(trimspace(var.owner)) > 0
    error_message = "owner must not be empty."
  }
}

variable "cost_center" {
  description = "CostCenter tag."
  type        = string

  validation {
    condition     = length(trimspace(var.cost_center)) > 0
    error_message = "cost_center must not be empty."
  }
}

variable "additional_tags" {
  description = "Extra tags for every resource. Cannot override Project, Environment, Stack or ManagedBy."
  type        = map(string)
  default     = {}
}
