data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

resource "aws_vpc" "main" {
  cidr_block           = "10.41.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "explore-aws-rds"
  }
}

resource "aws_subnet" "private" {
  for_each = {
    for index, zone in slice(sort(data.aws_availability_zones.available.names), 0, 2) :
    zone => cidrsubnet(aws_vpc.main.cidr_block, 8, index)
  }

  availability_zone       = each.key
  cidr_block              = each.value
  vpc_id                  = aws_vpc.main.id
  map_public_ip_on_launch = false
}

resource "aws_db_subnet_group" "main" {
  name       = var.db_identifier
  subnet_ids = [for subnet in aws_subnet.private : subnet.id]
}

resource "aws_security_group" "database" {
  name        = var.db_identifier
  description = "Isolated RDS exercise database"
  vpc_id      = aws_vpc.main.id
}

resource "aws_db_instance" "main" {
  identifier                  = var.db_identifier
  engine                      = "postgres"
  instance_class              = var.instance_class
  allocated_storage           = 20
  storage_type                = "gp3"
  storage_encrypted           = true
  username                    = "labadmin"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.main.name
  vpc_security_group_ids      = [aws_security_group.database.id]
  publicly_accessible         = false
  multi_az                    = false
  skip_final_snapshot         = true
}
