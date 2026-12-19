# One-time setup per AWS account: Terraform state bucket, GitHub OIDC provider,
# and the deployment roles for the environments that live in this account.
# Single account: environments = ["dev", "prod"]. Separate accounts: run once per
# account with environments = ["dev"] or ["prod"].

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  partition    = data.aws_partition.current.partition
  region       = data.aws_region.current.region
  bucket_name  = "${var.project_name}-tfstate-${local.account_id}-${local.region}"
  all_envs     = ["dev", "prod"]
  oidc_url     = "token.actions.githubusercontent.com"
  oidc_arn     = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:${local.partition}:iam::${local.account_id}:oidc-provider/${local.oidc_url}"
  state_prefix = var.project_name
}

# -----------------------------------------------------------------------------
# State bucket
# -----------------------------------------------------------------------------

resource "aws_kms_key" "state" {
  description             = "${var.project_name} Terraform state encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.project_name}-tfstate"
  target_key_id = aws_kms_key.state.key_id
}

resource "aws_s3_bucket" "state" {
  bucket = local.bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days           = 90
      newer_noncurrent_versions = 20
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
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
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

# -----------------------------------------------------------------------------
# GitHub OIDC
# -----------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://${local.oidc_url}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "deploy_trust" {
  for_each = toset(var.environments)

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only jobs bound to the matching GitHub environment can assume the role.
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:sub"
      values   = ["repo:${var.github_repository}:environment:${each.value}"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  for_each = toset(var.environments)

  name                 = "${var.project_name}-${each.value}-deploy"
  description          = "GitHub Actions deployment role for ${var.project_name} ${each.value}"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust[each.value].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "deploy" {
  #checkov:skip=CKV_AWS_107:Terraform deployer for the whole stack. Scope is limited by explicit denies on the other environment and on destructive prod actions; see docs/security.md.
  #checkov:skip=CKV_AWS_108:Terraform deployer must read the resources it manages; the other environment is explicitly denied.
  #checkov:skip=CKV_AWS_109:Deployer manages KMS keys, ECR and secret policies of its own stack; IAM is limited to {project}-{env}-* roles.
  #checkov:skip=CKV_AWS_111:Deployer creates and changes the stack; constrained by name/tag denies and the prod deletion denies.
  #checkov:skip=CKV_AWS_356:Many created resources have no ARN before creation; isolation relies on explicit deny statements.
  for_each = toset(var.environments)

  # --- Terraform state: own key only ---------------------------------------
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${local.state_prefix}/${each.value}/*"]
    }
  }

  statement {
    sid       = "StateReadWrite"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_prefix}/${each.value}/*"]
  }

  statement {
    sid       = "StateKms"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.state.arn]
  }

  # --- Infrastructure --------------------------------------------------------
  statement {
    sid = "ManageMetabaseInfrastructure"
    actions = [
      "acm:*",
      "application-autoscaling:*",
      "budgets:*",
      "cloudwatch:*",
      "ec2:*",
      "ecr:*",
      "ecs:*",
      "elasticloadbalancing:*",
      "kms:*",
      "logs:*",
      "rds:*",
      "route53:ChangeResourceRecordSets",
      "route53:GetChange",
      "route53:GetHostedZone",
      "route53:ListHostedZones",
      "route53:ListHostedZonesByName",
      "route53:ListResourceRecordSets",
      "route53:ListTagsForResource",
      "secretsmanager:*",
      "sns:*",
      "wafv2:*",
      "iam:CreateServiceLinkedRole",
      "iam:GetRole",
      "iam:ListRoles",
      "iam:ListOpenIDConnectProviders",
      "sts:GetCallerIdentity",
    ]
    resources = ["*"]
  }

  statement {
    sid = "ManageOwnIamRoles"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = ["arn:${local.partition}:iam::${local.account_id}:role/${var.project_name}-${each.value}-*"]
  }

  statement {
    sid       = "PassOwnRolesToEcs"
    actions   = ["iam:PassRole"]
    resources = ["arn:${local.partition}:iam::${local.account_id}:role/${var.project_name}-${each.value}-*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid     = "ManageOwnLogBucket"
    actions = ["s3:*"]
    resources = [
      "arn:${local.partition}:s3:::${var.project_name}-${each.value}-logs-*",
      "arn:${local.partition}:s3:::${var.project_name}-${each.value}-logs-*/*",
    ]
  }

  # --- Isolation from the other environment ---------------------------------
  dynamic "statement" {
    for_each = [for e in local.all_envs : e if e != each.value]

    content {
      sid    = "DenyOther${title(statement.value)}"
      effect = "Deny"
      not_actions = [
        "ec2:Describe*",
        "ecs:Describe*",
        "ecs:List*",
        "rds:Describe*",
        "elasticloadbalancing:Describe*",
        "logs:Describe*",
        "cloudwatch:Describe*",
        "secretsmanager:ListSecrets",
        "ecr:DescribeRepositories",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchCheckLayerAvailability",
        "ecr:DescribeImages",
        "sts:GetCallerIdentity",
      ]
      resources = [
        "${aws_s3_bucket.state.arn}/${local.state_prefix}/${statement.value}/*",
        "arn:${local.partition}:*:*:*:*${var.project_name}-${statement.value}*",
        "arn:${local.partition}:secretsmanager:*:*:secret:/${var.project_name}/${statement.value}/*",
        "arn:${local.partition}:s3:::${var.project_name}-${statement.value}-*",
      ]
    }
  }

  dynamic "statement" {
    for_each = [for e in local.all_envs : e if e != each.value]

    content {
      sid       = "DenyOther${title(statement.value)}TaggedEc2"
      effect    = "Deny"
      actions   = ["ec2:*"]
      resources = ["*"]

      condition {
        test     = "StringEquals"
        variable = "aws:ResourceTag/Environment"
        values   = [statement.value]
      }
    }
  }

  # --- Production deletion guard --------------------------------------------
  dynamic "statement" {
    for_each = each.value == "prod" ? [1] : []

    content {
      sid    = "DenyDestructiveProdActions"
      effect = "Deny"
      actions = [
        "rds:DeleteDBInstance",
        "rds:DeleteDBSnapshot",
        "kms:ScheduleKeyDeletion",
        "kms:DisableKey",
        "secretsmanager:DeleteSecret",
        "ecr:DeleteRepository",
        "s3:DeleteBucket",
        "wafv2:DeleteWebACL",
      ]
      resources = ["*"]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  for_each = toset(var.environments)

  name   = "deploy"
  role   = aws_iam_role.deploy[each.value].id
  policy = data.aws_iam_policy_document.deploy[each.value].json
}

# Promotion (prod job) copies the dev image digest into the prod repository.
data "aws_iam_policy_document" "prod_pull_dev_images" {
  count = contains(var.environments, "prod") && contains(var.environments, "dev") ? 1 : 0

  statement {
    sid = "PullDevImages"
    actions = [
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchCheckLayerAvailability",
      "ecr:DescribeImages",
    ]
    resources = ["arn:${local.partition}:ecr:${local.region}:${local.account_id}:repository/${var.project_name}-dev"]
  }
}

resource "aws_iam_role_policy" "prod_pull_dev_images" {
  count = length(data.aws_iam_policy_document.prod_pull_dev_images)

  name   = "pull-dev-images"
  role   = aws_iam_role.deploy["prod"].id
  policy = data.aws_iam_policy_document.prod_pull_dev_images[0].json
}

# -----------------------------------------------------------------------------
# Read-only plan role for production. The prod workflow plans with this role in
# the "prod-plan" GitHub environment (no approval), then applies the saved plan
# with the deploy role in the "prod" environment (required reviewers).
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:sub"
      values   = ["repo:${var.github_repository}:environment:prod-plan"]
    }
  }
}

