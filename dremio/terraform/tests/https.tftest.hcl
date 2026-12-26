# HTTPS plans/applies against mock AWS and Cloudflare providers only.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-northeast-1a", "ap-northeast-1c"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0", insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ec2_instance_type" {
    defaults = { memory_size = 65536, supported_architectures = ["x86_64"] }
  }
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.43.0.0/16" }
  }
  mock_data "aws_subnet" {
    defaults = { availability_zone = "ap-northeast-1a", cidr_block = "10.43.1.0/24" }
  }
  mock_data "aws_route_table" {
    defaults = {
      routes = [{ cidr_block = "0.0.0.0/0", gateway_id = "igw-0123456789abcdef0" }]
    }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:ap-northeast-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"
      domain_validation_options = [{
        domain_name           = "dremio.finbert.ngo"
        resource_record_name  = "_validation.dremio.finbert.ngo."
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
      arn      = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:loadbalancer/app/dremio/0123456789abcdef"
      dns_name = "dremio-123.ap-northeast-1.elb.amazonaws.com"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/dremio/0123456789abcdef"
    }
  }
  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:listener/app/dremio/0123456789abcdef/0123456789abcdef"
    }
  }
}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = { id = "023e105f4ecef8ad9ca31a8372d0c353" }
  }
}

variables {
  account_id = "123456789012"
}

run "https_disabled_by_default" {
  command = apply
  assert {
    condition     = length(module.public_https) == 0 && output.public_https_url == null
    error_message = "Public HTTPS must be opt-in."
  }
}

run "public_https" {
  command = apply
  variables {
    enable_public_https = true
  }
  assert {
    condition     = output.public_https_url == "https://dremio.finbert.ngo"
    error_message = "The public URL must match the requested hostname."
  }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.client) == 0 &&
      module.public_https[0].target_group_arn == "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/dremio/0123456789abcdef"
    )
    error_message = "HTTPS must use its ALB target group without opening native client ports to the Internet."
  }
}

run "restricted_https" {
  command = apply
  variables {
    enable_public_https      = true
    https_allowed_ipv4_cidrs = ["203.0.113.10/32"]
  }
  assert {
    condition     = output.public_https_url == "https://dremio.finbert.ngo"
    error_message = "HTTPS must also support a restricted client allowlist."
  }
}
