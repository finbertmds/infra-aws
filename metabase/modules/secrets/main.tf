locals {
  path_prefix = "/${var.project_name}/${var.environment}"
}

# Values are written by write-only arguments, so they never reach Terraform state or plan files.
# The database secret value is written by the rds module together with the RDS password.
resource "aws_secretsmanager_secret" "database" {
  name                    = "${local.path_prefix}/database"
  description             = "Metabase application database login for ${var.environment}. JSON keys: username, password."
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = var.recovery_window_days

  tags = { Name = "${local.path_prefix}/database" }
}

resource "aws_secretsmanager_secret" "encryption_key" {
  name                    = "${local.path_prefix}/encryption-key"
  description             = "MB_ENCRYPTION_SECRET_KEY for ${var.environment}. Shared by all replicas. Do not rotate without the Metabase rotate-encryption-key procedure."
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = var.recovery_window_days

  tags = { Name = "${local.path_prefix}/encryption-key" }
}

ephemeral "random_password" "encryption_key" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret_version" "encryption_key" {
  secret_id                = aws_secretsmanager_secret.encryption_key.id
  secret_string_wo         = ephemeral.random_password.encryption_key.result
  secret_string_wo_version = var.encryption_key_version
}
