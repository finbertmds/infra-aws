variable "name" {
  description = "Name prefix for network resources."
  type        = string
}

variable "cidr_block" {
  description = "VPC CIDR (a /16 is split into /24 subnets)."
  type        = string
  default     = "10.60.0.0/16"
}

variable "nat_mode" {
  description = "none (only VPC endpoints, no Internet egress), single (one NAT, cheaper, AZ-dependent) or per_az (one NAT per AZ for HA egress to external providers)."
  type        = string
  default     = "single"
  validation {
    condition     = contains(["none", "single", "per_az"], var.nat_mode)
    error_message = "nat_mode must be none, single or per_az."
  }
}

variable "interface_endpoints" {
  description = "Interface endpoint service suffixes, e.g. [\"bedrock-runtime\", \"ecr.api\", \"ecr.dkr\", \"logs\", \"secretsmanager\", \"sqs\"]."
  type        = list(string)
  default     = []
}
