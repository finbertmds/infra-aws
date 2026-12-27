variable "region" {
  type    = string
  default = "ap-northeast-1"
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

variable "enable_gitlab_ci" {
  description = "Create the IAM user and roles for GitLab CI. false = deploy only from an admin machine."
  type        = bool
  default     = false
}
