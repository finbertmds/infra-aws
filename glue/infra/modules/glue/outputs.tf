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
