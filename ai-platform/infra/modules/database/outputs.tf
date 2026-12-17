output "address" {
  value = aws_db_instance.this.address
}

output "port" {
  value = aws_db_instance.this.port
}

output "db_name" {
  value = aws_db_instance.this.db_name
}

output "instance_id" {
  value = aws_db_instance.this.identifier
}

output "master_secret_arn" {
  description = "RDS-managed master secret (JSON with username/password)."
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "app_secret_arn" {
  description = "Runtime role secret (JSON with username/password)."
  value       = aws_secretsmanager_secret.app.arn
}

output "app_db_user" {
  value = var.app_db_user
}

output "security_group_id" {
  value = aws_security_group.db.id
}
