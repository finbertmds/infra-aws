# Offline checks for the dev root. Providers are mocked.

mock_provider "aws" {
  source          = "../../tests/mocks"
  override_during = plan
}

mock_provider "random" {
  override_during = plan
}

variables {
  environment         = "dev"
  allowed_account_ids = ["111111111111"]
  vpc_cidr            = "10.10.0.0/16"
  metabase_image      = "111111111111.dkr.ecr.ap-northeast-1.amazonaws.com/metabase-dev:v0.66.1"
  metabase_version    = "v0.66.1"
  metabase_hostname   = "metabase-dev.example.com"
  ecs_cpu             = 512
  ecs_memory          = 2048
  ecs_desired_count   = 1
  enable_ecs_exec     = true

  rds_instance_class        = "db.t4g.micro"
  rds_allocated_storage     = 20
  rds_max_allocated_storage = 50
  rds_backup_retention_days = 3

  dns_provider        = "route53"
  route53_zone_name   = "example.com"
  monthly_budget_usd  = 150
  budget_alert_emails = ["billing@example.com"]
  owner               = "test"
  cost_center         = "test"
}

run "dev_defaults_plan" {
  command = plan

  assert {
    condition     = output.metabase_url == "https://metabase-dev.example.com"
    error_message = "Unexpected Metabase URL."
  }
}

run "dev_allows_empty_allowlist_closed_alb" {
  command = plan

  variables {
    alb_ingress_cidrs = []
  }
}

run "rejects_prod_environment_in_dev_root" {
  command = plan

  variables {
    environment = "prod"
  }

  expect_failures = [terraform_data.environment_check]
}

run "rejects_latest_tag" {
  command = plan

  variables {
    metabase_image = "metabase/metabase:latest"
  }

  expect_failures = [var.metabase_image]
}

run "rejects_capacity_out_of_order" {
  command = plan

  variables {
    ecs_desired_count = 3
    ecs_max_capacity  = 2
  }

  expect_failures = [var.ecs_desired_count]
}

run "rejects_upgrade_mode_with_surge" {
  command = plan

  variables {
    ecs_deployment_minimum_healthy_percent = 0
    ecs_deployment_maximum_percent         = 200
  }

  expect_failures = [var.ecs_deployment_minimum_healthy_percent]
}

run "rejects_hostname_outside_zone" {
  command = plan

  variables {
    metabase_hostname = "metabase.other.org"
  }

  expect_failures = [var.metabase_hostname]
}

run "rejects_az_ids_not_matching_az_count" {
  command = plan

  variables {
    availability_zone_ids = ["apne1-az4"]
  }

  expect_failures = [var.availability_zone_ids]
}

run "cloudflare_without_route53_zone" {
  command = plan

  variables {
    dns_provider      = "external"
    route53_zone_name = null
    metabase_hostname = "metabase.finbert.ngo"
    alb_ingress_cidrs = ["153.242.169.0/24"]
  }

  assert {
    condition     = output.external_dns_record.name == "metabase.finbert.ngo" && output.external_dns_record.type == "CNAME"
    error_message = "External DNS must export the application CNAME."
  }

  assert {
    condition     = length(output.acm_dns_validation_records) == 1
    error_message = "External DNS must export ACM validation records."
  }
}

run "cloudflare_with_existing_certificate" {
  command = plan

  variables {
    dns_provider        = "external"
    route53_zone_name   = null
    metabase_hostname   = "metabase.finbert.ngo"
    acm_certificate_arn = "arn:aws:acm:ap-northeast-1:111111111111:certificate/00000000-0000-0000-0000-000000000000"
  }

  assert {
    condition     = length(output.acm_dns_validation_records) == 0
    error_message = "Existing certificates must not request new validation records."
  }
}

run "rejects_cidr_with_host_bits" {
  command = plan

  variables {
    alb_ingress_cidrs = ["153.242.169.1/24"]
  }

  expect_failures = [var.alb_ingress_cidrs]
}

run "rejects_ipv6_ingress" {
  command = plan

  variables {
    alb_ingress_cidrs = ["2001:db8::/32"]
  }

  expect_failures = [var.alb_ingress_cidrs]
}

run "allows_single_ipv4_host" {
  command = plan

  variables {
    alb_ingress_cidrs = ["153.242.169.1/32"]
  }
}
