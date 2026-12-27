variable "project" {
  type = string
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
