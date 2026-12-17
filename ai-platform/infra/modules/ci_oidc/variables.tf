variable "project" {
  type = string
}

variable "gitlab_url" {
  description = "OIDC issuer, e.g. https://gitlab.com (must be publicly reachable by AWS STS)."
  type        = string
  default     = "https://gitlab.com"
}

variable "create_oidc_provider" {
  description = "false when the account already has an IAM OIDC provider for this GitLab URL."
  type        = bool
  default     = true
}

variable "audience" {
  description = "aud claim of the GitLab id_token (id_tokens: AWS_ID_TOKEN: aud: ...)."
  type        = string
}

variable "project_path" {
  description = "GitLab project path, e.g. my-group/ai-platform."
  type        = string
}

variable "protected_branches" {
  description = "Branches allowed to push images."
  type        = list(string)
  default     = ["main"]
}

variable "deploy_refs" {
  description = "Protected ref per environment allowed to deploy."
  type = object({
    dev  = object({ ref_type = string, ref = string })
    prod = object({ ref_type = string, ref = string })
  })
  default = {
    dev  = { ref_type = "branch", ref = "main" }
    prod = { ref_type = "tag", ref = "v*" }
  }
}

variable "ecr_repository_arn" {
  type = string
}

variable "state_bucket" {
  type = string
}

variable "state_prefix" {
  description = "Key prefix of this project's state objects (and .tflock files)."
  type        = string
  default     = "ai-platform"
}