locals {
  create_plan_role = var.create_plan_role && contains(var.environments, "prod")
}

resource "aws_iam_role" "plan" {
  count = local.create_plan_role ? 1 : 0

  name                 = "${var.project_name}-prod-plan"
  description          = "Read-only role for terraform plan of ${var.project_name} prod"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  count = local.create_plan_role ? 1 : 0

  role       = aws_iam_role.plan[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ListState"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    sid       = "ReadProdState"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_prefix}/prod/*"]
  }

  statement {
    sid       = "DecryptState"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  count = local.create_plan_role ? 1 : 0

  name   = "read-state"
  role   = aws_iam_role.plan[0].id
  policy = data.aws_iam_policy_document.plan_state.json
}

# -----------------------------------------------------------------------------
# Break-glass role for production decommissioning (humans with MFA only)
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "breakglass_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = var.breakglass_principal_arns
    }

    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
  }
}

resource "aws_iam_role" "breakglass" {
  count = contains(var.environments, "prod") && length(var.breakglass_principal_arns) > 0 ? 1 : 0

  name                 = "${var.project_name}-prod-breakglass"
  description          = "Emergency and decommissioning access to ${var.project_name} prod. MFA required."
  assume_role_policy   = data.aws_iam_policy_document.breakglass_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "breakglass" {
  count = length(aws_iam_role.breakglass)

  role       = aws_iam_role.breakglass[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AdministratorAccess"
}
