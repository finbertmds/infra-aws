variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key for the SNS topic."
  type        = string
}

variable "alarm_email_addresses" {
  description = "Email subscribers. Each must confirm the subscription."
  type        = list(string)
}

variable "alb_arn_suffix" {
  description = "ALB ARN suffix."
  type        = string
}

variable "target_group_arn_suffix" {
  description = "Target group ARN suffix."
  type        = string
}

variable "ecs_cluster_name" {
  description = "ECS cluster name."
  type        = string
}

variable "ecs_service_name" {
  description = "ECS service name."
  type        = string
}

variable "rds_identifier" {
  description = "RDS instance identifier."
  type        = string
}

variable "alarm_5xx_threshold" {
  description = "Target 5xx responses per 5 minutes that raise the alarm."
  type        = number
}

variable "min_healthy_hosts" {
  description = "Alarm when healthy targets fall below this."
  type        = number
}

variable "db_connections_threshold" {
  description = "Alarm when application DB connections exceed this."
  type        = number
}
