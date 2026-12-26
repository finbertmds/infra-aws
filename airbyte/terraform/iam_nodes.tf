# Instance role of the Airbyte node.
# - SSM managed instance (Session Manager, Run Command, port forwarding).
# - S3 read/write on the lab buckets: Airbyte platform storage (instanceProfile
#   auth) and the S3 destination connector use the instance profile, so no
#   static access key exists anywhere (design: "アクセスキーは不使用").
# - S3 read-only on extra source buckets.
# - SSM SecureString write/read on its own credentials path: the bootstrap stores
#   the credentials printed by `abctl local credentials` there.

locals {
  rw_bucket_arns     = [for b in aws_s3_bucket.lab : b.arn]
  source_bucket_arns = [for b in var.s3_source_bucket_names : "arn:aws:s3:::${b}"]
  credentials_arn    = "arn:aws:ssm:${var.region}:${var.account_id}:parameter${local.credentials_parameter_prefix}/*"

  node_statements = concat(
    [
      {
        Sid      = "LabBucketsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
        Resource = local.rw_bucket_arns
      },
      {
        Sid      = "LabBucketsObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
        Resource = [for arn in local.rw_bucket_arns : "${arn}/*"]
      },
      {
        Sid      = "OwnCredentialsParameters"
        Effect   = "Allow"
        Action   = ["ssm:PutParameter", "ssm:GetParameter", "ssm:AddTagsToResource"]
        Resource = local.credentials_arn
      },
    ],
    [for st in [
      {
        Sid      = "SourceBucketsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = local.source_bucket_arns
      },
      {
        Sid      = "SourceBucketsRead"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = [for arn in local.source_bucket_arns : "${arn}/*"]
      },
    ] : st if length(var.s3_source_bucket_names) > 0],
  )
}

resource "aws_iam_role" "node" {
  name        = "${local.name}-node"
  description = "EC2 role for the Airbyte lab node (SSM managed instance, S3 storage/destination, credentials parameters)"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "Ec2AssumeRole"
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
        Action    = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "node_ssm_core" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "node" {
  name = "airbyte-lab-node"
  role = aws_iam_role.node.id

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = local.node_statements
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "${local.name}-node"
  role = aws_iam_role.node.name
}

# --- Cross-account access to the API credentials (off by default) -----------------
# Airflow in another account assumes this role to read client-id/client-secret.
# (Sharing SecureString parameters through RAM would need the advanced tier and a
# customer managed KMS key.) The admin email/password are never readable here.

resource "aws_iam_role" "credentials_reader" {
  count = length(var.credentials_reader_role_arns) > 0 ? 1 : 0

  name        = "${local.name}-credentials-reader"
  description = "Read the Airbyte API client-id/client-secret from another account"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ListedRolesOnly"
        Effect    = "Allow"
        Principal = { AWS = distinct([for arn in var.credentials_reader_role_arns : "arn:aws:iam::${split(":", arn)[4]}:root"]) }
        Action    = "sts:AssumeRole"
        Condition = { ArnEquals = { "aws:PrincipalArn" = var.credentials_reader_role_arns } }
      }
    ]
  })
}

resource "aws_iam_role_policy" "credentials_reader" {
  count = length(var.credentials_reader_role_arns) > 0 ? 1 : 0

  name = "read-airbyte-client-credentials"
  role = aws_iam_role.credentials_reader[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadClientCredentials"
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [
          for key in ["client-id", "client-secret"] :
          "arn:aws:ssm:${var.region}:${var.account_id}:parameter${local.credentials_parameter_prefix}/${key}"
        ]
      }
    ]
  })
}
