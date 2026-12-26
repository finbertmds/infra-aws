# Security group of the Airflow node: no ingress by default. The api-server listens
# on 127.0.0.1:8080 only and is reached through SSM port forwarding; Postgres
# and Redis are on the Compose network and never published. With
# enable_public_https the api-server listens on every interface and the module
# adds one rule: TCP 8080 from the ALB security group only.
#
# Integration rules are added to OTHER stacks' security groups (same pattern as
# Dremio -> TiDB): each is one separate rule resource owned by this stack, the
# target groups have no inline rules, so there is no ownership conflict and
# destroying this stack removes exactly these rules.

locals {
  integration_rules = merge(
    var.airbyte_security_group_id == null ? {} : {
      airbyte = { sg = var.airbyte_security_group_id, port = var.airbyte_port, what = "Airbyte API" }
    },
    var.tidb_security_group_id == null ? {} : {
      tidb = { sg = var.tidb_security_group_id, port = var.tidb_sql_port, what = "TiDB SQL" }
    },
    var.dremio_security_group_id == null ? {} : {
      dremio-rest   = { sg = var.dremio_security_group_id, port = 9047, what = "Dremio REST API" }
      dremio-flight = { sg = var.dremio_security_group_id, port = 32010, what = "Dremio Arrow Flight" }
    },
  )

  integration_groups = toset(compact([var.airbyte_security_group_id, var.tidb_security_group_id, var.dremio_security_group_id]))
}

resource "aws_security_group" "airflow" {
  name        = "${local.name}-airflow"
  description = "Airflow lab node: no ingress; UI through SSM port forwarding"
  vpc_id      = local.vpc_id

  tags = {
    Name = "${local.name}-airflow"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Outbound: SSM, Docker Hub / GitHub / PyPI (image build), S3, Airbyte, TiDB, Dremio.
resource "aws_vpc_security_group_egress_rule" "all_ipv4" {
  security_group_id = aws_security_group.airflow.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic (SSM, registries, PyPI, S3, Airbyte, TiDB, Dremio)"

  tags = {
    Name = "${local.name}-egress-all"
  }
}

data "aws_security_group" "integration" {
  for_each = local.integration_groups

  id = each.value
}

resource "aws_vpc_security_group_ingress_rule" "integration" {
  for_each = local.integration_rules

  security_group_id            = each.value.sg
  referenced_security_group_id = aws_security_group.airflow.id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  description                  = "${each.value.what} from Airflow lab ${local.name} (managed by the airflow stack)"

  tags = {
    Name = "${local.name}-airflow-to-${each.key}"
  }

  lifecycle {
    precondition {
      condition     = data.aws_security_group.integration[each.value.sg].vpc_id == local.vpc_id
      error_message = "The ${each.value.what} security group must be in the same VPC as Airflow. Set existing_subnet_id to the shared subnet. For separate VPCs leave it null and use the data-platform-network stack (VPC peering)."
    }
  }
}
