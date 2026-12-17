# Dedicated lab VPC (default): one public subnet in one AZ, Internet Gateway,
# free S3 gateway endpoint, no NAT Gateway. The node gets a public IPv4 for
# outbound traffic only (SSM, Docker Hub, dnf); its security group has no
# Internet ingress. Skipped entirely when existing_subnet_id is set.

resource "aws_vpc" "lab" {
  count = local.create_network ? 1 : 0

  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.name}-vpc"
  }
}

# Remove every rule from the VPC default security group so nothing can use it by accident.
resource "aws_default_security_group" "lab" {
  count = local.create_network ? 1 : 0

  vpc_id  = aws_vpc.lab[0].id
  ingress = []
  egress  = []

  tags = {
    Name = "${local.name}-default-locked"
  }
}

resource "aws_internet_gateway" "lab" {
  count = local.create_network ? 1 : 0

  vpc_id = aws_vpc.lab[0].id

  tags = {
    Name = "${local.name}-igw"
  }
}

resource "aws_subnet" "public" {
  count = local.create_network ? 1 : 0

  vpc_id                  = aws_vpc.lab[0].id
  cidr_block              = var.subnet_cidr
  availability_zone       = coalesce(var.availability_zone, data.aws_availability_zones.available[0].names[0])
  map_public_ip_on_launch = false # the instance sets associate_public_ip_address explicitly

  tags = {
    Name = "${local.name}-public-${coalesce(var.availability_zone, data.aws_availability_zones.available[0].names[0])}"
  }

  lifecycle {
    precondition {
      condition = (
        tonumber(split("/", var.subnet_cidr)[1]) >= tonumber(split("/", var.vpc_cidr)[1]) &&
        cidrhost("${cidrhost(var.subnet_cidr, 0)}/${split("/", var.vpc_cidr)[1]}", 0) == cidrhost(var.vpc_cidr, 0)
      )
      error_message = "subnet_cidr must be inside vpc_cidr."
    }
  }
}

resource "aws_route_table" "public" {
  count = local.create_network ? 1 : 0

  vpc_id = aws_vpc.lab[0].id

  tags = {
    Name = "${local.name}-public"
  }
}

resource "aws_route" "public_internet" {
  count = local.create_network ? 1 : 0

  route_table_id         = aws_route_table.public[0].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.lab[0].id
}

resource "aws_route_table_association" "public" {
  count = local.create_network ? 1 : 0

  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public[0].id
}

# Gateway endpoints have no hourly or data charge.
resource "aws_vpc_endpoint" "s3" {
  count = local.create_network && var.enable_s3_gateway_endpoint ? 1 : 0

  vpc_id            = aws_vpc.lab[0].id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public[0].id]

  tags = {
    Name = "${local.name}-s3"
  }
}
