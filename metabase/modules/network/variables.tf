variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}."
  type        = string
}

variable "vpc_cidr" {
  description = "IPv4 CIDR of the VPC. Split into /20-equivalent subnets (4 extra bits)."
  type        = string
}

variable "az_count" {
  description = "Number of Availability Zones to use."
  type        = number
}

variable "availability_zone_ids" {
  description = "AZ IDs to use, in order (for example apne1-az4). Length must equal az_count."
  type        = list(string)
}

variable "nat_gateway_mode" {
  description = "single: one NAT for all AZs. per_az: one NAT in each AZ."
  type        = string
}

variable "enable_interface_endpoints" {
  description = "Create interface VPC endpoints for interface_endpoint_services."
  type        = bool
}

variable "interface_endpoint_services" {
  description = "Service suffixes for interface endpoints, for example ecr.api."
  type        = list(string)
}

variable "enable_flow_logs" {
  description = "Send VPC Flow Logs to S3."
  type        = bool
}

variable "flow_logs_traffic_type" {
  description = "ACCEPT, REJECT or ALL."
  type        = string
}

variable "flow_logs_bucket_arn" {
  description = "S3 bucket ARN for flow logs. Required when enable_flow_logs is true."
  type        = string
  default     = null
}
