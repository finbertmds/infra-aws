###############################################################################
# Least-privilege roles: Glue jobs, Step Functions, EventBridge rules, Scheduler.
# ARNs are built from names/prefixes so this module has no dependency on the resources
# it grants access to (no cycles).
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  region       = data.aws_region.current.region
  partition    = data.aws_partition.current.partition
  arn_glue     = "arn:${local.partition}:glue:${local.region}:${local.account_id}"
  job_arns     = "${local.arn_glue}:job/${var.name_prefix}-*"
  sm_arn       = "arn:${local.partition}:states:${local.region}:${local.account_id}:stateMachine:${var.name_prefix}-ingest"
  secret_arns  = compact(var.secret_arns)
  raw_prefixes = [for d in var.dataset_prefixes : "${var.data_bucket_arn}/${d}*"]
}

data "aws_iam_policy_document" "assume" {
  for_each = {
    glue      = "glue.amazonaws.com"
    states    = "states.amazonaws.com"
    events    = "events.amazonaws.com"
    scheduler = "scheduler.amazonaws.com"
  }
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = [each.value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# ============================================================================= Glue

resource "aws_iam_role" "glue" {
  name               = "${var.name_prefix}-glue-job"
  assume_role_policy = data.aws_iam_policy_document.assume["glue"].json
  tags               = var.tags
}

data "aws_iam_policy_document" "glue" {
  statement {
    sid       = "ReadRawInputsOfConfiguredDatasets"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = local.raw_prefixes
  }

  statement {
    sid       = "ListDataBucket"
    actions   = ["s3:ListBucket", "s3:ListBucketVersions"]
    resources = [var.data_bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = concat([for d in var.dataset_prefixes : "${d}*"], ["temp/*"])
    }
  }

  statement {
    sid     = "WriteResultsAndArchive"
    actions = ["s3:PutObject"]
    resources = [
      "${var.data_bucket_arn}/processed/*",
      "${var.data_bucket_arn}/error/*",
      "${var.data_bucket_arn}/archive/*",
    ]
  }

  statement {
    sid       = "TempWorkspace"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.data_bucket_arn}/temp/*"]
  }

  statement {
    sid     = "ReadArtifacts"
    actions = ["s3:GetObject"]
    resources = [
      "${var.etl_bucket_arn}/scripts/*",
      "${var.etl_bucket_arn}/libraries/*",
      "${var.etl_bucket_arn}/config/*",
      "${var.etl_bucket_arn}/certs/*",
    ]
  }

  statement {
    sid       = "Kms"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  statement {
    sid       = "Secrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = local.secret_arns
  }

  statement {
    sid     = "Logs"
    actions = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:AssociateKmsKey"]
    resources = [
      "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws-glue/*",
      "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws-glue/*:*",
    ]
  }

  statement {
    sid       = "GlueMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["Glue"]
    }
  }

  statement {
    sid     = "GlueConnection"
    actions = ["glue:GetConnection", "glue:GetConnections"]
    resources = [
      "${local.arn_glue}:catalog",
      "${local.arn_glue}:connection/${var.name_prefix}-*",
    ]
  }

  statement {
    sid = "VpcEniDescribe"
    actions = [
      "ec2:DescribeVpcEndpoints", "ec2:DescribeRouteTables", "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSecurityGroups", "ec2:DescribeSubnets", "ec2:DescribeVpcAttribute", "ec2:DescribeVpcs",
    ]
    resources = ["*"] # Describe* actions do not support resource-level permissions
  }

  statement {
    sid       = "VpcEniManage"
    actions   = ["ec2:CreateNetworkInterface", "ec2:DeleteNetworkInterface"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:Vpc"
      values   = ["arn:${local.partition}:ec2:${local.region}:${local.account_id}:vpc/${var.vpc_id}"]
    }
  }

  statement {
    sid       = "VpcEniManageUnconditioned"
    actions   = ["ec2:CreateNetworkInterface"]
    resources = ["arn:${local.partition}:ec2:${local.region}:${local.account_id}:network-interface/*"]
  }

  statement {
    sid       = "VpcEniTags"
    actions   = ["ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["arn:${local.partition}:ec2:${local.region}:${local.account_id}:network-interface/*"]
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "aws:TagKeys"
      values   = ["aws-glue-service-resource"]
    }
  }
}

resource "aws_iam_role_policy" "glue" {
  name   = "glue-job"
  role   = aws_iam_role.glue.id
  policy = data.aws_iam_policy_document.glue.json
}

# ============================================================================= Step Functions

resource "aws_iam_role" "states" {
  name               = "${var.name_prefix}-sfn-ingest"
  assume_role_policy = data.aws_iam_policy_document.assume["states"].json
  tags               = var.tags
}

data "aws_iam_policy_document" "states" {
  statement {
    sid       = "RunGlueJobsSync"
    actions   = ["glue:StartJobRun", "glue:GetJobRun", "glue:GetJobRuns", "glue:BatchStopJobRun"]
    resources = [local.job_arns]
  }
  statement {
    sid       = "Notify"
    actions   = ["sns:Publish"]
    resources = [var.sns_topic_arn]
  }
  statement {
    sid       = "EncryptedTopic"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
  statement {
    sid = "VendedLogsDelivery"
    actions = [
      "logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries", "logs:PutResourcePolicy", "logs:DescribeResourcePolicies", "logs:DescribeLogGroups",
    ]
    resources = ["*"] # log delivery APIs do not support resource-level permissions
  }
}

resource "aws_iam_role_policy" "states" {
  name   = "sfn-ingest"
  role   = aws_iam_role.states.id
  policy = data.aws_iam_policy_document.states.json
}

# ============================================================================= EventBridge rules

resource "aws_iam_role" "events" {
  name               = "${var.name_prefix}-events-to-sfn"
  assume_role_policy = data.aws_iam_policy_document.assume["events"].json
  tags               = var.tags
}

data "aws_iam_policy_document" "start_workflow" {
  statement {
    actions   = ["states:StartExecution"]
    resources = [local.sm_arn]
  }
}

resource "aws_iam_role_policy" "events" {
  name   = "start-ingest"
  role   = aws_iam_role.events.id
  policy = data.aws_iam_policy_document.start_workflow.json
}

# ============================================================================= Scheduler

resource "aws_iam_role" "scheduler" {
  name               = "${var.name_prefix}-scheduler-to-sfn"
  assume_role_policy = data.aws_iam_policy_document.assume["scheduler"].json
  tags               = var.tags
}

data "aws_iam_policy_document" "scheduler" {
  source_policy_documents = [data.aws_iam_policy_document.start_workflow.json]
  statement {
    sid       = "DeadLetter"
    actions   = ["sqs:SendMessage"]
    resources = [var.dlq_arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "start-ingest"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}
