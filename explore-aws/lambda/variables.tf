variable "aws_region" {
  description = "AWS Region for the lab resources."
  type        = string
  default     = "ap-southeast-2"
}

variable "function_name" {
  description = "Name of the Lambda web app and prefix of its IAM role."
  type        = string
  default     = "explore-aws-web"

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{1,59}$", var.function_name))
    error_message = "Use 1 to 59 letters, digits, underscores or hyphens."
  }
}
