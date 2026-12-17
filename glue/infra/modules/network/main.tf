###############################################################################
# Network for Glue jobs: private subnets, no NAT by default.
# - S3: gateway endpoint (free)
# - AWS APIs used by the jobs (Secrets Manager, CloudWatch Logs, ...): interface endpoints
# - TiDB Cloud Dedicated: optional AWS PrivateLink interface endpoint
# - TiDB self-hosted: reachable through VPC peering / TGW / same VPC (tidb_cidr_blocks)
###############################################################################

data "aws_region" "current" {}

locals {
  vpc_id          = var.create_vpc ? aws_vpc.this[0].id : var.existing_vpc_id
  vpc_cidr        = var.create_vpc ? aws_vpc.this[0].cidr_block : data.aws_vpc.existing[0].cidr_block
  subnet_ids      = var.create_vpc ? [for s in aws_subnet.private : s.id] : var.existing_subnet_ids
  route_table_ids = var.create_vpc ? [aws_route_table.private[0].id] : var.existing_route_table_ids
  region          = data.aws_region.current.region
}

data "aws_vpc" "existing" {
  count = var.create_vpc ? 0 : 1
  id    = var.existing_vpc_id
}

# Only for existing subnets: ids of new subnets are unknown at plan time.
data "aws_subnet" "existing" {
  for_each = var.create_vpc ? toset([]) : toset(var.existing_subnet_ids)
  id       = each.value
}

# ----------------------------------------------------------------------------- new VPC

resource "aws_vpc" "this" {
  count                = var.create_vpc ? 1 : 0
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true # required for interface endpoint private DNS
  enable_dns_hostnames = true
  tags                 = merge(var.tags, { Name = "${var.name_prefix}-vpc" })
}

resource "aws_subnet" "private" {
  for_each                = var.create_vpc ? { for i, az in var.azs : az => var.private_subnet_cidrs[i] } : {}
  vpc_id                  = aws_vpc.this[0].id
  availability_zone       = each.key
  cidr_block              = each.value
  map_public_ip_on_launch = false
  tags                    = merge(var.tags, { Name = "${var.name_prefix}-private-${each.key}", Tier = "private" })
}

resource "aws_route_table" "private" {
  count  = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.this[0].id
  tags   = merge(var.tags, { Name = "${var.name_prefix}-private" })
}

resource "aws_route_table_association" "private" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[0].id
}

# Optional NAT (only when jobs must reach the internet, e.g. a public TiDB endpoint).
resource "aws_internet_gateway" "this" {
  count  = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  vpc_id = aws_vpc.this[0].id
  tags   = merge(var.tags, { Name = "${var.name_prefix}-igw" })
}

resource "aws_subnet" "public" {
  count             = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  vpc_id            = aws_vpc.this[0].id
  availability_zone = var.azs[0]
  cidr_block        = var.public_subnet_cidr
  tags              = merge(var.tags, { Name = "${var.name_prefix}-public-nat", Tier = "public" })
}

resource "aws_route_table" "public" {
  count  = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  vpc_id = aws_vpc.this[0].id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this[0].id
  }
  tags = merge(var.tags, { Name = "${var.name_prefix}-public" })
}

resource "aws_route_table_association" "public" {
  count          = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public[0].id
}

resource "aws_eip" "nat" {
  count  = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  domain = "vpc"
  tags   = merge(var.tags, { Name = "${var.name_prefix}-nat" })
}

resource "aws_nat_gateway" "this" {
  count         = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  allocation_id = aws_eip.nat[0].id
  subnet_id     = aws_subnet.public[0].id
  tags          = merge(var.tags, { Name = "${var.name_prefix}-nat" })
  depends_on    = [aws_internet_gateway.this]
}

resource "aws_route" "private_nat" {
  count                  = var.create_vpc && var.enable_nat_gateway ? 1 : 0
  route_table_id         = aws_route_table.private[0].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[0].id
}

# ----------------------------------------------------------------------------- security groups

resource "aws_security_group" "glue" {
  name        = "${var.name_prefix}-glue"
  description = "Glue job ENIs (self-referencing rule required by Glue)"
  vpc_id      = local.vpc_id
  tags        = merge(var.tags, { Name = "${var.name_prefix}-glue" })
}

# Glue requires an inbound self-referencing rule for all TCP ports.
resource "aws_vpc_security_group_ingress_rule" "glue_self" {
  security_group_id            = aws_security_group.glue.id
  referenced_security_group_id = aws_security_group.glue.id
  ip_protocol                  = "tcp"
  from_port                    = 0
  to_port                      = 65535
  description                  = "Glue driver/executor traffic"
}

