variable "name_prefix" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "alarm_emails" {
  description = "E-mail addresses subscribed to the alert topic (confirmation required)."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  type    = number
  default = 90
}

variable "state_machine_arn" {
  description = "Ingest state machine to alarm on."
  type        = string
}

variable "event_rule_names" {
  description = "EventBridge rule names (S3 triggers) to alarm on FailedInvocations."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}
