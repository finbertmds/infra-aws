mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-southeast-2a", "ap-southeast-2b", "ap-southeast-2c"] }
  }
  mock_data "aws_region" {
    defaults = { region = "ap-southeast-2" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

mock_provider "random" {}

variables {
  environment           = "dev"
  image_repository_url  = "123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/aip/app"
  initial_image_digest  = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
  llm_provider          = "bedrock"
  bedrock_model_id      = "au.anthropic.claude-haiku-4-5-20251001-v1:0"
  bedrock_resource_arns = ["arn:aws:bedrock:ap-southeast-2::foundation-model/anthropic.claude-haiku-4-5-20251001-v1:0"]
  demo_auth             = true
}

run "dev_profile_plans" {
  command = plan
  assert {
    condition     = toset(keys(output.service_names)) == toset(["api", "worker"])
    error_message = "dev runs the API and the reports worker; catalog/tracking are opt-in"
  }
  assert {
    condition     = toset(keys(output.task_definition_families)) == toset(["api", "worker", "run-task", "migrate", "bootstrap-db"])
    error_message = "one task definition per workload of the shared image"
  }
}

run "first_apply_without_services" {
  command = plan
  variables {
    create_services = false
  }
  assert {
    condition     = length(output.service_names) == 0 && length(output.task_definition_families) == 5
    error_message = "bootstrap apply creates task definitions but no services"
  }
}

run "prod_requires_safe_profile" {
  command = plan
  variables {
    environment = "prod"
  }
  expect_failures = [terraform_data.guards]
}

run "prod_profile_plans" {
  command = plan
  variables {
    environment         = "prod"
    demo_auth           = false
    nat_mode            = "per_az"
    deletion_protection = true
    api                 = { min_count = 2, max_count = 6 }
    db                  = { multi_az = true, final_snapshot = true }
    consumers = {
      worker   = { queue = "reports", command = ["worker", "--queue", "reports"] }
      catalog  = { queue = "catalog", command = ["catalog"] }
      tracking = { queue = "tracking", command = ["tracking"] }
    }
  }
  assert {
    condition     = toset(keys(output.service_names)) == toset(["api", "worker", "catalog", "tracking"])
    error_message = "consumers enabled by configuration become services"
  }
}

run "bedrock_needs_model" {
  command = plan
  variables {
    bedrock_model_id = ""
  }
  expect_failures = [terraform_data.guards]
}

run "mcp_not_public_with_demo_auth" {
  command = plan
  variables {
    expose_mcp = true
  }
  expect_failures = [terraform_data.guards]
}
