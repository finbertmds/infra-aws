locals {
  alb_ports = [80, 443]
  ingress = {
    for pair in setproduct(var.alb_ingress_cidrs, local.alb_ports) :
    "${pair[0]}-${pair[1]}" => { cidr = pair[0], port = pair[1] }
  }
}

resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-alb-sg"
  description = "Metabase ALB: HTTP/HTTPS from the allowlist only"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name_prefix}-alb-sg" }
}

resource "aws_security_group" "app" {
  name        = "${var.name_prefix}-app-sg"
  description = "Metabase ECS tasks"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name_prefix}-app-sg" }
}

resource "aws_security_group" "db" {
  name        = "${var.name_prefix}-db-sg"
  description = "Metabase application database"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name_prefix}-db-sg" }
}

# An empty allowlist creates no rule, so the ALB is unreachable.
resource "aws_vpc_security_group_ingress_rule" "alb" {
  for_each = local.ingress

  security_group_id = aws_security_group.alb.id
  description       = "Allowlisted client ${each.value.cidr}"
  cidr_ipv4         = each.value.cidr
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To Metabase tasks"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "From ALB"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
}

# Metabase connects to data sources, SMTP and Slack on arbitrary hosts and ports through the NAT.
# Narrow this when the list of data sources is known.
#trivy:ignore:AWS-0104 Metabase must reach data sources, SMTP and Slack on hosts and ports not known yet. Tasks are private; narrow this when data sources are fixed (docs/security.md).
resource "aws_vpc_security_group_egress_rule" "app_all" {
  security_group_id = aws_security_group.app.id
  description       = "Outbound to data sources, AWS APIs, SMTP, Slack"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from Metabase tasks"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}
