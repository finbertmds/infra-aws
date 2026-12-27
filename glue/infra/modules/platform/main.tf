###############################################################################
# Platform = the whole data integration stack for one environment.
# Glue jobs, triggers and IAM S3 prefixes are derived from src/config/datasets/*.json:
# adding a dataset JSON adds its job, trigger and permissions on the next apply.
###############################################################################

locals {
  name_prefix = "${var.project}-${var.environment}"
  repo_root   = abspath(var.repo_root)
  config_dir  = "${local.repo_root}/src/config/datasets"

  raw_configs = {
    for f in fileset(local.config_dir, "*.json") :
    trimsuffix(f, ".json") => jsondecode(file("${local.config_dir}/${f}"))
  }

  # Environment overrides (e.g. bigger workers in prd, disabled datasets in dev).
  enabled = {
    for k, v in local.raw_configs : k => v
    if try(var.dataset_overrides[k].enabled, true)
  }

  jobs = {
    for k, v in local.enabled : k => {
      runtime             = try(v.runtime.type, "python_shell")
      load_mode           = v.target.load_mode
      trigger             = try(v.trigger.type, "event")
      max_capacity        = try(v.runtime.max_capacity, 0.0625)
      worker_type         = coalesce(try(var.dataset_overrides[k].worker_type, null), try(v.runtime.worker_type, "G.1X"))
      number_of_workers   = coalesce(try(var.dataset_overrides[k].number_of_workers, null), try(v.runtime.number_of_workers, 2))
      execution_class     = try(v.runtime.execution_class, "STANDARD")
      timeout_minutes     = try(v.runtime.timeout_minutes, 60)
      max_retries         = try(v.runtime.max_retries, 0)
      max_concurrent_runs = try(v.runtime.max_concurrent_runs, 1)
      hmac                = try(v.runtime.hmac, false)
    }
  }

  needs_hmac = anytrue([for j in values(local.jobs) : j.hmac])
}

module "security" {
  source             = "../security"
  name_prefix        = local.name_prefix
  create_hmac_secret = local.needs_hmac
  tags               = var.tags
}

module "storage" {
  source                  = "../storage"
  name_prefix             = local.name_prefix
  bucket_name_suffix      = var.bucket_name_suffix
  kms_key_arn             = module.security.kms_key_arn
  force_destroy           = var.force_destroy_buckets
  uploader_principal_arns = var.uploader_principal_arns
  archive_expiration_days = var.archive_expiration_days
  tags                    = var.tags
}

module "network" {
  source                     = "../network"
  name_prefix                = local.name_prefix
  create_vpc                 = var.create_vpc
  vpc_cidr                   = var.vpc_cidr
  azs                        = var.azs
  private_subnet_cidrs       = var.private_subnet_cidrs
  existing_vpc_id            = var.existing_vpc_id
  existing_subnet_ids        = var.existing_subnet_ids
  existing_route_table_ids   = var.existing_route_table_ids
  interface_endpoints        = var.interface_endpoints
  enable_nat_gateway         = var.enable_nat_gateway
  tidb_endpoint_service_name = var.tidb_endpoint_service_name
  tidb_private_dns_enabled   = var.tidb_private_dns_enabled
  tidb_cidr_blocks           = var.tidb_cidr_blocks
  tags                       = var.tags
}

module "monitoring" {
  source             = "../monitoring"
  name_prefix        = local.name_prefix
  kms_key_arn        = module.security.kms_key_arn
  alarm_emails       = var.alarm_emails
  log_retention_days = var.log_retention_days
  state_machine_arn  = module.orchestration.state_machine_arn
  event_rule_names   = module.orchestration.event_rule_names
  tags               = var.tags
}

module "iam" {
  source           = "../iam"
  name_prefix      = local.name_prefix
  data_bucket_arn  = module.storage.data_bucket_arn
  etl_bucket_arn   = module.storage.etl_bucket_arn
  dataset_prefixes = [for k, v in local.enabled : v.source.prefix]
  kms_key_arn      = module.security.kms_key_arn
  secret_arns      = [module.security.tidb_secret_arn, module.security.hmac_secret_arn]
  sns_topic_arn    = module.monitoring.sns_topic_arn
  dlq_arn          = module.monitoring.dlq_arn
  vpc_id           = module.network.vpc_id
  tags             = var.tags
}

module "glue" {
  source            = "../glue"
  name_prefix       = local.name_prefix
  datasets          = local.jobs
  glue_role_arn     = module.iam.glue_role_arn
  subnets           = module.network.subnets
  security_group_id = module.network.glue_security_group_id
  etl_bucket_name   = module.storage.etl_bucket_name
  data_bucket_name  = module.storage.data_bucket_name
  kms_key_arn       = module.security.kms_key_arn
  tidb_secret_arn   = module.security.tidb_secret_arn
  hmac_secret_arn   = module.security.hmac_secret_arn
  tidb_ca_s3_uri    = var.tidb_ca_s3_uri
  tidb_tls          = var.tidb_tls
  glue_version      = var.glue_version
  log_group_name    = module.monitoring.glue_log_group_name
  jobs_dir          = "${local.repo_root}/src/jobs"
  config_dir        = local.config_dir
  sql_dir           = "${local.repo_root}/sql"
  dist_dir          = "${local.repo_root}/dist"
  tags              = var.tags
}

module "orchestration" {
  source          = "../orchestration"
  name_prefix     = local.name_prefix
  definition_file = "${local.repo_root}/workflows/step_functions/ingest.asl.json"
  datasets = {
    for k, v in local.enabled : k => {
      job_name            = module.glue.job_names[k]
      trigger             = try(v.trigger.type, "event")
      prefix              = v.source.prefix
      suffixes            = try(v.trigger.suffixes, [])
      schedule_expression = try(v.trigger.schedule_expression, "")
      timezone            = try(v.trigger.timezone, "Asia/Tokyo")
    }
  }
  states_role_arn    = module.iam.states_role_arn
  events_role_arn    = module.iam.events_role_arn
  scheduler_role_arn = module.iam.scheduler_role_arn
  data_bucket_name   = module.storage.data_bucket_name
  sns_topic_arn      = module.monitoring.sns_topic_arn
  dlq_arn            = module.monitoring.dlq_arn
  sfn_log_group_arn  = module.monitoring.sfn_log_group_arn
  enable_triggers    = var.enable_triggers
  tags               = var.tags
}
