# Security group of the Airbyte node.
# No ingress by default: the UI/API is reached through SSM port forwarding. The
# airflow stack adds its own rule (TCP airbyte_port from the Airflow security
# group) to this group; all rules here are separate resources, never inline, so
# rules owned by other stacks are not removed by this stack.

resource "aws_security_group" "airbyte" {
  name        = "${local.name}-airbyte"
  description = "Airbyte lab node: no public ingress; clients use SSM port forwarding"
  vpc_id      = local.vpc_id

  tags = {
    Name = "${local.name}-airbyte"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "client" {
  for_each = toset(var.client_ingress_cidrs)

  security_group_id = aws_security_group.airbyte.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = var.airbyte_port
  to_port           = var.airbyte_port
  description       = "Airbyte UI/API from ${each.value}"

  tags = {
    Name = "${local.name}-client-${replace(replace(each.value, ".", "-"), "/", "_")}"
  }
}

# Outbound: SSM, Docker Hub / GitHub (images, abctl), S3, TiDB and the sources
# and destinations configured later in Airbyte.
resource "aws_vpc_security_group_egress_rule" "all_ipv4" {
  security_group_id = aws_security_group.airbyte.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic (SSM, registries, S3, data sources/destinations)"

  tags = {
    Name = "${local.name}-egress-all"
  }
}

# --- TiDB integration: one rule on the TiDB security group (same VPC only) --------

data "aws_security_group" "tidb" {
  count = var.tidb_security_group_id == null ? 0 : 1

  id = var.tidb_security_group_id
}

resource "aws_vpc_security_group_ingress_rule" "tidb_from_airbyte" {
  count = var.tidb_security_group_id == null ? 0 : 1

  security_group_id            = var.tidb_security_group_id
  referenced_security_group_id = aws_security_group.airbyte.id
  ip_protocol                  = "tcp"
  from_port                    = var.tidb_sql_port
  to_port                      = var.tidb_sql_port
  description                  = "TiDB SQL from Airbyte lab ${local.name} (managed by the airbyte stack)"

  tags = {
    Name = "${local.name}-airbyte-to-tidb"
  }

  lifecycle {
    precondition {
      condition     = data.aws_security_group.tidb[0].vpc_id == local.vpc_id
      error_message = "tidb_security_group_id must be in the same VPC as Airbyte. Set existing_subnet_id to a subnet of the TiDB VPC. For separate VPCs leave it null and use the data-platform-network stack (VPC peering)."
    }
  }
}
