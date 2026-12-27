# IDs come from the outputs of the application stacks (subnet_id, security_group_id).
# This stack never reads their state.

variable "name" {
  description = "Prefix of resource names and tags."
  type        = string
  default     = "data-platform"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}[a-z0-9]$", var.name))
    error_message = "name must be 3-32 characters: lowercase letters, digits and hyphens."
  }
}

variable "region" {
  description = "AWS region of all systems. One region only: security groups cannot be referenced across an inter-region peering."
  type        = string
  default     = "ap-northeast-1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "Enter a valid AWS region name, for example ap-northeast-1."
  }
}

variable "tidb" {
  description = "TiDB system: owner account, node subnet and node security group; optional private_dns_zone_id (its private name becomes resolvable from the callers) and profile / assume_role_arn to reach that account. Null: not deployed, its links are skipped."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
    profile             = optional(string)
    assume_role_arn     = optional(string)
  })
  default = null

  validation {
    condition = var.tidb == null || try(
      can(regex("^[0-9]{12}$", var.tidb.account_id)) &&
      can(regex("^subnet-[0-9a-f]{8,17}$", var.tidb.subnet_id)) &&
      can(regex("^sg-[0-9a-f]{8,17}$", var.tidb.security_group_id)),
      false,
    )
    error_message = "tidb needs a 12-digit account_id, a subnet-... ID and an sg-... ID."
  }

  validation {
    condition     = try(var.tidb.private_dns_zone_id, null) == null || can(regex("^Z[A-Z0-9]{5,31}$", var.tidb.private_dns_zone_id))
    error_message = "tidb.private_dns_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ, or null."
  }

  validation {
    condition     = try(var.tidb.assume_role_arn, null) == null || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.tidb.assume_role_arn))
    error_message = "tidb.assume_role_arn must be an IAM role ARN, or null."
  }
}

variable "airbyte" {
  description = "Airbyte system: owner account, node subnet and node security group; optional private_dns_zone_id (its private name becomes resolvable from the callers) and profile / assume_role_arn to reach that account. Null: not deployed, its links are skipped."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
    profile             = optional(string)
    assume_role_arn     = optional(string)
  })
  default = null

  validation {
    condition = var.airbyte == null || try(
      can(regex("^[0-9]{12}$", var.airbyte.account_id)) &&
      can(regex("^subnet-[0-9a-f]{8,17}$", var.airbyte.subnet_id)) &&
      can(regex("^sg-[0-9a-f]{8,17}$", var.airbyte.security_group_id)),
      false,
    )
    error_message = "airbyte needs a 12-digit account_id, a subnet-... ID and an sg-... ID."
  }

  validation {
    condition     = try(var.airbyte.private_dns_zone_id, null) == null || can(regex("^Z[A-Z0-9]{5,31}$", var.airbyte.private_dns_zone_id))
    error_message = "airbyte.private_dns_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ, or null."
  }

  validation {
    condition     = try(var.airbyte.assume_role_arn, null) == null || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.airbyte.assume_role_arn))
    error_message = "airbyte.assume_role_arn must be an IAM role ARN, or null."
  }
}

variable "airflow" {
  description = "Airflow system: owner account, node subnet and node security group; optional private_dns_zone_id (its private name becomes resolvable from the callers) and profile / assume_role_arn to reach that account. Null: not deployed, its links are skipped."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
    profile             = optional(string)
    assume_role_arn     = optional(string)
  })
  default = null

  validation {
    condition = var.airflow == null || try(
      can(regex("^[0-9]{12}$", var.airflow.account_id)) &&
      can(regex("^subnet-[0-9a-f]{8,17}$", var.airflow.subnet_id)) &&
      can(regex("^sg-[0-9a-f]{8,17}$", var.airflow.security_group_id)),
      false,
    )
    error_message = "airflow needs a 12-digit account_id, a subnet-... ID and an sg-... ID."
  }

  validation {
    condition     = try(var.airflow.private_dns_zone_id, null) == null || can(regex("^Z[A-Z0-9]{5,31}$", var.airflow.private_dns_zone_id))
    error_message = "airflow.private_dns_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ, or null."
  }

  validation {
    condition     = try(var.airflow.assume_role_arn, null) == null || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.airflow.assume_role_arn))
    error_message = "airflow.assume_role_arn must be an IAM role ARN, or null."
  }
}

