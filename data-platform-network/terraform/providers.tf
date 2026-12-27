# One provider per system, so each system may live in its own AWS account.
# While all systems share one account, the five providers use the same
# credentials; moving a system only changes its variable, not this code.
# A system set to null still gets a provider (default credentials, unused).

provider "aws" {
  alias               = "tidb"
  region              = var.region
  profile             = try(var.tidb.profile, null)
  allowed_account_ids = var.tidb == null ? null : [var.tidb.account_id]

  dynamic "assume_role" {
    for_each = try(var.tidb.assume_role_arn, null) == null ? [] : [var.tidb.assume_role_arn]

    content {
      role_arn     = assume_role.value
      session_name = "data-platform-network"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias               = "airbyte"
  region              = var.region
  profile             = try(var.airbyte.profile, null)
  allowed_account_ids = var.airbyte == null ? null : [var.airbyte.account_id]

  dynamic "assume_role" {
    for_each = try(var.airbyte.assume_role_arn, null) == null ? [] : [var.airbyte.assume_role_arn]

    content {
      role_arn     = assume_role.value
      session_name = "data-platform-network"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias               = "airflow"
  region              = var.region
  profile             = try(var.airflow.profile, null)
  allowed_account_ids = var.airflow == null ? null : [var.airflow.account_id]

  dynamic "assume_role" {
    for_each = try(var.airflow.assume_role_arn, null) == null ? [] : [var.airflow.assume_role_arn]

    content {
      role_arn     = assume_role.value
      session_name = "data-platform-network"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias               = "dremio"
  region              = var.region
  profile             = try(var.dremio.profile, null)
  allowed_account_ids = var.dremio == null ? null : [var.dremio.account_id]

  dynamic "assume_role" {
    for_each = try(var.dremio.assume_role_arn, null) == null ? [] : [var.dremio.assume_role_arn]

    content {
      role_arn     = assume_role.value
      session_name = "data-platform-network"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias               = "glue"
  region              = var.region
  profile             = try(var.glue.profile, null)
  allowed_account_ids = var.glue == null ? null : [var.glue.account_id]

  dynamic "assume_role" {
    for_each = try(var.glue.assume_role_arn, null) == null ? [] : [var.glue.assume_role_arn]

    content {
      role_arn     = assume_role.value
      session_name = "data-platform-network"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}
