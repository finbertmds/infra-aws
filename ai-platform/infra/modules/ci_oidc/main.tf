###############################################################################
# GitLab CI -> AWS via OIDC (no long-lived keys). Each job requests an
# id_token with aud = var.audience and assumes one of:
#   build          protected refs only        push images to ECR
#   plan-<env>     any ref of the project      read-only plan (+ state lock)
#   deploy-<env>   env's protected ref only    terraform apply + ECS run-task
# Trust is pinned to the issuer, audience, project path and ref.
# The issuer (GitLab URL) must be reachable from AWS over HTTPS to fetch JWKS:
# gitlab.com or a self-managed instance with a public URL.
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  issuer_host  = trimprefix(trimprefix(var.gitlab_url, "https://"), "http://")
  provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.gitlab[0].arn : "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.issuer_host}"
  sub_prefix   = "project_path:${var.project_path}"
  account_id   = data.aws_caller_identity.current.account_id
}

resource "aws_iam_openid_connect_provider" "gitlab" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = var.gitlab_url
  client_id_list = [var.audience]
}

data "aws_iam_policy_document" "trust" {
  for_each = {
    build       = [for r in var.protected_branches : "${local.sub_prefix}:ref_type:branch:ref:${r}"]
    plan        = ["${local.sub_prefix}:ref_type:*:ref:*"]
    deploy-dev  = ["${local.sub_prefix}:ref_type:${var.deploy_refs.dev.ref_type}:ref:${var.deploy_refs.dev.ref}"]
    deploy-prod = ["${local.sub_prefix}:ref_type:${var.deploy_refs.prod.ref_type}:ref:${var.deploy_refs.prod.ref}"]
  }
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.issuer_host}:aud"
      values   = [var.audience]
    }
    condition {
      test     = "StringLike"
      variable = "${local.issuer_host}:sub"
      values   = each.value
    }
  }
}

# ---------------------------------------------------------------- build
resource "aws_iam_role" "build" {
  name                 = "${var.project}-ci-build"
  assume_role_policy   = data.aws_iam_policy_document.trust["build"].json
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
  assume_role_policy   = data.aws_iam_policy_document.trust["plan"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/ReadOnlyAccess"
}

locals {
  state_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}"
}

# Plan (any ref, incl. merge requests): read state, write only lock files.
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

# Deploy (protected refs): read/write this environment's state only.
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
  assume_role_policy   = data.aws_iam_policy_document.trust["deploy-${each.key}"].json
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
