# Consumed by CI (scripts/deploy.sh reads `terraform output -json`).
output "public_base_url" {
  value = module.platform.public_base_url
}

output "cloudfront_distribution_id" {
  value = module.platform.cloudfront_distribution_id
}

output "spa_bucket" {
  value = module.platform.spa_bucket
}

output "cluster_name" {
  value = module.platform.cluster_name
}

output "service_names" {
  value = module.platform.service_names
}

output "task_definition_families" {
  value = module.platform.task_definition_families
}

output "app_subnet_ids" {
  value = module.platform.app_subnet_ids
}

output "migrate_security_group_id" {
  value = module.platform.migrate_security_group_id
}

output "image_digest_parameter" {
  value = module.platform.image_digest_parameter
}

output "deployed_image" {
  value = module.platform.deployed_image
}

output "alarm_topic_arn" {
  value = module.platform.alarm_topic_arn
}

output "log_groups" {
  value = module.platform.log_groups
}

output "auth_secret_arn" {
  value = module.platform.auth_secret_arn
}

output "queue_urls" {
  value = module.platform.queue_urls
}
