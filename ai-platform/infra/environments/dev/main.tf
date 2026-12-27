module "platform" {
  source = "../../modules/platform"
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  project              = var.project
  environment          = "dev"
  image_repository_url = var.image_repository_url
  initial_image_digest = var.initial_image_digest
  create_services      = var.create_services

  vpc_cidr            = var.vpc_cidr
  nat_mode            = var.nat_mode
  interface_endpoints = var.interface_endpoints

  db                  = var.db
  deletion_protection = var.deletion_protection
  api                 = var.api
  queues              = var.queues
  consumers           = var.consumers
  exec_services       = var.exec_services
  schedules           = var.schedules
  enable_xray         = var.enable_xray
  log_retention_days  = var.log_retention_days

  llm_provider              = var.llm_provider
  bedrock_model_id          = var.bedrock_model_id
  bedrock_resource_arns     = var.bedrock_resource_arns
  openai_api_key_secret_arn = var.openai_api_key_secret_arn

  demo_auth             = var.demo_auth
  expose_mcp            = var.expose_mcp
  domain_name           = var.domain_name
  landing_domain_name   = var.landing_domain_name
  hosted_zone_id        = var.hosted_zone_id
  enable_landing        = var.enable_landing
  force_destroy_buckets = var.force_destroy_buckets
  alarm_emails          = var.alarm_emails
}
