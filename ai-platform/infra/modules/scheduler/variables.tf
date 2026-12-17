variable "name" {
  type = string
}

variable "cluster_arn" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "execution_role_arn" {
  type = string
}

variable "schedules" {
  description = "Schedule name => target task. command is the container command override for the shared image."
  type = map(object({
    expression          = string # e.g. rate(15 minutes) or cron(0 3 * * ? *)
    command             = list(string)
    task_definition_arn = string
    family              = string
    task_role_arn       = string
    security_group_id   = string
    enabled             = optional(bool, true)
  }))
}

variable "timezone" {
  type    = string
  default = "Australia/Sydney"
}

variable "alarm_topic_arn" {
  description = "SNS topic for scheduled-task failures (EventBridge + alarms)."
  type        = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}
