locals {
  name_prefix   = "${var.project_name}-${var.environment}"
  is_prod       = var.environment == "prod"
  needs_logs    = var.enable_alb_access_logs || var.enable_vpc_flow_logs
  db_name       = replace(var.project_name, "-", "_")
  ecr_repo_name = local.name_prefix
}

module "kms" {
  source = "../kms"

  name_prefix          = local.name_prefix
  deletion_window_days = var.kms_deletion_window_days
}

module "log_bucket" {
  source = "../log_bucket"
  count  = local.needs_logs ? 1 : 0

  name_prefix    = local.name_prefix
  retention_days = var.log_bucket_retention_days
  force_destroy  = !local.is_prod
}

module "network" {
  source = "../network"

  name_prefix                 = local.name_prefix
  vpc_cidr                    = var.vpc_cidr
  az_count                    = var.az_count
  availability_zone_ids       = var.availability_zone_ids
  nat_gateway_mode            = var.nat_gateway_mode
  enable_interface_endpoints  = var.enable_interface_endpoints
  interface_endpoint_services = var.interface_endpoint_services
  enable_flow_logs            = var.enable_vpc_flow_logs
  flow_logs_traffic_type      = var.flow_logs_traffic_type
  flow_logs_bucket_arn        = local.needs_logs ? module.log_bucket[0].bucket_arn : null
}

module "security_groups" {
  source = "../security_groups"

  name_prefix       = local.name_prefix
  vpc_id            = module.network.vpc_id
  alb_ingress_cidrs = var.alb_ingress_cidrs

}

module "ecr" {
  source = "../ecr"

  repository_name       = local.ecr_repo_name
  image_retention_count = var.ecr_image_retention_count
  scan_on_push          = var.ecr_scan_on_push
  kms_key_arn           = module.kms.key_arn
  force_delete          = !local.is_prod
}

module "secrets" {
  source = "../secrets"

  project_name         = var.project_name
  environment          = var.environment
  kms_key_arn          = module.kms.key_arn
  recovery_window_days = var.secret_recovery_window_days
}

module "rds" {
  source = "../rds"

  name_prefix           = local.name_prefix
  environment           = var.environment
  subnet_ids            = module.network.db_subnet_ids
  db_security_group_id  = module.security_groups.db_sg_id
  engine_version        = var.rds_engine_version
  instance_class        = var.rds_instance_class
  db_name               = local.db_name
  db_username           = local.db_name
  password_version      = var.rds_password_version
  db_secret_id          = module.secrets.database_secret_id
  allocated_storage     = var.rds_allocated_storage
  max_allocated_storage = var.rds_max_allocated_storage
  kms_key_arn           = module.kms.key_arn
  multi_az              = var.rds_multi_az
  backup_retention_days = var.rds_backup_retention_days
  backup_window         = var.rds_backup_window
  maintenance_window    = var.rds_maintenance_window
  deletion_protection   = var.rds_deletion_protection
  skip_final_snapshot   = var.rds_skip_final_snapshot
  performance_insights  = var.rds_performance_insights
  monitoring_interval   = var.rds_monitoring_interval
  log_retention_days    = var.log_retention_days
}

module "alb" {
  source = "../alb"

  name_prefix                        = local.name_prefix
  vpc_id                             = module.network.vpc_id
  public_subnet_ids                  = module.network.public_subnet_ids
  alb_security_group_id              = module.security_groups.alb_sg_id
  idle_timeout                       = var.alb_idle_timeout
  deletion_protection                = var.alb_deletion_protection
  ssl_policy                         = var.alb_ssl_policy
  certificate_arn                    = var.acm_certificate_arn
  cloudflare_validation_record_fqdns = var.cloudflare_validation_record_fqdns
  hostname                           = var.metabase_hostname
  dns_provider                       = var.dns_provider
  route53_zone_name                  = var.route53_zone_name
  access_logs_bucket                 = var.enable_alb_access_logs ? module.log_bucket[0].bucket_id : null
}

module "waf" {
  source = "../waf"
  count  = var.enable_waf ? 1 : 0

  name_prefix        = local.name_prefix
  alb_arn            = module.alb.alb_arn
  rate_limit         = var.waf_rate_limit
  log_retention_days = var.log_retention_days
  kms_key_arn        = module.kms.key_arn
}

module "ecs_service" {
  source = "../ecs_service"

  name_prefix                        = local.name_prefix
  environment                        = var.environment
  timezone                           = var.timezone
  image                              = var.metabase_image
  cpu                                = var.ecs_cpu
  memory                             = var.ecs_memory
  cpu_architecture                   = var.ecs_cpu_architecture
  desired_count                      = var.ecs_desired_count
  enable_autoscaling                 = var.ecs_enable_autoscaling
  min_capacity                       = var.ecs_min_capacity
  max_capacity                       = var.ecs_max_capacity
  autoscaling_cpu_target             = var.ecs_autoscaling_cpu_target
  autoscaling_memory_target          = var.ecs_autoscaling_memory_target
  health_check_grace_period          = var.ecs_health_check_grace_period
  deployment_minimum_healthy_percent = var.ecs_deployment_minimum_healthy_percent
  deployment_maximum_percent         = var.ecs_deployment_maximum_percent
  enable_ecs_exec                    = var.enable_ecs_exec
  enable_container_insights          = var.enable_container_insights
  log_retention_days                 = var.log_retention_days
  kms_key_arn                        = module.kms.key_arn
  app_subnet_ids                     = module.network.app_subnet_ids
  app_security_group_id              = module.security_groups.app_sg_id
  target_group_arn                   = module.alb.target_group_arn
  db_host                            = module.rds.address
  db_port                            = module.rds.port
  db_name                            = module.rds.db_name
  db_secret_arn                      = module.secrets.database_secret_arn
  encryption_key_secret_arn          = module.secrets.encryption_key_secret_arn
  site_url                           = module.alb.url
  app_db_pool_size                   = var.metabase_app_db_pool_size
  java_max_ram_percentage            = var.metabase_java_max_ram_percentage
  extra_environment                  = var.metabase_extra_environment

  # The HTTPS listener must exist before the service registers targets.
  depends_on = [module.alb]
}

module "monitoring" {
  source = "../monitoring"

  name_prefix              = local.name_prefix
  kms_key_arn              = module.kms.key_arn
  alarm_email_addresses    = var.alarm_email_addresses
  alb_arn_suffix           = module.alb.alb_arn_suffix
  target_group_arn_suffix  = module.alb.target_group_arn_suffix
  ecs_cluster_name         = module.ecs_service.cluster_name
  ecs_service_name         = module.ecs_service.service_name
  rds_identifier           = module.rds.identifier
  alarm_5xx_threshold      = var.alarm_5xx_threshold
  min_healthy_hosts        = max(1, var.ecs_min_capacity)
  db_connections_threshold = floor(var.ecs_max_capacity * var.metabase_app_db_pool_size * 0.9)
}

module "budget" {
  source = "../budget"

  name_prefix        = local.name_prefix
  monthly_budget_usd = var.monthly_budget_usd
  alert_emails       = var.budget_alert_emails
  alert_thresholds   = var.budget_alert_thresholds
}
