###############################################################################
# Platform = network + database + queues + ALB + ECS + scheduler + edge +
# observability for one environment. Environment roots (dev, prod) only set
# variables.
###############################################################################

data "aws_region" "current" {}

locals {
  name   = "${var.project}-${var.environment}"
  region = data.aws_region.current.region

  enabled_consumers = { for k, c in var.consumers : k => c if c.enabled }
  # The API may only enqueue to queues that have a consumer.
  producer_queues = distinct([for c in values(local.enabled_consumers) : c.queue])

  common_environment = {
    ENVIRONMENT  = var.environment
    LOG_LEVEL    = var.log_level
    AWS_REGION   = local.region
    LLM_PROVIDER = var.llm_provider
  }

  workloads = merge(
    {
      api = {
        kind          = "service"
        command       = ["api"]
        cpu           = var.api.cpu
        memory        = var.api.memory
        db_access     = "runtime"
        queues_send   = local.producer_queues
        bedrock       = true
        auth_secret   = true
        load_balanced = true
        desired_count = var.api.min_count
        min_count     = var.api.min_count
        max_count     = var.api.max_count
        autoscaling   = "cpu"
        environment = {
          DEMO_AUTH             = tostring(var.demo_auth)
          PUBLIC_BASE_URL       = module.edge.public_base_url
          BEDROCK_MODEL_ID      = var.bedrock_model_id
          BEDROCK_REGION        = coalesce(var.bedrock_region, local.region)
          OPENAI_BASE_URL       = var.openai_base_url
          OPENAI_MODEL          = var.openai_model
          SSE_HEARTBEAT_SECONDS = "15"
          DB_POOL_MAX           = tostring(var.api.db_pool_max)
        }
      }
      "run-task" = {
        kind        = "task"
        command     = ["run-task", "reconcile-stuck-jobs"]
        db_access   = "runtime"
        queues_send = local.producer_queues
        environment = { STUCK_JOB_MINUTES = tostring(var.stuck_job_minutes) }
      }
      migrate = {
        kind      = "task"
        command   = ["migrate"]
        db_access = "master"
      }
      "bootstrap-db" = {
        kind      = "task"
        command   = ["bootstrap-db"]
        db_access = "master"
      }
    },
    {
      for k, c in local.enabled_consumers : k => {
        kind           = "service"
        command        = c.command
        cpu            = c.cpu
        memory         = c.memory
        db_access      = "runtime"
        queues_consume = [c.queue]
        desired_count  = c.min_count
        min_count      = c.min_count
        max_count      = c.max_count
        autoscaling    = "backlog"
        backlog_target = c.backlog_target
        environment    = { JOB_MAX_ATTEMPTS = tostring(var.job_max_attempts) }
      }
    }
  )
}

# ------------------------------------------------------------- deployed image
# CI writes the digest here (scripts/deploy.sh); Terraform reads it, so a
# later apply keeps whatever was deployed. Terraform only sets the first value.
resource "aws_ssm_parameter" "image_digest" {
  name           = "/${var.project}/${var.environment}/image-digest"
  description    = "Deployed image digest (sha256:...) for ${local.name}; written by CI"
  type           = "String"
  insecure_value = var.initial_image_digest
  lifecycle {
    ignore_changes = [insecure_value, value]
  }
}

data "aws_ssm_parameter" "image_digest" {
  name       = aws_ssm_parameter.image_digest.name
  depends_on = [aws_ssm_parameter.image_digest]
}

