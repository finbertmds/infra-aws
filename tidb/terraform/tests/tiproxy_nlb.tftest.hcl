mock_provider "cloudflare" {}
mock_provider "aws" {}

override_data {
  target = data.aws_availability_zones.available
  values = { names = ["ap-northeast-1a"] }
}

override_resource {
  target = aws_lb.tiproxy[0]
  values = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:loadbalancer/net/tiproxy/1234567890abcdef" }
}

override_resource {
  target = aws_lb_target_group.tiproxy[0]
  values = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/tiproxy/1234567890abcdef" }
}

variables {
  account_id        = "123456789012"
  availability_zone = "ap-northeast-1a"
  ami_id            = "ami-0123456789abcdef0"
  roles = {
    pd      = { count = 1, instance_type = "c7i-flex.large", root_volume_gb = 20, data_volume_gb = 20 }
    tikv    = { count = 1, instance_type = "m7i-flex.large", root_volume_gb = 20, data_volume_gb = 100 }
    tidb    = { count = 1, instance_type = "m7i-flex.large", root_volume_gb = 20, data_volume_gb = 20 }
    tiproxy = { count = 2, instance_type = "m7i-flex.large", root_volume_gb = 20, data_volume_gb = 20 }
  }
}

run "endpoint_disabled_by_default" {
  command = plan

  assert {
    condition     = length(aws_lb.tiproxy) == 0 && length(cloudflare_dns_record.tiproxy) == 0
    error_message = "The NLB must be opt-in."
  }
}

run "endpoint_ready_for_tls_setup" {
  command = apply

  variables {
    tiproxy_nlb = { hostname = "tidb.example.com" }
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.tiproxy_nlb_client) == 0 &&
      toset(keys(aws_lb_target_group_attachment.tiproxy)) == toset(["tiproxy-1", "tiproxy-2"]) &&
      aws_lb_listener.tiproxy[0].protocol == "TCP" && aws_lb_listener.tiproxy[0].port == 6000
    )
    error_message = "The NLB must start with closed client ingress and forward MySQL TCP to TiProxy."
  }

  assert {
    condition = (
      contains(aws_instance.node["tiproxy-1"].vpc_security_group_ids, aws_security_group.tiproxy_target[0].id) &&
      !contains(aws_instance.node["tidb-1"].vpc_security_group_ids, aws_security_group.tiproxy_target[0].id)
    )
    error_message = "Only TiProxy instances should receive the target security group."
  }
}

run "endpoint_dns_disabled_without_zone" {
  command = plan

  variables {
    tiproxy_nlb = { hostname = "tidb.example.com" }
  }

  assert {
    condition     = length(cloudflare_dns_record.tiproxy) == 0
    error_message = "The Cloudflare CNAME must be opt-in."
  }
}

run "endpoint_cloudflare_cname" {
  command = apply

  variables {
    tiproxy_nlb = {
      hostname             = "tidb.example.com"
      cloudflare_zone_name = "example.com"
    }
  }

  assert {
    condition = (
      cloudflare_dns_record.tiproxy[0].name == "tidb.example.com" &&
      cloudflare_dns_record.tiproxy[0].type == "CNAME" &&
      cloudflare_dns_record.tiproxy[0].content == aws_lb.tiproxy[0].dns_name &&
      cloudflare_dns_record.tiproxy[0].proxied == false
    )
    error_message = "The DNS-only CNAME must point the hostname to the NLB."
  }
}

run "endpoint_hostname_outside_zone" {
  command = plan

  variables {
    tiproxy_nlb = {
      hostname             = "tidb.example.com"
      cloudflare_zone_name = "example.org"
    }
  }

  expect_failures = [var.tiproxy_nlb]
}

run "endpoint_client_allowlist" {
  command = plan

  variables {
    tiproxy_nlb = {
      hostname           = "tidb.example.com"
      allowed_ipv4_cidrs = ["0.0.0.0/0"]
    }
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.tiproxy_nlb_client["0.0.0.0/0"].from_port == 6000 &&
      aws_vpc_security_group_ingress_rule.tiproxy_nlb_client["0.0.0.0/0"].to_port == 6000
    )
    error_message = "The public CIDR must expose only the MySQL listener."
  }
}
