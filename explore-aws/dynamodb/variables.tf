variable "aws_region" {
  description = "AWS Region for the lab resources."
  type        = string
  default     = "ap-northeast-1"
}

variable "table_name" {
  description = "Name of the DynamoDB exercise table."
  type        = string
  default     = "explore-aws-first-table"
}
