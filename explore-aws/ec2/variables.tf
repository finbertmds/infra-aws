variable "aws_region" {
  description = "AWS Region for the lab resources."
  type        = string
  default     = "ap-northeast-1"
}

variable "instance_type" {
  description = "x86_64 burstable EC2 instance type for Amazon Linux 2023."
  type        = string
  default     = "t3.micro"
}
