module "platform" {
  source      = "../../modules/platform"
  project     = var.project
  environment = "dev"
  repo_root   = "${path.root}/../../.."

  bucket_name_suffix      = var.bucket_name_suffix
  force_destroy_buckets   = var.force_destroy_buckets
  uploader_principal_arns = var.uploader_principal_arns
  archive_expiration_days = var.archive_expiration_days

  create_vpc               = var.create_vpc
  vpc_cidr                 = var.vpc_cidr
  azs                      = var.azs
  private_subnet_cidrs     = var.private_subnet_cidrs
  existing_vpc_id          = var.existing_vpc_id
  existing_subnet_ids      = var.existing_subnet_ids
  existing_route_table_ids = var.existing_route_table_ids
  interface_endpoints      = var.interface_endpoints
  enable_nat_gateway       = var.enable_nat_gateway

  tidb_endpoint_service_name = var.tidb_endpoint_service_name
  tidb_private_dns_enabled   = var.tidb_private_dns_enabled
  tidb_cidr_blocks           = var.tidb_cidr_blocks
  tidb_ca_s3_uri             = var.tidb_ca_s3_uri
  tidb_tls                   = var.tidb_tls

  glue_version      = var.glue_version
  dataset_overrides = var.dataset_overrides
  enable_triggers   = var.enable_triggers

  alarm_emails       = var.alarm_emails
  log_retention_days = var.log_retention_days
}
