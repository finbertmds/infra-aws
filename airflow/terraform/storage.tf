# S3 buckets of the Airflow lab, mirroring the DEV environment (レポート.xlsx
# "4. Airflow" C15-C16) and the detail design (詳細設計書 6.5):
#   - dags: DAG source of truth (versioning on, no lifecycle). The node syncs
#           s3://<bucket>/dags/ to /airflow-data/dags every minute; Terraform
#           uploads the sample DAGs of ../dags.
#   - logs: remote task logs (versioning on, 90 days -> GLACIER, 365 days -> delete)
# Both are private, owner-enforced, SSE-S3 encrypted and TLS-only.

locals {
  bucket_suffix = "${var.account_id}-${var.region}"

  buckets = {
    dags = "${local.name}-dags-${local.bucket_suffix}"
    logs = "${local.name}-logs-${local.bucket_suffix}"
  }

  dag_files = fileset("${path.module}/../dags", "**/*.py")
}

resource "aws_s3_bucket" "lab" {
  for_each = local.buckets

  bucket        = each.value
  force_destroy = var.bucket_force_destroy

  tags = {
    Name    = each.value
    Purpose = each.key
  }

  lifecycle {
    precondition {
      condition     = length(each.value) <= 63
      error_message = "Bucket name ${each.value} is longer than 63 characters; shorten var.name."
    }
  }
}

resource "aws_s3_bucket_versioning" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  versioning_configuration {
    status = "Enabled"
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

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.lab["logs"].id

  rule {
    id     = "logs-to-glacier-then-expire"
    status = "Enabled"

    filter {}

    transition {
      days          = 90
      storage_class = "GLACIER"
    }

    expiration {
      days = 365
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  depends_on = [aws_s3_bucket_versioning.lab]
}

resource "aws_s3_bucket_lifecycle_configuration" "dags" {
  bucket = aws_s3_bucket.lab["dags"].id

  # Keep old DAG versions for 30 days (rollback), then expire them.
  rule {
    id     = "expire-old-dag-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  depends_on = [aws_s3_bucket_versioning.lab]
}

resource "aws_s3_bucket_policy" "lab" {
  for_each = local.buckets

  bucket = aws_s3_bucket.lab[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.lab[each.key].arn, "${aws_s3_bucket.lab[each.key].arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.lab]
}

# Sample DAGs (../dags) deployed to the DAG bucket. Your own DAGs can be copied
# with `aws s3 cp`; keep them out of ../dags unless Terraform should own them.
resource "aws_s3_object" "dag" {
  for_each = local.dag_files

  bucket       = aws_s3_bucket.lab["dags"].id
  key          = "dags/${each.value}"
  source       = "${path.module}/../dags/${each.value}"
  etag         = filemd5("${path.module}/../dags/${each.value}")
  content_type = "text/x-python"
}

resource "aws_s3_object" "airflowignore" {
  bucket       = aws_s3_bucket.lab["dags"].id
  key          = "dags/.airflowignore"
  source       = "${path.module}/../dags/.airflowignore"
  etag         = filemd5("${path.module}/../dags/.airflowignore")
  content_type = "text/plain"
}
