variable "name_prefix" {
  type = string
}

variable "bucket_name_suffix" {
  description = "Optional suffix for globally unique bucket names (e.g. an org short code). Do not put an account id here in source; pass it at plan time if wanted."
  type        = string
  default     = ""
}

variable "kms_key_arn" {
  description = "CMK used for SSE-KMS on both buckets."
  type        = string
}

variable "force_destroy" {
  description = "Allow terraform destroy of non-empty buckets (dev only)."
  type        = bool
  default     = false
}

variable "uploader_principal_arns" {
  description = "IAM principals of external systems allowed to PutObject under raw/ (cross-account). Empty = none."
  type        = list(string)
  default     = []
}

variable "raw_transition_ia_days" {
  type    = number
  default = 30
}

variable "raw_expiration_days" {
  type    = number
  default = 400
}

variable "processed_expiration_days" {
  type    = number
  default = 400
}

variable "error_expiration_days" {
  type    = number
  default = 180
}

variable "archive_transition_glacier_ir_days" {
  type    = number
  default = 30
}

variable "archive_expiration_days" {
  description = "Retention of archived source files (e.g. 7 years = 2555)."
  type        = number
  default     = 2555
}

variable "temp_expiration_days" {
  type    = number
  default = 3
}

variable "noncurrent_version_expiration_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
