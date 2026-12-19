output "database_secret_arn" {
  description = "ARN of /{project}/{env}/database."
  value       = aws_secretsmanager_secret.database.arn
}

output "database_secret_id" {
  description = "ID of /{project}/{env}/database."
  value       = aws_secretsmanager_secret.database.id
}

output "encryption_key_secret_arn" {
  description = "ARN of /{project}/{env}/encryption-key."
  value       = aws_secretsmanager_secret.encryption_key.arn
}
