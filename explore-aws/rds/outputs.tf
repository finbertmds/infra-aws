output "db_endpoint" {
  description = "Private endpoint and port of the PostgreSQL instance."
  value       = aws_db_instance.main.endpoint
}

output "db_identifier" {
  description = "Identifier for checking the instance through the RDS API."
  value       = aws_db_instance.main.identifier
}
