variable "aws_region" {
  description = "AWS Region for the lab resources."
  type        = string
  default     = "ap-southeast-2"
}

variable "db_identifier" {
  description = "Identifier for the PostgreSQL exercise instance."
  type        = string
  default     = "explore-aws-postgres"
}

variable "instance_class" {
  description = "RDS instance class available for PostgreSQL in the selected Region."
  type        = string
  default     = "db.t4g.micro"
}
