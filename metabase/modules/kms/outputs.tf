output "key_arn" {
  description = "KMS key ARN."
  value       = aws_kms_key.this.arn
}

output "alias_name" {
  description = "KMS alias."
  value       = aws_kms_alias.this.name
}
