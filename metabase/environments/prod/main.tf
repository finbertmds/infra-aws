locals {
  # The environment this root module is allowed to manage.
  root_environment = "prod"
}

resource "terraform_data" "environment_check" {
  input = var.environment

  lifecycle {
    precondition {
      condition     = var.environment == local.root_environment
      error_message = "This is the ${local.root_environment} root module but environment = \"${var.environment}\"."
    }
  }
}

module "stack" {
  source = "../../modules/stack"

  # General
  project_name = var.project_name
  environment  = var.environment
  timezone     = var.timezone

  # Networking
  vpc_cidr                    = var.vpc_cidr
  az_count                    = var.az_count
  availability_zone_ids       = var.availability_zone_ids
  nat_gateway_mode            = var.nat_gateway_mode
  enable_interface_endpoints  = var.enable_interface_endpoints
  interface_endpoint_services = var.interface_endpoint_services
  enable_vpc_flow_logs        = var.enable_vpc_flow_logs
  flow_logs_traffic_type      = var.flow_logs_traffic_type

  # Metabase
  metabase_image                   = var.metabase_image
  metabase_hostname                = var.metabase_hostname
  metabase_app_db_pool_size        = var.metabase_app_db_pool_size
  metabase_java_max_ram_percentage = var.metabase_java_max_ram_percentage
  metabase_extra_environment       = var.metabase_extra_environment

  # ECS Fargate
  ecs_cpu                                = var.ecs_cpu
  ecs_memory                             = var.ecs_memory
  ecs_cpu_architecture                   = var.ecs_cpu_architecture
  ecs_desired_count                      = var.ecs_desired_count
  ecs_enable_autoscaling                 = var.ecs_enable_autoscaling
  ecs_min_capacity                       = var.ecs_min_capacity
  ecs_max_capacity                       = var.ecs_max_capacity
  ecs_autoscaling_cpu_target             = var.ecs_autoscaling_cpu_target
  ecs_autoscaling_memory_target          = var.ecs_autoscaling_memory_target
  ecs_health_check_grace_period          = var.ecs_health_check_grace_period
  ecs_deployment_minimum_healthy_percent = var.ecs_deployment_minimum_healthy_percent
  ecs_deployment_maximum_percent         = var.ecs_deployment_maximum_percent
  enable_ecs_exec                        = var.enable_ecs_exec
  enable_container_insights              = var.enable_container_insights

  # RDS PostgreSQL
  rds_engine_version        = var.rds_engine_version
  rds_instance_class        = var.rds_instance_class
  rds_multi_az              = var.rds_multi_az
  rds_allocated_storage     = var.rds_allocated_storage
  rds_max_allocated_storage = var.rds_max_allocated_storage
  rds_backup_retention_days = var.rds_backup_retention_days
  rds_backup_window         = var.rds_backup_window
  rds_maintenance_window    = var.rds_maintenance_window
  rds_deletion_protection   = var.rds_deletion_protection
  rds_skip_final_snapshot   = var.rds_skip_final_snapshot
  rds_performance_insights  = var.rds_performance_insights
  rds_monitoring_interval   = var.rds_monitoring_interval
  rds_password_version      = var.rds_password_version

  # ALB
  alb_deletion_protection   = var.alb_deletion_protection
  alb_idle_timeout          = var.alb_idle_timeout
  enable_alb_access_logs    = var.enable_alb_access_logs
  log_bucket_retention_days = var.log_bucket_retention_days

  # DNS and TLS
  dns_provider                       = var.dns_provider
  route53_zone_name                  = var.route53_zone_name
  acm_certificate_arn                = var.acm_certificate_arn
  cloudflare_validation_record_fqdns = [for record in cloudflare_dns_record.acm_validation : record.name]
  alb_ssl_policy                     = var.alb_ssl_policy

  # Security
  alb_ingress_cidrs           = var.alb_ingress_cidrs
  allow_public_ingress        = var.allow_public_ingress
  public_ingress_approval_ref = var.public_ingress_approval_ref
  enable_waf                  = var.enable_waf
  waf_rate_limit              = var.waf_rate_limit
  kms_deletion_window_days    = var.kms_deletion_window_days
  secret_recovery_window_days = var.secret_recovery_window_days

  # ECR
  ecr_image_retention_count = var.ecr_image_retention_count
  ecr_scan_on_push          = var.ecr_scan_on_push

  # Monitoring
  log_retention_days    = var.log_retention_days
  alarm_email_addresses = var.alarm_email_addresses
  alarm_5xx_threshold   = var.alarm_5xx_threshold

  # Budget
  monthly_budget_usd      = var.monthly_budget_usd
  budget_alert_emails     = var.budget_alert_emails
  budget_alert_thresholds = var.budget_alert_thresholds

  depends_on = [terraform_data.environment_check, terraform_data.production_guardrails]
}
