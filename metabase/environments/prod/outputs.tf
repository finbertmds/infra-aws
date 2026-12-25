output "environment" {
  description = "Environment managed by this root."
  value       = var.environment
}

output "aws_region" {
  description = "Deployment region."
  value       = var.aws_region
}

output "metabase_url" {
  description = "Metabase URL."
  value       = module.stack.metabase_url
}

output "metabase_version" {
  description = "Metabase release declared for the deployed image."
  value       = var.metabase_version
}

output "metabase_image" {
  description = "Deployed image reference."
  value       = var.metabase_image
}

output "alb_dns_name" {
  description = "ALB DNS name."
  value       = module.stack.alb_dns_name
}

output "nat_public_ips" {
  description = "NAT egress IPs to allowlist at external data sources."
  value       = module.stack.nat_public_ips
}

output "ecs_cluster_name" {
  description = "ECS cluster name."
  value       = module.stack.ecs_cluster_name
}

output "ecs_service_name" {
  description = "ECS service name."
  value       = module.stack.ecs_service_name
}

output "ecs_log_group" {
  description = "Container log group."
  value       = module.stack.ecs_log_group
}

output "ecr_repository_url" {
  description = "Environment ECR repository URL."
  value       = module.stack.ecr_repository_url
}

output "ecr_repository_name" {
  description = "Environment ECR repository name."
  value       = module.stack.ecr_repository_name
}

output "rds_identifier" {
  description = "RDS instance identifier."
  value       = module.stack.rds_identifier
}

output "rds_endpoint" {
  description = "RDS endpoint host."
  value       = module.stack.rds_endpoint
}

output "database_secret_arn" {
  description = "Secret holding the application DB login."
  value       = module.stack.database_secret_arn
}

output "encryption_key_secret_arn" {
  description = "Secret holding MB_ENCRYPTION_SECRET_KEY."
  value       = module.stack.encryption_key_secret_arn
}

output "alerts_topic_arn" {
  description = "SNS alerts topic."
  value       = module.stack.alerts_topic_arn
}

output "alarm_names" {
  description = "CloudWatch alarm names."
  value       = module.stack.alarm_names
}

output "log_bucket" {
  description = "S3 log bucket, or null."
  value       = module.stack.log_bucket
}

output "pre_deploy_snapshot" {
  description = "Whether the pipeline takes an RDS snapshot before apply."
  value       = var.pre_deploy_snapshot
}

output "manual_snapshot_retention_count" {
  description = "Manual snapshots kept by scripts/rds-snapshot.sh."
  value       = var.manual_snapshot_retention_count
}

output "target_group_arn" {
  description = "ALB target group ARN."
  value       = module.stack.target_group_arn
}

output "acm_dns_validation_records" {
  description = "ACM validation CNAME records; automatically managed in cloudflare mode, manually created in external mode."
  value       = module.stack.acm_dns_validation_records
}

output "external_dns_record" {
  description = "Application CNAME; managed automatically in cloudflare mode, manually in external mode, null for Route 53."
  value       = module.stack.external_dns_record
}
