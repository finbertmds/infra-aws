output "public_base_url" {
  value = module.edge.public_base_url
}

output "cloudfront_distribution_id" {
  value = module.edge.distribution_id
}

output "spa_bucket" {
  value = module.edge.spa_bucket
}

output "landing_bucket" {
  value = module.edge.landing_bucket
}

output "cluster_name" {
  value = module.ecs.cluster_name
}

output "service_names" {
  value = module.ecs.service_names
}

output "task_definition_families" {
  value = module.ecs.task_definition_families
}

output "app_subnet_ids" {
  value = module.network.app_subnet_ids
}

output "migrate_security_group_id" {
  value = module.ecs.security_group_ids["migrate"]
}

output "image_digest_parameter" {
  value = aws_ssm_parameter.image_digest.name
}

output "deployed_image" {
  value = "${var.image_repository_url}@${data.aws_ssm_parameter.image_digest.insecure_value}"
}

output "alarm_topic_arn" {
  value = module.observability.alarm_topic_arn
}

output "log_groups" {
  value = module.ecs.log_group_names
}

output "db_endpoint" {
  value = module.database.address
}

output "db_master_secret_arn" {
  value = module.database.master_secret_arn
}

output "db_app_secret_arn" {
  value = module.database.app_secret_arn
}

output "auth_secret_arn" {
  value = aws_secretsmanager_secret.auth.arn
}

output "queue_urls" {
  value = { for k, q in module.queues.queues : k => q.url }
}

output "schedule_group" {
  value = module.scheduler.schedule_group
}
