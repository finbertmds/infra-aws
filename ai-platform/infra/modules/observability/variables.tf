variable "name" {
  type = string
}

variable "alarm_emails" {
  type    = list(string)
  default = []
}

variable "alb_arn_suffix" {
  type = string
}

variable "target_group_arn_suffix" {
  type = string
}

variable "queues" {
  type = map(object({
    url                = string
    arn                = string
    name               = string
    dlq_url            = string
    dlq_arn            = string
    dlq_name           = string
    visibility_timeout = number
  }))
}

variable "db_instance_id" {
  type = string
}

variable "api_5xx_threshold" {
  type    = number
  default = 5
}

variable "queue_age_threshold_seconds" {
  type    = number
  default = 600
}
