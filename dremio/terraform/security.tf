# Security group of the Dremio node.
# No ingress at all by default: the Web UI, JDBC and Arrow Flight are reached
# through SSM port forwarding, which needs no inbound rule. Optional ingress is
# limited to private CIDRs / security groups given explicitly (never /0).

locals {
  # "<source>-<port name>" => { cidr | sg, port }
  client_ingress_rules = merge(
    {
      for pair in setproduct(var.client_ingress_cidrs, keys(local.dremio_ports)) :
      "cidr-${replace(replace(pair[0], ".", "-"), "/", "_")}-${pair[1]}" => {
        cidr = pair[0]
        sg   = null
        port = local.dremio_ports[pair[1]]
        what = pair[1]
      }
    },
    {
      for pair in setproduct(var.client_ingress_security_group_ids, keys(local.dremio_ports)) :
      "${pair[0]}-${pair[1]}" => {
        cidr = null
        sg   = pair[0]
        port = local.dremio_ports[pair[1]]
        what = pair[1]
      }
    },
  )
}

resource "aws_security_group" "dremio" {
  name        = "${local.name}-dremio"
  description = "Dremio lab node: no public ingress; clients use SSM port forwarding"
  vpc_id      = local.vpc_id

  tags = {
    Name = "${local.name}-dremio"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "client" {
  for_each = local.client_ingress_rules

  security_group_id            = aws_security_group.dremio.id
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.sg
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  description                  = "Dremio ${each.value.what} from ${coalesce(each.value.cidr, each.value.sg)}"

  tags = {
    Name = "${local.name}-${each.key}"
  }
}

# Outbound: SSM endpoints, Docker Hub, dnf repositories, S3, TiDB and other
# data sources configured later in Dremio.
resource "aws_vpc_security_group_egress_rule" "all_ipv4" {
  security_group_id = aws_security_group.dremio.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic (SSM, Docker Hub, dnf, S3, data sources)"

  tags = {
    Name = "${local.name}-egress-all"
  }
}

# --- TiDB integration: one rule on the TiDB security group (same VPC only) --------

data "aws_security_group" "tidb" {
  count = var.tidb_security_group_id == null ? 0 : 1

  id = var.tidb_security_group_id
}

resource "aws_vpc_security_group_ingress_rule" "tidb_from_dremio" {
  count = var.tidb_security_group_id == null ? 0 : 1

  security_group_id            = var.tidb_security_group_id
  referenced_security_group_id = aws_security_group.dremio.id
  ip_protocol                  = "tcp"
  from_port                    = var.tidb_sql_port
  to_port                      = var.tidb_sql_port
  description                  = "TiDB SQL from Dremio lab ${local.name} (managed by the dremio stack)"

  tags = {
    Name = "${local.name}-dremio-to-tidb"
  }

  lifecycle {
    precondition {
      condition     = data.aws_security_group.tidb[0].vpc_id == local.vpc_id
      error_message = "tidb_security_group_id must be in the same VPC as Dremio. Set existing_subnet_id to a subnet of the TiDB VPC. For separate VPCs leave it null and use the data-platform-network stack (VPC peering)."
    }
  }
}
