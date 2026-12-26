resource "aws_lb" "airbyte" {
  name                       = "${local.name}-alb"
  internal                   = false
  load_balancer_type         = "application"
  ip_address_type            = "ipv4"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = [local.lab.subnet_id, aws_subnet.alb.id]
  idle_timeout               = 300
  drop_invalid_header_fields = true
  desync_mitigation_mode     = "strictest"

  access_logs {
    bucket  = aws_s3_bucket.access_logs.id
    prefix  = "alb"
    enabled = true
  }

  depends_on = [
    aws_route_table_association.alb,
    aws_s3_bucket_policy.access_logs,
    aws_s3_bucket_server_side_encryption_configuration.access_logs,
  ]

  lifecycle {
    precondition {
      condition = anytrue([
        for route in data.aws_route_table.lab_public.routes :
        route.cidr_block == "0.0.0.0/0" && startswith(coalesce(route.gateway_id, "none"), "igw-")
      ])
      error_message = "The existing lab subnet needs a public route table with an Internet Gateway default route for the internet-facing ALB."
    }
  }
}

resource "aws_lb_target_group" "airbyte" {
  name                 = "${local.name}-tg"
  vpc_id               = local.lab.vpc_id
  target_type          = "instance"
  port                 = local.lab.lab_config.ports.web
  protocol             = "HTTP"
  deregistration_delay = 30

  health_check {
    path                = "/api/v1/health"
    matcher             = "200"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group_attachment" "airbyte" {
  target_group_arn = aws_lb_target_group.airbyte.arn
  target_id        = local.lab.instance_id
  port             = local.lab.lab_config.ports.web
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.airbyte.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      host        = var.domain_name
      protocol    = "HTTPS"
      port        = "443"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.airbyte.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.airbyte.certificate_arn

  routing_http_response_server_enabled                         = false
  routing_http_response_strict_transport_security_header_value = "max-age=31536000"
  routing_http_response_x_content_type_options_header_value    = "nosniff"
  routing_http_response_x_frame_options_header_value           = "SAMEORIGIN"

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "404"
      message_body = "Not found"
    }
  }
}

resource "aws_lb_listener_rule" "airbyte" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 100

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.airbyte.arn
  }
  condition {
    host_header {
      values = [var.domain_name]
    }
  }
}

# Airbyte serves the instance setup endpoint without authentication, before and
# after the first setup: anyone reaching it could change the admin email. The
# node completes the setup itself through localhost, so the Internet never needs it.
resource "aws_lb_listener_rule" "block_setup" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "403"
      message_body = "Forbidden"
    }
  }
  condition {
    path_pattern {
      values = ["/api/v1/instance_configuration/setup*"]
    }
  }
}
