output "name_prefix" {
  value = module.platform.name_prefix
}

output "data_bucket" {
  value = module.platform.data_bucket
}

output "etl_bucket" {
  value = module.platform.etl_bucket
}

output "glue_jobs" {
  value = module.platform.glue_jobs
}

output "state_machine_arn" {
  value = module.platform.state_machine_arn
}

output "tidb_secret_arn" {
  description = "Put the TiDB credentials JSON into this secret (see docs/08_deployment_guide.md)."
  value       = module.platform.tidb_secret_arn
}

output "hmac_secret_arn" {
  value = module.platform.hmac_secret_arn
}

output "alert_topic_arn" {
  value = module.platform.alert_topic_arn
}

output "trigger_dlq_url" {
  value = module.platform.trigger_dlq_url
}

output "vpc_id" {
  value = module.platform.vpc_id
}
