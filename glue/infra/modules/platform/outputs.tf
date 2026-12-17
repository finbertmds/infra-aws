output "name_prefix" {
  value = local.name_prefix
}

output "data_bucket" {
  value = module.storage.data_bucket_name
}

output "etl_bucket" {
  value = module.storage.etl_bucket_name
}

output "glue_jobs" {
  value = module.glue.job_names
}

output "state_machine_arn" {
  value = module.orchestration.state_machine_arn
}

output "tidb_secret_arn" {
  description = "Put the TiDB credentials JSON into this secret (see docs/08_deployment_guide.md)."
  value       = module.security.tidb_secret_arn
}

output "hmac_secret_arn" {
  value = module.security.hmac_secret_arn
}

output "alert_topic_arn" {
  value = module.monitoring.sns_topic_arn
}

output "trigger_dlq_url" {
  value = module.monitoring.dlq_url
}

output "vpc_id" {
  value = module.network.vpc_id
}
