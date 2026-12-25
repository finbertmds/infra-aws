mock_provider "cloudflare" {
  source          = "../../tests/cloudflare_mocks"
  override_during = plan
}

# Proves that unsafe production values are rejected at plan time.
# Runs entirely offline: providers are mocked, no AWS credentials are needed.
#   terraform test   (from environments/prod, after terraform init -backend=false)

mock_provider "aws" {
  source          = "../../tests/mocks"
  override_during = plan
}

mock_provider "random" {
  override_during = plan
}

variables {
  project_name        = "metabase"
  environment         = "prod"
  aws_region          = "ap-northeast-1"
  allowed_account_ids = ["111111111111"]

  vpc_cidr               = "10.20.0.0/16"
  nat_gateway_mode       = "per_az"
  enable_vpc_flow_logs   = true
  flow_logs_traffic_type = "ALL"

  metabase_image    = "111111111111.dkr.ecr.ap-northeast-1.amazonaws.com/metabase-prod@sha256:0000000000000000000000000000000000000000000000000000000000000000"
  metabase_version  = "v0.66.1"
  metabase_hostname = "metabase.example.com"

  ecs_cpu                   = 2048
  ecs_memory                = 4096
  ecs_desired_count         = 2
  ecs_enable_autoscaling    = true
  ecs_min_capacity          = 2
  ecs_max_capacity          = 4
  enable_ecs_exec           = false
  enable_container_insights = true

  rds_instance_class        = "db.t4g.medium"
  rds_multi_az              = true
  rds_allocated_storage     = 50
  rds_max_allocated_storage = 200
  rds_backup_retention_days = 14
  rds_deletion_protection   = true
  rds_skip_final_snapshot   = false

  alb_deletion_protection   = true
  enable_alb_access_logs    = true
  log_bucket_retention_days = 365

  dns_provider      = "route53"
  route53_zone_name = "example.com"
  alb_ingress_cidrs = ["203.0.113.0/24"]
  enable_waf        = true

  kms_deletion_window_days    = 30
  secret_recovery_window_days = 30

  ecr_image_retention_count = 30
  log_retention_days        = 30
  alarm_email_addresses     = ["alerts@example.com"]
  pre_deploy_snapshot       = true

  monthly_budget_usd  = 600
  budget_alert_emails = ["billing@example.com"]

  owner       = "test"
  cost_center = "test"
}

run "safe_production_config_plans" {
  command = plan
}

run "rejects_dev_environment_in_prod_root" {
  command = plan

  variables {
    environment = "dev"
  }

  expect_failures = [terraform_data.environment_check]
}

run "rejects_single_az_rds" {
  command = plan

  variables {
    rds_multi_az = false
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_rds_without_deletion_protection" {
  command = plan

  variables {
    rds_deletion_protection = false
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_skipping_final_snapshot" {
  command = plan

  variables {
    rds_skip_final_snapshot = true
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_short_backup_retention" {
  command = plan

  variables {
    rds_backup_retention_days = 3
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_mutable_image_tag" {
  command = plan

  variables {
    metabase_image = "111111111111.dkr.ecr.ap-northeast-1.amazonaws.com/metabase-prod:v0.66.1"
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_docker_hub_image" {
  command = plan

  variables {
    metabase_image = "metabase/metabase@sha256:0000000000000000000000000000000000000000000000000000000000000000"
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_dev_repository_digest" {
  command = plan

  variables {
    metabase_image = "111111111111.dkr.ecr.ap-northeast-1.amazonaws.com/metabase-dev@sha256:0000000000000000000000000000000000000000000000000000000000000000"
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_single_task" {
  command = plan

  variables {
    ecs_desired_count = 1
    ecs_min_capacity  = 1
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_ecs_exec" {
  command = plan

  variables {
    enable_ecs_exec = true
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_missing_waf" {
  command = plan

  variables {
    enable_waf = false
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_single_nat" {
  command = plan

  variables {
    nat_gateway_mode = "single"
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_empty_allowlist" {
  command = plan

  variables {
    alb_ingress_cidrs = []
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_unapproved_public_ingress" {
  command = plan

  variables {
    alb_ingress_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.alb_ingress_cidrs]
}

run "allows_approved_public_ingress" {
  command = plan

  variables {
    alb_ingress_cidrs           = ["0.0.0.0/0"]
    allow_public_ingress        = true
    public_ingress_approval_ref = "CHG-0001"
  }
}

run "rejects_missing_access_logs" {
  command = plan

  variables {
    enable_alb_access_logs = false
  }

  expect_failures = [terraform_data.production_guardrails]
}

run "rejects_secret_in_extra_environment" {
  command = plan

  variables {
    metabase_extra_environment = { MB_EMAIL_SMTP_PASSWORD = "x" }
  }

  expect_failures = [var.metabase_extra_environment]
}

run "rejects_invalid_fargate_memory" {
  command = plan

  variables {
    ecs_cpu    = 2048
    ecs_memory = 2048
  }

  expect_failures = [var.ecs_memory]
}
