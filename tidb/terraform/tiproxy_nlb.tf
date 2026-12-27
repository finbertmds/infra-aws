variable "tiproxy_nlb" {
  description = "Public TiProxy endpoint. Keep allowed_ipv4_cidrs empty until TLS is ready; null disables the endpoint. Set cloudflare_zone_name to manage the hostname CNAME on Cloudflare."
  type = object({
    hostname             = string
    allowed_ipv4_cidrs   = optional(set(string), [])
    cloudflare_zone_name = optional(string)
  })
  default = null

  validation {
    condition = var.tiproxy_nlb == null ? true : (
      can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.tiproxy_nlb.hostname)) &&
      alltrue([for cidr in var.tiproxy_nlb.allowed_ipv4_cidrs : can(cidrnetmask(cidr))])
    )
    error_message = "tiproxy_nlb requires a DNS hostname and valid IPv4 CIDR blocks."
  }

  validation {
    condition = try(var.tiproxy_nlb.cloudflare_zone_name, null) == null ? true : (
      endswith(var.tiproxy_nlb.hostname, ".${var.tiproxy_nlb.cloudflare_zone_name}")
    )
    error_message = "tiproxy_nlb.hostname must be a subdomain of tiproxy_nlb.cloudflare_zone_name."
  }
}

locals {
  tiproxy_sql_port    = local.database_ingress_ports["tiproxy-sql"][0]
  tiproxy_dns_zone    = try(var.tiproxy_nlb.cloudflare_zone_name, null)
  tiproxy_dns_enabled = local.tiproxy_dns_zone != null
}

resource "aws_security_group" "tiproxy_nlb" {
  count = var.tiproxy_nlb == null ? 0 : 1

  name        = "${local.name}-tiproxy-nlb"
  description = "Client ingress to the TiProxy Network Load Balancer"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_security_group" "tiproxy_target" {
  count = var.tiproxy_nlb == null ? 0 : 1

  name        = "${local.name}-tiproxy-target"
  description = "SQL connections and health checks from the TiProxy NLB"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "tiproxy_nlb_client" {
  for_each = var.tiproxy_nlb == null ? toset([]) : var.tiproxy_nlb.allowed_ipv4_cidrs

  security_group_id = aws_security_group.tiproxy_nlb[0].id
  cidr_ipv4         = each.key
  ip_protocol       = "tcp"
  from_port         = local.tiproxy_sql_port
  to_port           = local.tiproxy_sql_port
}

resource "aws_vpc_security_group_egress_rule" "tiproxy_nlb_target" {
  count = var.tiproxy_nlb == null ? 0 : 1

  security_group_id            = aws_security_group.tiproxy_nlb[0].id
  referenced_security_group_id = aws_security_group.tiproxy_target[0].id
  ip_protocol                  = "tcp"
  from_port                    = local.tiproxy_sql_port
  to_port                      = local.tiproxy_sql_port
}

resource "aws_vpc_security_group_ingress_rule" "tiproxy_target" {
  count = var.tiproxy_nlb == null ? 0 : 1

  security_group_id            = aws_security_group.tiproxy_target[0].id
  referenced_security_group_id = aws_security_group.tiproxy_nlb[0].id
  ip_protocol                  = "tcp"
  from_port                    = local.tiproxy_sql_port
  to_port                      = local.tiproxy_sql_port
}

resource "aws_lb" "tiproxy" {
  count = var.tiproxy_nlb == null ? 0 : 1

  name_prefix        = "tiprx-"
  load_balancer_type = "network"
  internal           = false
  ip_address_type    = "ipv4"
  subnets            = [aws_subnet.public.id]
  security_groups    = [aws_security_group.tiproxy_nlb[0].id]

  depends_on = [aws_route.public_internet, aws_route_table_association.public]

  tags = { Name = "${local.name}-tiproxy" }

  lifecycle {
    precondition {
      condition     = length(local.tidb_role_keys.tiproxy) > 0
      error_message = "tiproxy_nlb requires at least one TiProxy node."
    }
  }
}

resource "aws_lb_target_group" "tiproxy" {
  count = var.tiproxy_nlb == null ? 0 : 1

  name_prefix = "tiprx-"
  port        = local.tiproxy_sql_port
  protocol    = "TCP"
  target_type = "instance"
  vpc_id      = aws_vpc.lab.id

  health_check {
    protocol = "TCP"
    port     = "traffic-port"
  }

  tags = { Name = "${local.name}-tiproxy" }
}

resource "aws_lb_target_group_attachment" "tiproxy" {
  for_each = var.tiproxy_nlb == null ? toset([]) : toset(local.tidb_role_keys.tiproxy)

  target_group_arn = aws_lb_target_group.tiproxy[0].arn
  target_id        = aws_instance.node[each.key].id
}

resource "aws_lb_listener" "tiproxy" {
  count = var.tiproxy_nlb == null ? 0 : 1

  load_balancer_arn = aws_lb.tiproxy[0].arn
  port              = local.tiproxy_sql_port
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.tiproxy[0].arn
  }
}

data "cloudflare_zone" "tiproxy" {
  count = local.tiproxy_dns_enabled ? 1 : 0

  filter = { name = local.tiproxy_dns_zone }
}

resource "cloudflare_dns_record" "tiproxy" {
  count = local.tiproxy_dns_enabled ? 1 : 0

  zone_id = data.cloudflare_zone.tiproxy[0].id
  name    = var.tiproxy_nlb.hostname
  type    = "CNAME"
  content = aws_lb.tiproxy[0].dns_name
  ttl     = 1
  # DNS only: the Cloudflare HTTP proxy does not forward MySQL on port 6000.
  proxied = false
  comment = "Managed by Terraform: ${local.name} TiProxy"
}

output "tiproxy_endpoint" {
  description = "TiProxy hostname, NLB DNS name, port, and target group. TLS certificates are installed on TiProxy separately."
  value = var.tiproxy_nlb == null ? null : {
    hostname         = var.tiproxy_nlb.hostname
    port             = local.tiproxy_sql_port
    nlb_dns_name     = aws_lb.tiproxy[0].dns_name
    target_group_arn = aws_lb_target_group.tiproxy[0].arn
  }
}
