# Shared security group for every lab node.
# Ingress is self-referencing only: nodes talk to each other over private IPs.
# There is no ingress from 0.0.0.0/0 or ::/0. Laptop access to SQL uses SSM
# port forwarding, which needs no inbound rule.

locals {
  # name => [from_port, to_port]; all TCP, source = this security group.
  cluster_ingress_ports = merge(local.database_ingress_ports, var.enable_monitoring ? {
    prometheus    = [9090, 9090]
    ng-monitoring = [12020, 12020]
  } : {})

  database_ingress_ports = {
    ssh-tiup             = [22, 22]
    pd                   = [2379, 2380]
    tikv                 = [20160, 20160]
    tikv-status          = [20180, 20180]
    tidb-sql             = [4000, 4000]
    tidb-status          = [10080, 10080]
    tiflash              = [3930, 3930]
    tiflash-http         = [8123, 8123]
    tiflash-tcp          = [9000, 9000]
    tiflash-proxy        = [20170, 20170]
    tiflash-proxy-status = [20292, 20292]
    tiflash-metrics      = [8234, 8234]
    tiproxy-sql          = [6000, 6000]
    tiproxy-api          = [3080, 3080]
    node-exporter        = [9100, 9100]
    blackbox-exporter    = [9115, 9115]
  }
}

resource "aws_security_group" "cluster" {
  name        = "${local.name}-cluster"
  description = "TiDB lab nodes: intra-cluster traffic only, no public ingress"
  vpc_id      = aws_vpc.lab.id

  tags = {
    Name = "${local.name}-cluster"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "cluster_self" {
  for_each = local.cluster_ingress_ports

  security_group_id            = aws_security_group.cluster.id
  referenced_security_group_id = aws_security_group.cluster.id
  ip_protocol                  = "tcp"
  from_port                    = each.value[0]
  to_port                      = each.value[1]
  description                  = "${each.key} between lab nodes"

  tags = {
    Name = "${local.name}-${each.key}"
  }
}

# Outbound HTTPS/HTTP to SSM endpoints, package mirrors and TiUP mirrors.
resource "aws_vpc_security_group_egress_rule" "all_ipv4" {
  security_group_id = aws_security_group.cluster.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound traffic (SSM, package and TiUP downloads)"

  tags = {
    Name = "${local.name}-egress-all"
  }
}
