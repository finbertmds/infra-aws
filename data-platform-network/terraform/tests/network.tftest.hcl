# Offline tests (mock providers, no AWS credentials).
# Run: terraform init -backend=false && terraform test
# Each provider alias is one system, so its mock data describes that system's VPC.

mock_provider "aws" {
  alias = "tidb"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000042" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.42.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-00000000000000042" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-00000000000000042" }
  }
}

mock_provider "aws" {
  alias = "airbyte"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000044" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.44.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-00000000000000044" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-00000000000000044" }
  }
}

mock_provider "aws" {
  alias = "airflow"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000045" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.45.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-00000000000000045" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-00000000000000045" }
  }
}

mock_provider "aws" {
  alias = "dremio"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000043" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.43.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-00000000000000043" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-00000000000000043" }
  }
}

mock_provider "aws" {
  alias = "glue"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000040" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.40.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-00000000000000040" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-00000000000000040" }
  }
}

variables {
  tidb = {
    account_id        = "123456789012"
    subnet_id         = "subnet-00000000000000042"
    security_group_id = "sg-00000000000000042"
  }
  airbyte = {
    account_id        = "123456789012"
    subnet_id         = "subnet-00000000000000044"
    security_group_id = "sg-00000000000000044"
  }
  airflow = {
    account_id        = "123456789012"
    subnet_id         = "subnet-00000000000000045"
    security_group_id = "sg-00000000000000045"
  }
  dremio = {
    account_id        = "123456789012"
    subnet_id         = "subnet-00000000000000043"
    security_group_id = "sg-00000000000000043"
  }
  glue = {
    account_id        = "123456789012"
    subnet_id         = "subnet-00000000000000040"
    security_group_id = "sg-00000000000000040"
  }
}

run "five_systems_one_account" {
  command = apply

  assert {
    condition     = toset(keys(output.links)) == toset(["airflow-airbyte", "airflow-tidb", "airflow-dremio", "airbyte-tidb", "dremio-tidb", "glue-tidb"])
    error_message = "Five systems need exactly six peerings (no Airbyte-Dremio link)."
  }

  assert {
    condition = (
      output.links["airflow-airbyte"].ports == tomap({ api = 8000 }) &&
      output.links["airflow-tidb"].ports == tomap({ sql = 4000 }) &&
      output.links["airflow-dremio"].ports == tomap({ rest = 9047, flight = 32010 }) &&
      output.links["airbyte-tidb"].ports == tomap({ sql = 4000 }) &&
      output.links["dremio-tidb"].ports == tomap({ sql = 4000 }) &&
      output.links["glue-tidb"].ports == tomap({ sql = 4000 })
    )
    error_message = "Only Airbyte 8000, TiDB 4000 and Dremio 9047/32010 may be opened."
  }

  assert {
    condition = (
      module.airflow_airbyte[0].link.client_cidr == "10.45.0.0/16" && module.airflow_airbyte[0].link.server_cidr == "10.44.0.0/16" &&
      module.dremio_tidb[0].link.client_cidr == "10.43.0.0/16" && module.dremio_tidb[0].link.server_cidr == "10.42.0.0/16" &&
      module.glue_tidb[0].link.client_cidr == "10.40.0.0/16" && module.glue_tidb[0].link.server_cidr == "10.42.0.0/16"
    )
    error_message = "Client/server sides are swapped."
  }
}

# Current state of the lab: only Airbyte and Airflow exist.
run "missing_systems_are_skipped" {
  command = apply

  variables {
    tidb   = null
    dremio = null
    glue   = null
  }

  assert {
    condition     = keys(output.links) == ["airflow-airbyte"]
    error_message = "Links to systems that are not deployed must be skipped."
  }
}

run "glue_and_tidb_only" {
  command = apply

  variables {
    airbyte = null
    airflow = null
    dremio  = null
    tidb = {
      account_id          = "123456789012"
      subnet_id           = "subnet-00000000000000042"
      security_group_id   = "sg-00000000000000042"
      private_dns_zone_id = "Z0123456789ABCDEFGHIJ"
    }
  }

  assert {
    condition     = keys(output.links) == ["glue-tidb"] && output.links["glue-tidb"].private_dns
    error_message = "Glue and TiDB must be linkable without the other systems, including the TiDB private name."
  }
}

run "links_can_be_removed" {
  command = apply

  variables {
    links = ["airflow-airbyte", "airbyte-tidb"]
    ports = { tidb_sql = 6000 }
  }

  assert {
    condition     = toset(keys(output.links)) == toset(["airflow-airbyte", "airbyte-tidb"]) && output.links["airbyte-tidb"].ports["sql"] == 6000
    error_message = "links and ports must be honoured."
  }
}

run "bad_link" {
  command = plan
  variables {
    links = ["dremio-airbyte"]
  }
  expect_failures = [var.links]
}

run "bad_system_ids" {
  command = plan
  variables {
    tidb = { account_id = "1", subnet_id = "subnet-0000000000000042", security_group_id = "sg-0000000000000042" }
  }
  expect_failures = [var.tidb]
}

run "bad_port" {
  command = plan
  variables {
    ports = { tidb_sql = 70000 }
  }
  expect_failures = [var.ports]
}

run "private_dns_only_for_systems_with_a_zone" {
  command = apply
  variables {
    airbyte = {
      account_id          = "123456789012"
      subnet_id           = "subnet-0000000000000044"
      security_group_id   = "sg-0000000000000044"
      private_dns_zone_id = "Z0123456789ABCDEFGHIJ"
    }
  }
  assert {
    condition     = output.links["airflow-airbyte"].private_dns && !output.links["airflow-tidb"].private_dns && !output.links["airbyte-tidb"].private_dns
    error_message = "Only callers of a system with a zone ID get its private DNS."
  }
}

run "bad_zone_id" {
  command = plan
  variables {
    airbyte = {
      account_id          = "123456789012"
      subnet_id           = "subnet-0000000000000044"
      security_group_id   = "sg-0000000000000044"
      private_dns_zone_id = "airbyte.data-platform.internal"
    }
  }
  expect_failures = [var.airbyte]
}
