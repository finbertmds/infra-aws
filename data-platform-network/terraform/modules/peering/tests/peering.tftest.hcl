# Resource-level tests of one link (mock providers, no AWS credentials).

mock_provider "aws" {
  alias = "client"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-0000000000000045" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.45.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-0000000000000045" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-0000000000000045" }
  }
}

mock_provider "aws" {
  alias = "server"

  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-0000000000000043" }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.43.0.0/16" }
  }
  mock_data "aws_route_table" {
    defaults = { id = "rtb-0000000000000043" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-0000000000000043" }
  }
}

variables {
  name   = "test"
  client = { account_id = "123456789012", subnet_id = "subnet-0000000000000045", security_group_id = "sg-0000000000000045" }
  server = { account_id = "123456789012", subnet_id = "subnet-0000000000000043", security_group_id = "sg-0000000000000043" }
  ports  = { rest = 9047, flight = 32010 }
}

run "same_account" {
  command = apply

  assert {
    condition = (
      aws_vpc_peering_connection.this.vpc_id == "vpc-0000000000000045" &&
      aws_vpc_peering_connection.this.peer_vpc_id == "vpc-0000000000000043" &&
      aws_vpc_peering_connection.this.peer_owner_id == "123456789012" &&
      aws_vpc_peering_connection_accepter.this.auto_accept &&
      aws_vpc_peering_connection.this.tags == aws_vpc_peering_connection_accepter.this.tags
    )
    error_message = "The client requests, the server accepts, and both sides carry the same tags."
  }

  assert {
    condition = (
      aws_route.client_to_server.route_table_id == "rtb-0000000000000045" && aws_route.client_to_server.destination_cidr_block == "10.43.0.0/16" &&
      aws_route.server_to_client.route_table_id == "rtb-0000000000000043" && aws_route.server_to_client.destination_cidr_block == "10.45.0.0/16"
    )
    error_message = "Each side needs a route to the CIDR of the other side."
  }

  assert {
    condition = (
      toset([for r in aws_vpc_security_group_ingress_rule.server : r.from_port]) == toset([9047, 32010]) &&
      alltrue([for r in aws_vpc_security_group_ingress_rule.server :
        r.security_group_id == "sg-0000000000000043" && r.referenced_security_group_id == "sg-0000000000000045" &&
      r.cidr_ipv4 == null && r.from_port == r.to_port])
    )
    error_message = "Rules must open only the listed ports, from the client security group, never from a CIDR."
  }

  assert {
    condition     = length(aws_route53_zone_association.client) == 0 && length(aws_route53_vpc_association_authorization.client) == 0 && !output.link.private_dns
    error_message = "Without a zone ID nothing is associated."
  }

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.client) == 0
    error_message = "Outbound rules of the client are opt-in."
  }
}

run "client_egress" {
  command = apply

  variables {
    open_client_egress = true
  }

  assert {
    condition = (
      toset([for r in aws_vpc_security_group_egress_rule.client : r.from_port]) == toset([9047, 32010]) &&
      alltrue([for r in aws_vpc_security_group_egress_rule.client :
        r.security_group_id == "sg-0000000000000045" && r.referenced_security_group_id == "sg-0000000000000043" &&
      r.cidr_ipv4 == null && r.from_port == r.to_port])
    )
    error_message = "The client may reach only the listed ports of the server security group."
  }
}

run "client_egress_cross_account" {
  command = apply

  variables {
    open_client_egress = true
    server             = { account_id = "210987654321", subnet_id = "subnet-0000000000000043", security_group_id = "sg-0000000000000043" }
  }

  assert {
    condition     = alltrue([for r in aws_vpc_security_group_egress_rule.client : r.referenced_security_group_id == "210987654321/sg-0000000000000043"])
    error_message = "Across accounts the server group must be written <account-id>/<group-id>."
  }
}

run "cross_account" {
  command = apply

  variables {
    server = { account_id = "210987654321", subnet_id = "subnet-0000000000000043", security_group_id = "sg-0000000000000043" }
  }

  assert {
    condition = (
      aws_vpc_peering_connection.this.peer_owner_id == "210987654321" &&
      alltrue([for r in aws_vpc_security_group_ingress_rule.server : r.referenced_security_group_id == "123456789012/sg-0000000000000045"])
    )
    error_message = "Across accounts the client group must be written <account-id>/<group-id>."
  }
}

run "same_vpc_is_refused" {
  command = plan

  override_data {
    target = data.aws_subnet.server
    values = { vpc_id = "vpc-0000000000000045" }
  }
  override_data {
    target = data.aws_security_group.server
    values = { vpc_id = "vpc-0000000000000045" }
  }

  expect_failures = [aws_vpc_peering_connection.this]
}

run "overlapping_cidrs_are_refused" {
  command = plan

  override_data {
    target = data.aws_vpc.server
    values = { cidr_block = "10.45.128.0/20" }
  }

  expect_failures = [aws_vpc_peering_connection.this]
}

run "stale_security_group_is_refused" {
  command = plan

  override_data {
    target = data.aws_security_group.client
    values = { vpc_id = "vpc-0000000000000099" }
  }

  expect_failures = [aws_vpc_peering_connection.this]
}

run "private_dns_same_account" {
  command = apply

  variables {
    server = { account_id = "123456789012", subnet_id = "subnet-0000000000000043", security_group_id = "sg-0000000000000043", private_dns_zone_id = "Z0123456789ABCDEFGHIJ" }
  }

  assert {
    condition = (
      aws_route53_zone_association.client[0].zone_id == "Z0123456789ABCDEFGHIJ" &&
      aws_route53_zone_association.client[0].vpc_id == "vpc-0000000000000045" &&
      length(aws_route53_vpc_association_authorization.client) == 0 && output.link.private_dns
    )
    error_message = "The server zone must be associated with the client VPC, without authorization inside one account."
  }
}

run "private_dns_cross_account" {
  command = apply

  variables {
    server = { account_id = "210987654321", subnet_id = "subnet-0000000000000043", security_group_id = "sg-0000000000000043", private_dns_zone_id = "Z0123456789ABCDEFGHIJ" }
  }

  assert {
    condition = (
      aws_route53_vpc_association_authorization.client[0].vpc_id == "vpc-0000000000000045" &&
      aws_route53_vpc_association_authorization.client[0].zone_id == "Z0123456789ABCDEFGHIJ" &&
      length(aws_route53_zone_association.client) == 1
    )
    error_message = "Across accounts the zone owner must authorize the client VPC first."
  }
}
