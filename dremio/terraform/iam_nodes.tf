# Instance role of the Dremio node: SSM (Session Manager, Run Command, port
# forwarding) plus read access to the S3 sources it is allowed to query.
# Permissions follow the Dremio S3 source documentation (EC2 Metadata auth):
# s3:GetBucketLocation and s3:ListAllMyBuckets on *, s3:ListBucket on the bucket,
# s3:GetObject on its objects. No Glue, KMS or Secrets Manager access: none is
# required by the PoC.

locals {
  read_bucket_names = distinct(concat(
    var.create_lab_bucket ? [local.lab_bucket_name] : [],
    var.s3_read_bucket_names,
  ))

  s3_statements = concat(
    [for st in [
      {
        Sid      = "DremioListBuckets"
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation", "s3:ListAllMyBuckets"]
        Resource = ["*"]
      },
      {
        Sid      = "DremioListSourceBuckets"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [for b in local.read_bucket_names : "arn:aws:s3:::${b}"]
      },
      {
        Sid      = "DremioReadSourceObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = [for b in local.read_bucket_names : "arn:aws:s3:::${b}/*"]
      },
    ] : st if length(local.read_bucket_names) > 0],
    [for st in [
      {
        Sid      = "DremioWriteLabBucket"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
        Resource = ["arn:aws:s3:::${local.lab_bucket_name}/*"]
      },
    ] : st if var.create_lab_bucket && var.lab_bucket_allow_write],
  )
}

resource "aws_iam_role" "node" {
  name        = "${local.name}-node"
  description = "EC2 role for the Dremio lab node (SSM managed instance, S3 source read)"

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

resource "aws_iam_role_policy" "node_s3" {
  count = length(local.s3_statements) > 0 ? 1 : 0

  name = "s3-sources"
  role = aws_iam_role.node.id

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = local.s3_statements
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "${local.name}-node"
  role = aws_iam_role.node.name
}
