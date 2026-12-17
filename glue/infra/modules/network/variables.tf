variable "name_prefix" {
  description = "Resource name prefix, e.g. dataint-dev."
  type        = string
}

variable "tags" {
  description = "Tags added to every resource."
  type        = map(string)
  default     = {}
}

variable "create_vpc" {
  description = "true: create a dedicated VPC. false: use existing_vpc_id / existing_subnet_ids."
  type        = bool
  default     = false
}

variable "vpc_cidr" {
  description = "CIDR of the new VPC (create_vpc = true)."
  type        = string
  default     = "10.40.0.0/16"
}

variable "azs" {
  description = "Availability zones for the new private subnets (at least 2)."
  type        = list(string)
  default     = ["ap-northeast-1a", "ap-northeast-1c"]
}

variable "private_subnet_cidrs" {
  description = "Private subnet CIDRs, one per AZ (create_vpc = true). Size them for Glue ENIs: one IP per DPU/worker."
  type        = list(string)
  default     = ["10.40.0.0/22", "10.40.4.0/22"]

  validation {
    condition     = length(var.private_subnet_cidrs) >= 2
    error_message = "Use at least two private subnets (multi-AZ)."
  }
}

variable "public_subnet_cidr" {
  description = "Public subnet for the optional NAT gateway."
  type        = string
  default     = "10.40.255.0/24"
}

variable "existing_vpc_id" {
  description = "Existing VPC id (create_vpc = false)."
  type        = string
  default     = ""
}

variable "existing_subnet_ids" {
  description = "Existing private subnet ids (create_vpc = false)."
  type        = list(string)
  default     = []
}

variable "existing_route_table_ids" {
  description = "Route tables of the existing private subnets (for the S3 gateway endpoint)."
  type        = list(string)
  default     = []
}

variable "interface_endpoints" {
  description = "Interface endpoints to create (service suffixes). Each costs per AZ-hour; drop the ones already present in a shared VPC."
  type        = list(string)
  default     = ["secretsmanager", "logs"]
}

variable "enable_nat_gateway" {
  description = "Create a NAT gateway (only with create_vpc). Off by default: endpoints are cheaper and private."
  type        = bool
  default     = false
}

variable "tidb_endpoint_service_name" {
  description = "TiDB Cloud Dedicated PrivateLink endpoint service name (empty = no PrivateLink endpoint)."
  type        = string
  default     = ""
}

variable "tidb_private_dns_enabled" {
  description = "Enable private DNS on the TiDB endpoint (after TiDB Cloud accepted the connection)."
  type        = bool
  default     = false
}

variable "tidb_port" {
  description = "TiDB SQL port."
  type        = number
  default     = 4000
}

variable "tidb_cidr_blocks" {
  description = "CIDRs of a self-hosted / peered TiDB (egress rule from the Glue security group)."
  type        = list(string)
  default     = []
}
