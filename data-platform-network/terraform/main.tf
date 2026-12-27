# Private connectivity between the five systems, each in its own VPC.
# Peering is not transitive, so every client -> server pair has its own link.
# Airbyte <-> Dremio has none: they exchange data through S3 (IAM, not network).
# Glue only loads into TiDB, so it has a single link.
#
# Provider references must be static in Terraform, hence one module block per link.

locals {
  common_tags = merge(var.extra_tags, {
    Project   = "data-platform-network"
    ManagedBy = "terraform"
  })
}

module "airflow_airbyte" {
  source = "./modules/peering"
  count  = contains(var.links, "airflow-airbyte") && var.airflow != null && var.airbyte != null ? 1 : 0

  providers = {
    aws.client = aws.airflow
    aws.server = aws.airbyte
  }

  name   = "${var.name}-airflow-airbyte"
  client = var.airflow
  server = var.airbyte
  ports  = { api = var.ports.airbyte_api }
}

module "airflow_tidb" {
  source = "./modules/peering"
  count  = contains(var.links, "airflow-tidb") && var.airflow != null && var.tidb != null ? 1 : 0

  providers = {
    aws.client = aws.airflow
    aws.server = aws.tidb
  }

  name   = "${var.name}-airflow-tidb"
  client = var.airflow
  server = var.tidb
  ports  = { sql = var.ports.tidb_sql }
}

module "airflow_dremio" {
  source = "./modules/peering"
  count  = contains(var.links, "airflow-dremio") && var.airflow != null && var.dremio != null ? 1 : 0

  providers = {
    aws.client = aws.airflow
    aws.server = aws.dremio
  }

  name   = "${var.name}-airflow-dremio"
  client = var.airflow
  server = var.dremio
  ports  = { rest = var.ports.dremio_rest, flight = var.ports.dremio_flight }
}

module "airbyte_tidb" {
  source = "./modules/peering"
  count  = contains(var.links, "airbyte-tidb") && var.airbyte != null && var.tidb != null ? 1 : 0

  providers = {
    aws.client = aws.airbyte
    aws.server = aws.tidb
  }

  name   = "${var.name}-airbyte-tidb"
  client = var.airbyte
  server = var.tidb
  ports  = { sql = var.ports.tidb_sql }
}

module "dremio_tidb" {
  source = "./modules/peering"
  count  = contains(var.links, "dremio-tidb") && var.dremio != null && var.tidb != null ? 1 : 0

  providers = {
    aws.client = aws.dremio
    aws.server = aws.tidb
  }

  name   = "${var.name}-dremio-tidb"
  client = var.dremio
  server = var.tidb
  ports  = { sql = var.ports.tidb_sql }
}

module "glue_tidb" {
  source = "./modules/peering"
  count  = contains(var.links, "glue-tidb") && var.glue != null && var.tidb != null ? 1 : 0

  providers = {
    aws.client = aws.glue
    aws.server = aws.tidb
  }

  name   = "${var.name}-glue-tidb"
  client = var.glue
  server = var.tidb
  ports  = { sql = var.ports.tidb_sql }

  # The Glue security group allows only listed outbound traffic.
  open_client_egress = true
}