# ------------------------------------------------------------- auth secret
ephemeral "random_password" "auth" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "auth" {
  name                    = "${local.name}/auth-secret"
  description             = "HMAC key for API/MCP bearer tokens (value not in Terraform state)"
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "auth" {
  secret_id                = aws_secretsmanager_secret.auth.id
  secret_string_wo         = ephemeral.random_password.auth.result
  secret_string_wo_version = var.auth_secret_version
}

# ------------------------------------------------------------- modules
module "network" {
  source              = "../network"
  name                = local.name
  cidr_block          = var.vpc_cidr
  nat_mode            = var.nat_mode
  interface_endpoints = var.interface_endpoints
}

module "queues" {
  source = "../queues"
  name   = local.name
  queues = var.queues
}

module "alb" {
  source              = "../alb"
  name                = local.name
  vpc_id              = module.network.vpc_id
  vpc_cidr            = module.network.vpc_cidr
  subnet_ids          = module.network.app_subnet_ids
  deletion_protection = var.deletion_protection
}

module "database" {
  source                      = "../database"
  name                        = local.name
  vpc_id                      = module.network.vpc_id
  subnet_ids                  = module.network.database_subnet_ids
  client_security_group_ids   = module.ecs.db_client_security_group_ids
  instance_class              = var.db.instance_class
  allocated_storage           = var.db.allocated_storage
  max_allocated_storage       = var.db.max_allocated_storage
  multi_az                    = var.db.multi_az
  deletion_protection         = var.deletion_protection
  final_snapshot              = var.db.final_snapshot
  backup_retention_days       = var.db.backup_retention_days
  performance_insights        = var.db.performance_insights
  app_password_version        = var.db.app_password_version
  secret_recovery_window_days = var.secret_recovery_window_days
}

module "ecs" {
  source                = "../ecs"
  name                  = local.name
  environment           = var.environment
  vpc_id                = module.network.vpc_id
  subnet_ids            = module.network.app_subnet_ids
  image                 = "${var.image_repository_url}@${data.aws_ssm_parameter.image_digest.insecure_value}"
  workloads             = local.workloads
  create_services       = var.create_services
  common_environment    = local.common_environment
  auth_secret_arn       = aws_secretsmanager_secret.auth.arn
  extra_secrets         = var.openai_api_key_secret_arn == null ? {} : { OPENAI_API_KEY = var.openai_api_key_secret_arn }
  queues                = module.queues.queues
  bedrock_resource_arns = var.bedrock_resource_arns
  alb_target_group_arn  = module.alb.target_group_arn
  alb_security_group_id = module.alb.security_group_id
  alb_resource_label    = "${module.alb.arn_suffix}/${module.alb.target_group_arn_suffix}"
  log_retention_days    = var.log_retention_days
  enable_xray           = var.enable_xray
  exec_services         = var.exec_services
  db = {
    host              = module.database.address
    port              = module.database.port
    name              = module.database.db_name
    app_user          = module.database.app_db_user
    app_secret_arn    = module.database.app_secret_arn
    master_secret_arn = module.database.master_secret_arn
    security_group_id = module.database.security_group_id
  }
}

module "observability" {
  source                  = "../observability"
  name                    = local.name
  alarm_emails            = var.alarm_emails
  alb_arn_suffix          = module.alb.arn_suffix
  target_group_arn_suffix = module.alb.target_group_arn_suffix
  queues                  = module.queues.queues
  db_instance_id          = module.database.instance_id
}

module "scheduler" {
  source             = "../scheduler"
  name               = local.name
  cluster_arn        = module.ecs.cluster_arn
  subnet_ids         = module.network.app_subnet_ids
  execution_role_arn = module.ecs.execution_role_arn
  alarm_topic_arn    = module.observability.alarm_topic_arn
  log_retention_days = var.log_retention_days
  timezone           = var.schedule_timezone
  schedules = {
    for k, s in var.schedules : k => {
      expression          = s.expression
      command             = ["run-task", k]
      enabled             = s.enabled && var.create_services
      task_definition_arn = module.ecs.task_definition_arns["run-task"]
      family              = module.ecs.task_definition_families["run-task"]
      task_role_arn       = module.ecs.task_role_arns["run-task"]
      security_group_id   = module.ecs.security_group_ids["run-task"]
    }
  }
}

module "edge" {
  source = "../edge"
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  name                  = local.name
  vpc_id                = module.network.vpc_id
  internet_gateway_id   = module.network.internet_gateway_id
  alb_arn               = module.alb.arn
  alb_dns_name          = module.alb.dns_name
  alb_listener_arn      = module.alb.listener_arn
  alb_security_group_id = module.alb.security_group_id
  expose_mcp            = var.expose_mcp
  waf_rate_limit        = var.waf_rate_limit
  price_class           = var.price_class
  domain_name           = var.domain_name
  landing_domain_name   = var.landing_domain_name
  hosted_zone_id        = var.hosted_zone_id
  enable_landing        = var.enable_landing
  force_destroy_buckets = var.force_destroy_buckets
}
