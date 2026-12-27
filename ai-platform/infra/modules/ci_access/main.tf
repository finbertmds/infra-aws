###############################################################################
# GitLab CI -> AWS with an access key (works for a LAN-only or HTTP GitLab).
# One IAM user whose only permission is to assume these roles:
#   build          push images to ECR
#   plan           read-only plan (+ state lock)
#   deploy-<env>   terraform apply + ECS run-task
# The access key is NOT created here: its secret would end up in the state.
# Create it by hand and store it in GitLab as protected + masked variables.
# AWS cannot see the Git ref, so "who may deploy" is enforced by GitLab only
# (protected branches/tags + protected variables).
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

resource "aws_iam_user" "ci" {
  name          = "${var.project}-gitlab-ci"
  force_destroy = true # access keys are created outside Terraform
}

data "aws_iam_policy_document" "assume_ci_roles" {
  statement {
    actions   = ["sts:AssumeRole"]
    resources = concat([aws_iam_role.build.arn, aws_iam_role.plan.arn], [for r in aws_iam_role.deploy : r.arn])
  }
}

resource "aws_iam_user_policy" "assume_ci_roles" {
  name   = "assume-ci-roles"
  user   = aws_iam_user.ci.name
  policy = data.aws_iam_policy_document.assume_ci_roles.json
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_user.ci.arn]
    }
  }
}

# ---------------------------------------------------------------- build
resource "aws_iam_role" "build" {
  name                 = "${var.project}-ci-build"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "build" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
      "ecr:DescribeImages", "ecr:GetDownloadUrlForLayer", "ecr:InitiateLayerUpload",
      "ecr:PutImage", "ecr:UploadLayerPart",
    ]
    resources = [var.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "build" {
  name   = "ecr-push"
  role   = aws_iam_role.build.id
  policy = data.aws_iam_policy_document.build.json
}

# ---------------------------------------------------------------- plan
resource "aws_iam_role" "plan" {
  name                 = "${var.project}-ci-plan"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/ReadOnlyAccess"
}

locals {
  state_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}"
}

# Plan: read state, write only lock files.
data "aws_iam_policy_document" "plan_state" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket_arn}/${var.state_prefix}/*"]
  }
  statement {
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/${var.state_prefix}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "terraform-state-read"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}

# Deploy: read/write this environment's state only.
data "aws_iam_policy_document" "deploy_state" {
  for_each = toset(["dev", "prod"])
  statement {
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket_arn}/${var.state_prefix}/*"]
  }
  statement {
    actions = ["s3:PutObject", "s3:DeleteObject"]
    resources = [
      "${local.state_bucket_arn}/${var.state_prefix}/${each.key}/*",
    ]
  }
}

# ---------------------------------------------------------------- deploy
resource "aws_iam_role" "deploy" {
  for_each             = toset(["dev", "prod"])
  name                 = "${var.project}-ci-deploy-${each.key}"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
}

# Applying this stack touches ~20 services, so deploy uses PowerUserAccess
# (no IAM/Organizations) plus IAM limited to this environment's names.
resource "aws_iam_role_policy_attachment" "deploy_power" {
  for_each   = aws_iam_role.deploy
  role       = each.value.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "deploy_iam" {
  for_each = aws_iam_role.deploy
  statement {
    sid = "ManageEnvRoles"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:GetRolePolicy", "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole", "iam:PassRole",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:iam::${local.account_id}:role/${var.project}-${each.key}-*"]
  }
  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["ecs.amazonaws.com", "elasticloadbalancing.amazonaws.com", "rds.amazonaws.com", "ecs.application-autoscaling.amazonaws.com", "vpcorigin.cloudfront.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "deploy_iam" {
  for_each = aws_iam_role.deploy
  name     = "env-iam"
  role     = each.value.id
  policy   = data.aws_iam_policy_document.deploy_iam[each.key].json
}

resource "aws_iam_role_policy" "deploy_state" {
  for_each = aws_iam_role.deploy
  name     = "terraform-state"
  role     = each.value.id
  policy   = data.aws_iam_policy_document.deploy_state[each.key].json
}
