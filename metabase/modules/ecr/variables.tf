variable "repository_name" {
  description = "ECR repository name."
  type        = string
}

variable "image_retention_count" {
  description = "Number of images to keep."
  type        = number
}

variable "scan_on_push" {
  description = "Run basic vulnerability scanning on push."
  type        = bool
}

variable "kms_key_arn" {
  description = "KMS key for image encryption."
  type        = string
}

variable "force_delete" {
  description = "Delete the repository even if it holds images."
  type        = bool
  default     = false
}
