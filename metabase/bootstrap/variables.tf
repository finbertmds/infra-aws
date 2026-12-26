variable "project_name" {
  description = "Project name; prefixes the role names."
  type        = string
  default     = "metabase"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,15}$", var.project_name))
    error_message = "project_name must be 2-16 lowercase characters."
  }
}

variable "aws_region" {
  description = "AWS region for the provider and ECR image permissions."
  type        = string
  default     = "ap-northeast-1"
}

variable "allowed_account_ids" {
  description = "Account this bootstrap may run in."
  type        = list(string)

  validation {
    condition     = length(var.allowed_account_ids) == 1 && can(regex("^[0-9]{12}$", var.allowed_account_ids[0]))
    error_message = "allowed_account_ids must hold exactly one 12-digit account ID."
  }
}

variable "environments" {
  description = "Environments deployed into this account: [\"dev\", \"prod\"] for one account, or one of them per account."
  type        = list(string)

  validation {
    condition     = length(var.environments) > 0 && alltrue([for e in var.environments : contains(["dev", "prod"], e)])
    error_message = "environments must contain dev and/or prod."
  }
}

variable "github_repository" {
  description = "GitHub owner/repo allowed to assume the deployment roles."
  type        = string
  default     = "finbertmds/infra-aws"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be owner/repo."
  }
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com provider."
  type        = bool
  default     = true
}

variable "create_plan_role" {
  description = "Create the read-only prod-plan role (used only when prod is in environments)."
  type        = bool
  default     = true
}

variable "breakglass_principal_arns" {
  description = "IAM users or roles allowed (with MFA) to assume the prod break-glass role. Empty creates no role."
  type        = list(string)
  default     = []
}

variable "owner" {
  description = "Owner tag."
  type        = string
}
