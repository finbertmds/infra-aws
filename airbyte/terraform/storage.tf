# S3 buckets of the Airbyte lab, mirroring the DEV environment (レポート.xlsx
# "3. Airbyte" C18-C19) and the detail design lifecycle rules (詳細設計書 7.5):
#   - state/logs: Airbyte logs, state and workload output (global.storage, instanceProfile auth)
#                 90 days -> STANDARD_IA, 365 days -> delete
#   - destination: target of the S3 destination connector (TiDB -> CSV/S3 flow)
#                 30 days -> STANDARD_IA
# Both are private, owner-enforced, SSE-S3 encrypted and TLS-only.

locals {
  bucket_suffix = "${var.account_id}-${var.region}"

  # Account root + aws:PrincipalArn condition: only the listed roles match, and the
  # policy stays valid even if a role does not exist yet.
  destination_reader_accounts = distinct([for arn in var.destination_reader_role_arns : "arn:aws:iam::${split(":", arn)[4]}:root"])

  buckets = {
    state_logs = {
      name = "${local.name}-state-logs-${local.bucket_suffix}"
      rules = [
        { id = "logs-to-ia-then-expire", transition_days = 90, expire_days = 365 },
      ]
    }
    destination = {
      name = "${local.name}-destination-${local.bucket_suffix}"
      rules = [
        { id = "destination-to-ia", transition_days = 30, expire_days = null },
      ]
    }
  }
}

resource "aws_s3_bucket" "lab" {
  for_each = local.buckets

  bucket        = each.value.name
  force_destroy = var.bucket_force_destroy

  tags = {
    Name    = each.value.name
    Purpose = each.key
  }

  lifecycle {
    precondition {
      condition     = length(each.value.name) <= 63
      error_message = "Bucket name ${each.value.name} is longer than 63 characters; shorten var.name."
    }
  }
}

resource "aws_s3_bucket_public_access_block" "lab" {
  for_each = local.buckets

  bucket                  = aws_s3_bucket.lab[each.key].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  dynamic "rule" {
    for_each = each.value.rules

    content {
      id     = rule.value.id
      status = "Enabled"

      filter {}

      transition {
        days          = rule.value.transition_days
        storage_class = "STANDARD_IA"
      }

      dynamic "expiration" {
        for_each = rule.value.expire_days == null ? [] : [rule.value.expire_days]

        content {
          days = expiration.value
        }
      }

      abort_incomplete_multipart_upload {
        days_after_initiation = 7
      }
    }
  }
}

resource "aws_s3_bucket_policy" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.lab[each.key].arn, "${aws_s3_bucket.lab[each.key].arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }],
      # Cross-account readers (Airflow validation, Dremio): destination bucket only.
      [for st in [
        {
          Sid       = "CrossAccountList"
          Effect    = "Allow"
          Principal = { AWS = local.destination_reader_accounts }
          Action    = ["s3:ListBucket", "s3:GetBucketLocation"]
          Resource  = [aws_s3_bucket.lab[each.key].arn]
          Condition = { ArnEquals = { "aws:PrincipalArn" = var.destination_reader_role_arns } }
        },
        {
          Sid       = "CrossAccountRead"
          Effect    = "Allow"
          Principal = { AWS = local.destination_reader_accounts }
          Action    = ["s3:GetObject"]
          Resource  = ["${aws_s3_bucket.lab[each.key].arn}/*"]
          Condition = { ArnEquals = { "aws:PrincipalArn" = var.destination_reader_role_arns } }
        },
      ] : st if each.key == "destination" && length(var.destination_reader_role_arns) > 0],
    )
  })

  depends_on = [aws_s3_bucket_public_access_block.lab]
}
