# Instance role of the Airflow node (used by the host and, through IMDSv2 hop
# limit 2, by the Airflow containers via the aws_default connection).
# - SSM managed instance.
# - DAG bucket: read (the node syncs DAGs from S3).
# - Logs bucket: read/write (remote logging).
# - Validation buckets: read-only (sample DAG checks the Airbyte destination).
# - Own secrets path in SSM: read/write (generated Fernet key, passwords).
# - Airbyte credentials path: read-only, to build the airbyte_default connection
#   (through an assumed role when Airbyte lives in another account).

locals {
  dags_bucket_arn   = aws_s3_bucket.lab["dags"].arn
  logs_bucket_arn   = aws_s3_bucket.lab["logs"].arn
  validation_arns   = [for b in var.validation_s3_bucket_names : "arn:aws:s3:::${b}"]
  ssm_parameter_arn = "arn:aws:ssm:${var.region}:${var.account_id}:parameter"
  secrets_arn       = "${local.ssm_parameter_arn}${local.secrets_parameter_prefix}/*"
  airbyte_credentials_arns = var.airbyte_credentials_parameter_prefix == null || var.airbyte_credentials_role_arn != null ? [] : [
    "${local.ssm_parameter_arn}${var.airbyte_credentials_parameter_prefix}/client-id",
    "${local.ssm_parameter_arn}${var.airbyte_credentials_parameter_prefix}/client-secret",
  ]

  node_statements = concat(
    [
      {
        Sid      = "DagBucketRead"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [local.dags_bucket_arn, local.logs_bucket_arn]
      },
      {
        Sid      = "DagObjectsRead"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${local.dags_bucket_arn}/*"]
      },
      {
        Sid      = "LogObjectsReadWrite"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${local.logs_bucket_arn}/*"]
      },
      {
        Sid      = "OwnSecretsParameters"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:PutParameter"]
        Resource = [local.secrets_arn]
      },
    ],
    [for st in [
      {
        Sid      = "ValidationBucketsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = local.validation_arns
      },
      {
        Sid      = "ValidationObjectsRead"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = [for arn in local.validation_arns : "${arn}/*"]
      },
    ] : st if length(local.validation_arns) > 0],
    [for st in [
      {
        Sid      = "ReadAirbyteClientCredentials"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = local.airbyte_credentials_arns
      },
    ] : st if length(local.airbyte_credentials_arns) > 0],
    [for st in [
      {
        Sid      = "AssumeAirbyteCredentialsReader"
        Effect   = "Allow"
        Action   = ["sts:AssumeRole"]
        Resource = [var.airbyte_credentials_role_arn]
      },
    ] : st if var.airbyte_credentials_role_arn != null],
  )
}

resource "aws_iam_role" "node" {
  name        = "${local.name}-node"
  description = "EC2 role for the Airflow lab node (SSM, DAG/log buckets, secrets parameters)"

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
  name = "airflow-lab-node"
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