resource "aws_vpc_security_group_egress_rule" "glue_self" {
  security_group_id            = aws_security_group.glue.id
  referenced_security_group_id = aws_security_group.glue.id
  ip_protocol                  = "tcp"
  from_port                    = 0
  to_port                      = 65535
  description                  = "Glue driver/executor traffic"
}

resource "aws_vpc_security_group_egress_rule" "glue_s3" {
  security_group_id = aws_security_group.glue.id
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "S3 through the gateway endpoint"
}

resource "aws_vpc_security_group_egress_rule" "glue_endpoints" {
  count                        = length(var.interface_endpoints) > 0 ? 1 : 0
  security_group_id            = aws_security_group.glue.id
  referenced_security_group_id = aws_security_group.endpoints[0].id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "AWS APIs through interface endpoints"
}

resource "aws_vpc_security_group_egress_rule" "glue_tidb_privatelink" {
  count                        = var.tidb_endpoint_service_name != "" ? 1 : 0
  security_group_id            = aws_security_group.glue.id
  referenced_security_group_id = aws_security_group.tidb_endpoint[0].id
  ip_protocol                  = "tcp"
  from_port                    = var.tidb_port
  to_port                      = var.tidb_port
  description                  = "TiDB Cloud Dedicated via PrivateLink"
}

resource "aws_vpc_security_group_egress_rule" "glue_tidb_cidr" {
  for_each          = toset(var.tidb_cidr_blocks)
  security_group_id = aws_security_group.glue.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = var.tidb_port
  to_port           = var.tidb_port
  description       = "TiDB self-hosted / peered network"
}

resource "aws_vpc_security_group_egress_rule" "glue_internet" {
  count             = var.enable_nat_gateway ? 1 : 0
  security_group_id = aws_security_group.glue.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS to the internet through NAT (optional)"
}

resource "aws_security_group" "endpoints" {
  count       = length(var.interface_endpoints) > 0 ? 1 : 0
  name        = "${var.name_prefix}-vpce"
  description = "Interface VPC endpoints used by Glue jobs"
  vpc_id      = local.vpc_id
  tags        = merge(var.tags, { Name = "${var.name_prefix}-vpce" })
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_glue" {
  count                        = length(var.interface_endpoints) > 0 ? 1 : 0
  security_group_id            = aws_security_group.endpoints[0].id
  referenced_security_group_id = aws_security_group.glue.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "HTTPS from Glue"
}

resource "aws_security_group" "tidb_endpoint" {
  count       = var.tidb_endpoint_service_name != "" ? 1 : 0
  name        = "${var.name_prefix}-tidb-vpce"
  description = "TiDB Cloud Dedicated PrivateLink endpoint"
  vpc_id      = local.vpc_id
  tags        = merge(var.tags, { Name = "${var.name_prefix}-tidb-vpce" })
}

resource "aws_vpc_security_group_ingress_rule" "tidb_from_glue" {
  count                        = var.tidb_endpoint_service_name != "" ? 1 : 0
  security_group_id            = aws_security_group.tidb_endpoint[0].id
  referenced_security_group_id = aws_security_group.glue.id
  ip_protocol                  = "tcp"
  from_port                    = var.tidb_port
  to_port                      = var.tidb_port
  description                  = "MySQL protocol from Glue"
}

# ----------------------------------------------------------------------------- endpoints

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = local.vpc_id
  service_name      = "com.amazonaws.${local.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = local.route_table_ids
  tags              = merge(var.tags, { Name = "${var.name_prefix}-s3" })
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(var.interface_endpoints)
  vpc_id              = local.vpc_id
  service_name        = "com.amazonaws.${local.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = local.subnet_ids
  security_group_ids  = [aws_security_group.endpoints[0].id]
  tags                = merge(var.tags, { Name = "${var.name_prefix}-${each.value}" })
}

# TiDB Cloud Dedicated: the endpoint service name comes from the TiDB Cloud console.
# Private DNS is enabled in a second step, after TiDB Cloud accepted the connection
# (set tidb_private_dns_enabled = true and apply again).
resource "aws_vpc_endpoint" "tidb" {
  count               = var.tidb_endpoint_service_name != "" ? 1 : 0
  vpc_id              = local.vpc_id
  service_name        = var.tidb_endpoint_service_name
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = var.tidb_private_dns_enabled
  subnet_ids          = local.subnet_ids
  security_group_ids  = [aws_security_group.tidb_endpoint[0].id]
  tags                = merge(var.tags, { Name = "${var.name_prefix}-tidb" })
}
