output "link" {
  description = "Peering ID, both VPCs, the opened ports, and whether the server's private DNS name resolves in the client VPC."
  value = {
    peering_id  = aws_vpc_peering_connection_accepter.this.id
    client_vpc  = data.aws_vpc.client.id
    client_cidr = local.client_cidr
    server_vpc  = data.aws_vpc.server.id
    server_cidr = local.server_cidr
    ports       = var.ports
    private_dns = length(aws_route53_zone_association.client) > 0
  }
}
