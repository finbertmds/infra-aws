output "kms_key_arn" {
  value = aws_kms_key.this.arn
}

output "tidb_secret_arn" {
  value = aws_secretsmanager_secret.tidb.arn
}

output "hmac_secret_arn" {
  value = try(aws_secretsmanager_secret.hmac[0].arn, "")
}
