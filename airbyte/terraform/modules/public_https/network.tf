data "aws_vpc" "lab" {
  id = local.lab.vpc_id
}

data "aws_subnet" "lab" {
  id = local.lab.subnet_id
}

data "aws_route_table" "lab_public" {
  subnet_id = local.lab.subnet_id
}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  other_availability_zones = [for az in data.aws_availability_zones.available.names : az if az != data.aws_subnet.lab.availability_zone]
  alb_availability_zone    = var.alb_availability_zone != null ? var.alb_availability_zone : try(local.other_availability_zones[0], null)
}

# Reuse the lab's public subnet and route table; add only a second ALB subnet.
# ALBs require two AZs even with a single Airbyte target.
resource "aws_subnet" "alb" {
  vpc_id                  = local.lab.vpc_id
  cidr_block              = var.alb_subnet_cidr
  availability_zone       = local.alb_availability_zone
  map_public_ip_on_launch = false

  tags = { Name = "${local.name}-public" }

  lifecycle {
    precondition {
      condition     = local.alb_availability_zone != null && contains(local.other_availability_zones, local.alb_availability_zone)
      error_message = "The second ALB subnet must use an available AZ different from the Airbyte node's AZ."
    }
    precondition {
      condition = try(
        tonumber(split("/", var.alb_subnet_cidr)[1]) >= tonumber(split("/", data.aws_vpc.lab.cidr_block)[1]) &&
        cidrhost("${cidrhost(var.alb_subnet_cidr, 0)}/${split("/", data.aws_vpc.lab.cidr_block)[1]}", 0) == cidrhost(data.aws_vpc.lab.cidr_block, 0),
        false,
      )
      error_message = "alb_subnet_cidr must be inside the existing lab VPC. Choose an unused range."
    }
  }
}

resource "aws_route_table_association" "alb" {
  subnet_id      = aws_subnet.alb.id
  route_table_id = data.aws_route_table.lab_public.id
}

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Airbyte HTTPS ingress; only Web UI traffic goes to the node"
  vpc_id      = local.lab.vpc_id
}

locals {
  ingress_rules = {
    for pair in setproduct(var.allowed_ipv4_cidrs, [80, 443]) :
    "${pair[0]}-${pair[1]}" => { cidr = pair[0], port = pair[1] }
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb" {
  for_each = local.ingress_rules

  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = each.value.cidr
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  description       = each.value.port == 443 ? "Public HTTPS" : "HTTP to HTTPS redirect"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_airbyte" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = local.lab.security_group_id
  ip_protocol                  = "tcp"
  from_port                    = local.lab.lab_config.ports.web
  to_port                      = local.lab.lab_config.ports.web
  description                  = "Web UI and health checks to the Airbyte node only"
}

resource "aws_vpc_security_group_ingress_rule" "airbyte_from_alb" {
  security_group_id            = local.lab.security_group_id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = local.lab.lab_config.ports.web
  to_port                      = local.lab.lab_config.ports.web
  description                  = "Airbyte Web UI from the HTTPS ALB only (owned by HTTPS stack)"
}
