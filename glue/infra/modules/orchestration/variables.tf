variable "name_prefix" {
  type = string
}

variable "datasets" {
  description = "Trigger settings per dataset."
  type = map(object({
    job_name            = string
    trigger             = string
    prefix              = string
    suffixes            = list(string)
    schedule_expression = string
    timezone            = string
  }))
}

variable "definition_file" {
  description = "Path of the ASL template (workflows/step_functions/ingest.asl.json)."
  type        = string
}

variable "states_role_arn" {
  type = string
}

variable "events_role_arn" {
  type = string
}

variable "scheduler_role_arn" {
  type = string
}

variable "data_bucket_name" {
  type = string
}

variable "sns_topic_arn" {
  type = string
}

variable "dlq_arn" {
  type = string
}

variable "sfn_log_group_arn" {
  type = string
}

variable "enable_triggers" {
  description = "Enable S3 rules and schedules. Keep false until the end-to-end test in the environment passed."
  type        = bool
  default     = false
}

variable "workflow_timeout_seconds" {
  type    = number
  default = 21600
}

variable "max_lock_retries" {
  type    = number
  default = 6
}

variable "lock_retry_wait_seconds" {
  type    = number
  default = 300
}

variable "tags" {
  type    = map(string)
  default = {}
}
