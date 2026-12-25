output "name_prefix" {
  description = "{project}-{environment}."
  value       = local.name_prefix
}

output "metabase_url" {
  description = "Metabase URL."
  value       = module.alb.url
}

output "alb_dns_name" {
  description = "ALB DNS name."
  value       = module.alb.alb_dns_name
}

output "vpc_id" {
  description = "VPC ID."
  value       = module.network.vpc_id
}

output "nat_public_ips" {
  description = "NAT egress IPs to allowlist at external data sources."
  value       = module.network.nat_public_ips
}

output "ecs_cluster_name" {
  description = "ECS cluster name."
  value       = module.ecs_service.cluster_name
}

output "ecs_service_name" {
  description = "ECS service name."
  value       = module.ecs_service.service_name
}

output "ecs_log_group" {
  description = "Container log group."
  value       = module.ecs_service.log_group_name
}

output "ecr_repository_url" {
  description = "Environment ECR repository URL."
  value       = module.ecr.repository_url
}

output "ecr_repository_name" {
  description = "Environment ECR repository name."
  value       = module.ecr.repository_name
}

output "rds_identifier" {
  description = "RDS instance identifier."
  value       = module.rds.identifier
}

output "rds_endpoint" {
  description = "RDS endpoint host."
  value       = module.rds.address
}

output "database_secret_arn" {
  description = "Secret holding the application DB login."
  value       = module.secrets.database_secret_arn
}

output "encryption_key_secret_arn" {
  description = "Secret holding MB_ENCRYPTION_SECRET_KEY."
  value       = module.secrets.encryption_key_secret_arn
}

output "alerts_topic_arn" {
  description = "SNS alerts topic."
  value       = module.monitoring.sns_topic_arn
}

output "alarm_names" {
  description = "CloudWatch alarm names."
  value       = module.monitoring.alarm_names
}

output "kms_key_arn" {
  description = "Environment KMS key."
  value       = module.kms.key_arn
}

output "log_bucket" {
  description = "S3 log bucket, or null."
  value       = local.needs_logs ? module.log_bucket[0].bucket_id : null
}

output "target_group_arn" {
  description = "ALB target group ARN."
  value       = module.alb.target_group_arn
}

output "acm_dns_validation_records" {
  description = "ACM validation CNAME records; automatically managed in cloudflare mode, manually created in external mode."
  value       = module.alb.acm_dns_validation_records
}

output "external_dns_record" {
  description = "Application CNAME; managed automatically in cloudflare mode, manually in external mode, null for Route 53."
  value       = module.alb.external_dns_record
}
