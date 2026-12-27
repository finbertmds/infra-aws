# One client -> server link between two VPCs (same region, same or different account):
# peering + accepter, one route on each side, and one ingress rule per port on the
# server security group with the client security group as source (no CIDR rule).
# A client whose group restricts outbound traffic also gets one egress rule per port.
# Routes and rules are separate resources; the owning stacks use no inline
# routes/rules, so they do not see drift.

data "aws_subnet" "client" {
  provider = aws.client
  id       = var.client.subnet_id
}

data "aws_subnet" "server" {
  provider = aws.server
  id       = var.server.subnet_id
}

data "aws_vpc" "client" {
  provider = aws.client
  id       = data.aws_subnet.client.vpc_id
}

data "aws_vpc" "server" {
  provider = aws.server
  id       = data.aws_subnet.server.vpc_id
}

data "aws_route_table" "client" {
  provider  = aws.client
  subnet_id = var.client.subnet_id
}

data "aws_route_table" "server" {
  provider  = aws.server
  subnet_id = var.server.subnet_id
}

data "aws_security_group" "client" {
  provider = aws.client
  id       = var.client.security_group_id
}

data "aws_security_group" "server" {
  provider = aws.server
  id       = var.server.security_group_id
}

locals {
  client_cidr = data.aws_vpc.client.cidr_block
  server_cidr = data.aws_vpc.server.cidr_block

  # Two CIDRs overlap when they are the same network at the shorter prefix.
  shorter_prefix = min(tonumber(split("/", local.client_cidr)[1]), tonumber(split("/", local.server_cidr)[1]))
  cidrs_overlap = (
    cidrhost("${split("/", local.client_cidr)[0]}/${local.shorter_prefix}", 0) ==
    cidrhost("${split("/", local.server_cidr)[0]}/${local.shorter_prefix}", 0)
  )

  # A security group of another account is written <account-id>/<group-id>.
  client_group_reference = (
    var.client.account_id == var.server.account_id
    ? var.client.security_group_id
    : "${var.client.account_id}/${var.client.security_group_id}"
  )
  server_group_reference = (
    var.client.account_id == var.server.account_id
    ? var.server.security_group_id
    : "${var.server.account_id}/${var.server.security_group_id}"
  )

  # Inside one account both peering resources tag the same object: keep them equal.
  peering_tags = { Name = var.name }
}

resource "aws_vpc_peering_connection" "this" {
  provider = aws.client

  vpc_id        = data.aws_vpc.client.id
  peer_vpc_id   = data.aws_vpc.server.id
  peer_owner_id = var.server.account_id
  auto_accept   = false

  tags = local.peering_tags

  lifecycle {
    precondition {
      condition     = data.aws_subnet.client.vpc_id != data.aws_subnet.server.vpc_id
      error_message = "${var.name}: client and server are in the same VPC. Move one of them to its own VPC first (existing_subnet_id = null), or drop this link."
    }

    precondition {
      condition     = !local.cidrs_overlap
      error_message = "${var.name}: VPC CIDRs ${local.client_cidr} and ${local.server_cidr} overlap; peering is impossible. Rebuild one VPC with another vpc_cidr."
    }

    precondition {
      condition = (
        data.aws_security_group.client.vpc_id == data.aws_subnet.client.vpc_id &&
        data.aws_security_group.server.vpc_id == data.aws_subnet.server.vpc_id
      )
      error_message = "${var.name}: a security_group_id is not in the VPC of its subnet_id. Copy both again from the outputs of the application stack."
    }
  }
}

resource "aws_vpc_peering_connection_accepter" "this" {
  provider = aws.server

  vpc_peering_connection_id = aws_vpc_peering_connection.this.id
  auto_accept               = true

  tags = local.peering_tags
}

resource "aws_route" "client_to_server" {
  provider = aws.client

  route_table_id            = data.aws_route_table.client.id
  destination_cidr_block    = local.server_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.this.id
}

resource "aws_route" "server_to_client" {
  provider = aws.server

  route_table_id            = data.aws_route_table.server.id
  destination_cidr_block    = local.client_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.this.id
}

resource "aws_vpc_security_group_ingress_rule" "server" {
  provider = aws.server
  for_each = var.ports

  security_group_id            = var.server.security_group_id
  referenced_security_group_id = local.client_group_reference
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "${each.key} over VPC peering ${var.name} (managed by data-platform-network)"

  tags = {
    Name = "${var.name}-${each.key}"
  }

  # A peer security group can be referenced only while the peering is active.
  depends_on = [aws_vpc_peering_connection_accepter.this]
}

resource "aws_vpc_security_group_egress_rule" "client" {
  provider = aws.client
  for_each = var.open_client_egress ? var.ports : {}

  security_group_id            = var.client.security_group_id
  referenced_security_group_id = local.server_group_reference
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "${each.key} over VPC peering ${var.name} (managed by data-platform-network)"

  tags = {
    Name = "${var.name}-${each.key}"
  }

  # A peer security group can be referenced only while the peering is active.
  depends_on = [aws_vpc_peering_connection_accepter.this]
}
