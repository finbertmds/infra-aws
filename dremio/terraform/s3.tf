# Optional lab bucket used as a Dremio S3 source (the PoC read files from S3).
# Private, owner-enforced, SSE-S3 encrypted, TLS-only. No versioning or lifecycle
# rules: it holds sample files for a lab, not business data.

locals {
  lab_bucket_name = "${local.name}-src-${var.account_id}-${var.region}"
}

resource "aws_s3_bucket" "lab" {
  count = var.create_lab_bucket ? 1 : 0

  bucket        = local.lab_bucket_name
  force_destroy = var.lab_bucket_force_destroy

  tags = {
    Name = local.lab_bucket_name
  }
}

resource "aws_s3_bucket_public_access_block" "lab" {
  count = var.create_lab_bucket ? 1 : 0

  bucket                  = aws_s3_bucket.lab[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "lab" {
  count = var.create_lab_bucket ? 1 : 0

  bucket = aws_s3_bucket.lab[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "lab" {
  count = var.create_lab_bucket ? 1 : 0

  bucket = aws_s3_bucket.lab[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "lab" {
  count = var.create_lab_bucket ? 1 : 0

  bucket = aws_s3_bucket.lab[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.lab[0].arn, "${aws_s3_bucket.lab[0].arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.lab]
}
