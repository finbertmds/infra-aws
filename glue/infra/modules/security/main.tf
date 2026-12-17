###############################################################################
# KMS key + Secrets Manager secret *containers* (values are set out of band).
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  partition  = data.aws_partition.current.partition
}

data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid = "CloudWatchLogsEncryption"
    actions = [
      "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*",
    ]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:*"]
    }
  }

  # EventBridge and CloudWatch alarms publish to the encrypted SNS topic.
  statement {
    sid       = "SnsPublishersOfEncryptedTopic"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_kms_key" "this" {
  description             = "${var.name_prefix} data integration (S3, secrets, logs, SNS)"
  enable_key_rotation     = true
  deletion_window_in_days = var.kms_deletion_window_days
  policy                  = data.aws_iam_policy_document.kms.json
  tags                    = var.tags
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.name_prefix}-dataint"
  target_key_id = aws_kms_key.this.key_id
}

# JSON: {"host": "...", "port": 4000, "username": "...", "password": "...", "dbname": "..."}
# The value is put with the AWS CLI / console by the DB administrator, never by Terraform.
resource "aws_secretsmanager_secret" "tidb" {
  name                    = "${var.name_prefix}/tidb/etl-loader"
  description             = "TiDB credentials of the ETL loader account"
  kms_key_id              = aws_kms_key.this.arn
  recovery_window_in_days = var.secret_recovery_window_days
  tags                    = var.tags
}

# JSON: {"hmac_key": "<random 32+ bytes, base64>"} — used to hash PII (e-mail, phone).
resource "aws_secretsmanager_secret" "hmac" {
  count                   = var.create_hmac_secret ? 1 : 0
  name                    = "${var.name_prefix}/etl/pii-hmac-key"
  description             = "HMAC key for PII pseudonymisation"
  kms_key_id              = aws_kms_key.this.arn
  recovery_window_in_days = var.secret_recovery_window_days
  tags                    = var.tags
}
