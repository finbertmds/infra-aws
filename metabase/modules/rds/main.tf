locals {
  identifier   = "${var.name_prefix}-rds"
  major        = split(".", var.engine_version)[0]
  is_prod      = var.environment == "prod"
  final_snap   = "${local.identifier}-final"
  pg_family    = "postgres${local.major}"
  pi_retention = 7
  log_exports  = ["postgresql", "upgrade"]
}

resource "aws_db_subnet_group" "this" {
  name        = "${var.name_prefix}-db-subnets"
  description = "Isolated subnets for ${local.identifier}"
  subnet_ids  = var.subnet_ids

  tags = { Name = "${var.name_prefix}-db-subnets" }
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${var.name_prefix}-${local.pg_family}-"
  family      = local.pg_family
  description = "Metabase application database parameters"

  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "2000"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# The password exists only during apply. It is written to RDS and to Secrets Manager
# through write-only arguments, so neither state nor saved plans contain it.
# Bump password_version to rotate; then force a new ECS deployment.
ephemeral "random_password" "db" {
  length           = 40
  special          = true
  override_special = "!#$%^&*()-_=+[]{}<>:?"
}

# RDS would otherwise create these log groups itself, with no retention and no KMS key.
resource "aws_cloudwatch_log_group" "rds" {
  for_each = toset(local.log_exports)

  name              = "/aws/rds/instance/${local.identifier}/${each.value}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
}

data "aws_iam_policy_document" "monitoring_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  count = var.monitoring_interval > 0 ? 1 : 0

  name               = "${var.name_prefix}-rds-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume.json
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  count = var.monitoring_interval > 0 ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

data "aws_partition" "current" {}

resource "aws_db_instance" "this" {
  #checkov:skip=CKV_AWS_226:Minor upgrades are planned changes (rds_engine_version), not automatic, so Metabase is tested on each version first.
  identifier     = local.identifier
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name             = var.db_name
  username            = var.db_username
  password_wo         = ephemeral.random_password.db.result
  password_wo_version = var.password_version

  storage_type          = "gp3"
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_encrypted     = true
  kms_key_id            = var.kms_key_arn

  multi_az               = var.multi_az
  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [var.db_security_group_id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.this.name

  backup_retention_period  = var.backup_retention_days
  backup_window            = var.backup_window
  maintenance_window       = var.maintenance_window
  copy_tags_to_snapshot    = true
  delete_automated_backups = !local.is_prod

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : local.final_snap

  auto_minor_version_upgrade  = false
  allow_major_version_upgrade = false
  apply_immediately           = false

  performance_insights_enabled          = var.performance_insights
  performance_insights_kms_key_id       = var.performance_insights ? var.kms_key_arn : null
  performance_insights_retention_period = var.performance_insights ? local.pi_retention : null

  enabled_cloudwatch_logs_exports     = local.log_exports
  iam_database_authentication_enabled = true
  monitoring_interval                 = var.monitoring_interval
  monitoring_role_arn                 = var.monitoring_interval > 0 ? aws_iam_role.monitoring[0].arn : null

  tags = { Name = local.identifier }

  depends_on = [aws_cloudwatch_log_group.rds, aws_iam_role_policy_attachment.monitoring]

  lifecycle {
    precondition {
      condition     = !local.is_prod || var.multi_az
      error_message = "prod: RDS must be Multi-AZ."
    }
    precondition {
      condition     = !local.is_prod || var.deletion_protection
      error_message = "prod: RDS deletion protection must be enabled."
    }
    precondition {
      condition     = !local.is_prod || !var.skip_final_snapshot
      error_message = "prod: a final snapshot is required before deletion."
    }
    precondition {
      condition     = !local.is_prod || var.backup_retention_days >= 7
      error_message = "prod: automated backups must be kept for at least 7 days."
    }
  }
}

resource "aws_secretsmanager_secret_version" "database" {
  secret_id = var.db_secret_id
  secret_string_wo = jsonencode({
    username = var.db_username
    password = ephemeral.random_password.db.result
  })
  secret_string_wo_version = var.password_version
}
