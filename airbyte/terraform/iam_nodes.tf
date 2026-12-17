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
