# Make the private DNS name of the server resolvable in the client VPC. The zone and
# its record belong to the server stack. This does not need the DNS options of the
# peering connection (those only affect public EC2 host names).

locals {
  link_dns      = var.server.private_dns_zone_id != null
  cross_account = var.client.account_id != var.server.account_id
}

# Another account may associate its VPC only after the zone owner authorized it.
resource "aws_route53_vpc_association_authorization" "client" {
  provider = aws.server
  count    = local.link_dns && local.cross_account ? 1 : 0

  zone_id = var.server.private_dns_zone_id
  vpc_id  = data.aws_vpc.client.id
}

resource "aws_route53_zone_association" "client" {
  provider = aws.client
  count    = local.link_dns ? 1 : 0

  zone_id = var.server.private_dns_zone_id
  vpc_id  = data.aws_vpc.client.id

  depends_on = [aws_route53_vpc_association_authorization.client]
}
