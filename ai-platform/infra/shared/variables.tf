variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "allowed_account_ids" {
  type    = list(string)
  default = []
}

variable "project" {
  type    = string
  default = "aip"
}

variable "state_bucket" {
  description = "Bucket created by infra/bootstrap (CI roles get access to ai-platform/* keys)."
  type        = string
}

variable "gitlab_url" {
  type    = string
  default = "https://gitlab.com"
}

variable "create_oidc_provider" {
  type    = bool
  default = true
}

variable "gitlab_audience" {
  type    = string
  default = "https://gitlab.com"
}

variable "gitlab_project_path" {
  description = "group/project on GitLab. null skips the CI roles (e.g. GitLab not reachable from AWS)."
  type        = string
  default     = null
}

variable "protected_branches" {
  type    = list(string)
  default = ["main"]
}

variable "deploy_refs" {
  type = object({
    dev  = object({ ref_type = string, ref = string })
    prod = object({ ref_type = string, ref = string })
  })
  default = {
    dev  = { ref_type = "branch", ref = "main" }
    prod = { ref_type = "tag", ref = "v*" }
  }
}
