# Module-level tests assert security and routing behavior directly.
mock_provider "aws" {
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.44.0.0/16" }
  }
  mock_data "aws_subnet" {
    defaults = { availability_zone = "ap-northeast-1a", cidr_block = "10.44.1.0/24" }
  }
  mock_data "aws_route_table" {
    defaults = {
      routes = [{ cidr_block = "0.0.0.0/0", gateway_id = "igw-0123456789abcdef0" }]
    }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-northeast-1a", "ap-northeast-1c"] }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:ap-northeast-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"
      domain_validation_options = [{
        domain_name           = "airbyte.finbert.ngo"
        resource_record_name  = "_validation.airbyte.finbert.ngo."
        resource_record_type  = "CNAME"
        resource_record_value = "_validation.acm-validations.aws."
      }]
    }
  }
  mock_resource "aws_acm_certificate_validation" {
    defaults = {
      certificate_arn = "arn:aws:acm:ap-northeast-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"
    }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:loadbalancer/app/airbyte/0123456789abcdef"
      dns_name = "airbyte-123.ap-northeast-1.elb.amazonaws.com"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/airbyte/0123456789abcdef"
    }
  }
  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:listener/app/airbyte/0123456789abcdef/0123456789abcdef"
    }
  }
}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = { id = "023e105f4ecef8ad9ca31a8372d0c353" }
  }
}

variables {
  lab = {
    vpc_id            = "vpc-0123456789abcdef0"
    subnet_id         = "subnet-0123456789abcdef0"
    instance_id       = "i-0123456789abcdef0"
    security_group_id = "sg-0123456789abcdef0"
    lab_config = {
      account_id = "123456789012"
      region     = "ap-northeast-1"
      name       = "airbyte-lab"
      ports      = { web = 8000 }
    }
  }
}

run "https_routing_and_isolation" {
  command = apply
  assert {
    condition = (
      !aws_lb.airbyte.internal && length(aws_lb.airbyte.subnets) == 2 &&
      aws_subnet.alb.availability_zone == "ap-northeast-1c" &&
      aws_lb_target_group_attachment.airbyte.target_id == var.lab.instance_id
    )
    error_message = "Public ALB must span two AZs and target the existing lab node."
  }
  assert {
    condition = (
      aws_lb_listener.http.default_action[0].redirect[0].protocol == "HTTPS" &&
      aws_lb_listener.https.protocol == "HTTPS" &&
      aws_lb_listener.https.ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06" &&
      aws_lb_listener.https.default_action[0].fixed_response[0].status_code == "404" &&
      one(aws_lb_listener_rule.airbyte.condition).host_header[0].values == toset([var.domain_name])
    )
    error_message = "HTTP must redirect to TLS; HTTPS must forward only the configured hostname."
  }
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.airbyte_from_alb.from_port == 8000 &&
      aws_vpc_security_group_ingress_rule.airbyte_from_alb.to_port == 8000 &&
      aws_vpc_security_group_ingress_rule.airbyte_from_alb.cidr_ipv4 == null &&
      aws_vpc_security_group_ingress_rule.airbyte_from_alb.referenced_security_group_id == aws_security_group.alb.id &&
      aws_vpc_security_group_egress_rule.alb_to_airbyte.referenced_security_group_id == var.lab.security_group_id &&
      alltrue([for rule in aws_vpc_security_group_ingress_rule.alb : contains([80, 443], rule.from_port)])
    )
    error_message = "Only the ALB may reach node port 8000; public rules must be limited to 80/443."
  }
  assert {
    condition = (
      cloudflare_dns_record.airbyte.content == aws_lb.airbyte.dns_name &&
      !cloudflare_dns_record.airbyte.proxied && !cloudflare_dns_record.acm_validation.proxied &&
      cloudflare_dns_record.acm_validation.content == "_validation.acm-validations.aws" &&
      aws_lb_listener.https.certificate_arn == aws_acm_certificate_validation.airbyte.certificate_arn
    )
    error_message = "Cloudflare must publish DNS-only ALB and ACM validation CNAMEs; HTTPS must await validation."
  }
  assert {
    condition = (
      aws_lb.airbyte.access_logs[0].enabled &&
      aws_s3_bucket_public_access_block.access_logs.block_public_policy &&
      one(aws_s3_bucket_server_side_encryption_configuration.access_logs.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256" &&
      !aws_s3_bucket.access_logs.force_destroy
    )
    error_message = "Access logs must be private, encrypted and protected from accidental deletion."
  }
}

run "setup_endpoint_is_blocked" {
  command = apply
  assert {
    condition = (
      aws_lb_listener_rule.block_setup.priority < aws_lb_listener_rule.airbyte.priority &&
      aws_lb_listener_rule.block_setup.action[0].fixed_response[0].status_code == "403" &&
      contains(one(aws_lb_listener_rule.block_setup.condition).path_pattern[0].values, "/api/v1/instance_configuration/setup*")
    )
    error_message = "The unauthenticated Airbyte setup endpoint must be refused before the forward rule."
  }
}

run "restrict_clients" {
  command = apply
  variables {
    allowed_ipv4_cidrs = ["203.0.113.10/32"]
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb) == 2 && alltrue([for rule in aws_vpc_security_group_ingress_rule.alb : rule.cidr_ipv4 == "203.0.113.10/32"])
    error_message = "A supplied allowlist must replace public ingress on both listeners."
  }
}

run "reject_same_az" {
  command = plan
  variables {
    alb_availability_zone = "ap-northeast-1a"
  }
  expect_failures = [aws_subnet.alb]
}

run "reject_subnet_outside_lab_vpc" {
  command = plan
  variables {
    alb_subnet_cidr = "10.99.2.0/24"
  }
  expect_failures = [aws_subnet.alb]
}

run "reject_domain_outside_cloudflare_zone" {
  command = plan
  variables {
    domain_name = "airbyte.example.com"
  }
  expect_failures = [var.domain_name]
}

run "reject_private_subnet" {
  command = plan
  override_data {
    target = data.aws_route_table.lab_public
    values = { routes = [{ cidr_block = "0.0.0.0/0", gateway_id = "nat-0123456789abcdef0" }] }
  }
  expect_failures = [aws_lb.airbyte]
}