variable "dremio" {
  description = "Dremio system: owner account, node subnet and node security group; optional private_dns_zone_id (its private name becomes resolvable from the callers) and profile / assume_role_arn to reach that account. Null: not deployed, its links are skipped."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
    profile             = optional(string)
    assume_role_arn     = optional(string)
  })
  default = null

  validation {
    condition = var.dremio == null || try(
      can(regex("^[0-9]{12}$", var.dremio.account_id)) &&
      can(regex("^subnet-[0-9a-f]{8,17}$", var.dremio.subnet_id)) &&
      can(regex("^sg-[0-9a-f]{8,17}$", var.dremio.security_group_id)),
      false,
    )
    error_message = "dremio needs a 12-digit account_id, a subnet-... ID and an sg-... ID."
  }

  validation {
    condition     = try(var.dremio.private_dns_zone_id, null) == null || can(regex("^Z[A-Z0-9]{5,31}$", var.dremio.private_dns_zone_id))
    error_message = "dremio.private_dns_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ, or null."
  }

  validation {
    condition     = try(var.dremio.assume_role_arn, null) == null || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.dremio.assume_role_arn))
    error_message = "dremio.assume_role_arn must be an IAM role ARN, or null."
  }
}

variable "glue" {
  description = "Glue system: owner account, one job subnet and the job security group; optional private_dns_zone_id (its private name becomes resolvable from the callers) and profile / assume_role_arn to reach that account. Null: not deployed, its links are skipped."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
    profile             = optional(string)
    assume_role_arn     = optional(string)
  })
  default = null

  validation {
    condition = var.glue == null || try(
      can(regex("^[0-9]{12}$", var.glue.account_id)) &&
      can(regex("^subnet-[0-9a-f]{8,17}$", var.glue.subnet_id)) &&
      can(regex("^sg-[0-9a-f]{8,17}$", var.glue.security_group_id)),
      false,
    )
    error_message = "glue needs a 12-digit account_id, a subnet-... ID and an sg-... ID."
  }

  validation {
    condition     = try(var.glue.private_dns_zone_id, null) == null || can(regex("^Z[A-Z0-9]{5,31}$", var.glue.private_dns_zone_id))
    error_message = "glue.private_dns_zone_id must be a hosted zone ID such as Z0123456789ABCDEFGHIJ, or null."
  }

  validation {
    condition     = try(var.glue.assume_role_arn, null) == null || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.glue.assume_role_arn))
    error_message = "glue.assume_role_arn must be an IAM role ARN, or null."
  }
}

variable "links" {
  description = "Links to create, <client>-<server>. A link also needs both systems to be set. Remove the ones you do not use."
  type        = set(string)
  default     = ["airflow-airbyte", "airflow-tidb", "airflow-dremio", "airbyte-tidb", "dremio-tidb", "glue-tidb"]
  nullable    = false

  validation {
    condition     = length(setsubtract(var.links, ["airflow-airbyte", "airflow-tidb", "airflow-dremio", "airbyte-tidb", "dremio-tidb", "glue-tidb"])) == 0
    error_message = "links may contain only airflow-airbyte, airflow-tidb, airflow-dremio, airbyte-tidb, dremio-tidb and glue-tidb."
  }
}

variable "ports" {
  description = "TCP ports opened on the server side. Use tidb_sql = 6000 to go through TiProxy."
  type = object({
    airbyte_api   = optional(number, 8000)
    tidb_sql      = optional(number, 4000)
    dremio_rest   = optional(number, 9047)
    dremio_flight = optional(number, 32010)
  })
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for p in values(var.ports) : try(p >= 1 && p <= 65535 && floor(p) == p, false)])
    error_message = "Every port must be a TCP port number."
  }
}

variable "extra_tags" {
  description = "Additional tags merged into the common tags of every resource."
  type        = map(string)
  default     = {}
  nullable    = false
}
