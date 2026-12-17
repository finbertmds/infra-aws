variable "name_prefix" {
  type = string
}

variable "data_bucket_arn" {
  type = string
}

variable "etl_bucket_arn" {
  type = string
}

variable "dataset_prefixes" {
  description = "raw/<dataset>/ prefixes the Glue role may read."
  type        = list(string)
}

variable "kms_key_arn" {
  type = string
}

variable "secret_arns" {
  description = "Secrets the Glue jobs may read (TiDB credentials, HMAC key)."
  type        = list(string)
}

variable "sns_topic_arn" {
  type = string
}

variable "dlq_arn" {
  type = string
}

variable "vpc_id" {
  description = "VPC in which Glue may create ENIs."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
