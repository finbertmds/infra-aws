output "job_names" {
  description = "dataset -> Glue job name"
  value       = { for k, j in aws_glue_job.this : k => j.name }
}

output "connection_names" {
  value = local.connection_names
}

output "security_configuration" {
  value = aws_glue_security_configuration.this.name
}

output "tidb_tls_arguments" {
  description = "Dataset => value of the --TIDB_TLS job argument (null: not set, the job uses TLS)."
  value       = { for k, j in aws_glue_job.this : k => lookup(j.non_overridable_arguments, "--TIDB_TLS", null) }
}
