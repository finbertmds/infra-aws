variable "name_prefix" {
  type = string
}

variable "kms_deletion_window_days" {
  type    = number
  default = 30
}

variable "secret_recovery_window_days" {
  type    = number
  default = 30
}

variable "create_hmac_secret" {
  description = "Create the PII HMAC key secret (needed by datasets with runtime.hmac = true)."
  type        = bool
  default     = true
}

variable "tags" {
  type    = map(string)
  default = {}
}
