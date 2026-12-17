###############################################################################
# S3 buckets
#   <prefix>-data : raw/ processed/ error/ archive/ temp/   (EventBridge enabled)
#   <prefix>-etl  : scripts/ libraries/ config/ sql/ certs/
###############################################################################

locals {
  suffix      = var.bucket_name_suffix == "" ? "" : "-${var.bucket_name_suffix}"
  data_bucket = "${var.name_prefix}-data${local.suffix}"
  etl_bucket  = "${var.name_prefix}-etl${local.suffix}"
  buckets = {
    data = local.data_bucket
    etl  = local.etl_bucket
  }
}

resource "aws_s3_bucket" "this" {
  for_each      = local.buckets
  bucket        = each.value
  force_destroy = var.force_destroy
  tags          = merge(var.tags, { Name = each.value, Purpose = each.key })
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs disabled
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each                = aws_s3_bucket.this
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  versioning_configuration {
    status = "Enabled" # the jobs read pinned object versions; duplicate detection uses version ids
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true # cuts KMS request cost
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket = aws_s3_bucket.this["data"].id

  rule {
    id     = "raw"
    status = "Enabled"
    filter {
      prefix = "raw/"
    }
    transition {
      days          = var.raw_transition_ia_days
      storage_class = "STANDARD_IA"
    }
    expiration {
      days = var.raw_expiration_days
    }
  }

  rule {
    id     = "processed"
    status = "Enabled"
    filter {
      prefix = "processed/"
    }
    expiration {
      days = var.processed_expiration_days
    }
  }

  rule {
    id     = "error"
    status = "Enabled"
    filter {
      prefix = "error/"
    }
    expiration {
      days = var.error_expiration_days
    }
  }

  rule {
    id     = "archive"
    status = "Enabled"
    filter {
      prefix = "archive/"
    }
    transition {
      days          = var.archive_transition_glacier_ir_days
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = var.archive_expiration_days
    }
  }

  rule {
    id     = "temp"
    status = "Enabled"
    filter {
      prefix = "temp/"
    }
    expiration {
      days = var.temp_expiration_days
    }
  }

  rule {
    id     = "noncurrent-and-multipart"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_expiration_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

resource "aws_s3_bucket_lifecycle_configuration" "etl" {
  bucket = aws_s3_bucket.this["etl"].id

  rule {
    id     = "noncurrent-and-multipart"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

# S3 -> EventBridge (rules filter on raw/<dataset>/ prefixes).
resource "aws_s3_bucket_notification" "data" {
  bucket      = aws_s3_bucket.this["data"].id
  eventbridge = true
}

data "aws_iam_policy_document" "tls_only" {
  for_each = aws_s3_bucket.this

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      each.value.arn,
      "${each.value.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  dynamic "statement" {
    # Optional: external systems may write only under raw/ (cross-account senders).
    for_each = each.key == "data" && length(var.uploader_principal_arns) > 0 ? [1] : []
    content {
      sid       = "AllowExternalUploadsToRaw"
      effect    = "Allow"
      actions   = ["s3:PutObject"]
      resources = ["${each.value.arn}/raw/*"]
      principals {
        type        = "AWS"
        identifiers = var.uploader_principal_arns
      }
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  for_each   = aws_s3_bucket.this
  bucket     = each.value.id
  policy     = data.aws_iam_policy_document.tls_only[each.key].json
  depends_on = [aws_s3_bucket_public_access_block.this]
}
