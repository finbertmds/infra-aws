# Offline plan tests with a mocked AWS provider (no credentials, nothing created).
#   cd infra/modules/platform; terraform init; terraform test
# Requires dist/*.whl (scripts/package-library.sh, or .ps1 on Windows) because the Glue jobs check for them.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" } # placeholder, not a real account
  }
  mock_data "aws_region" {
    defaults = { region = "ap-northeast-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_vpc" {
    defaults = { cidr_block = "10.40.0.0/16" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:ap-northeast-1:000000000000:key/mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-bucket" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-northeast-1:000000000000:mock" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:ap-northeast-1:000000000000:mock" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-northeast-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_sfn_state_machine" {
    defaults = { arn = "arn:aws:states:ap-northeast-1:000000000000:stateMachine:mock" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-1:000000000000:secret:mock" }
  }
}

variables {
  project     = "dataint"
  environment = "dev"
  repo_root   = "../../.."
  create_vpc  = true
}

run "jobs_and_triggers_are_derived_from_dataset_configs" {
  command = plan

  assert {
    condition     = toset(keys(module.glue.job_names)) == toset(["ms_line_col", "ms_calendar_tenpo", "customer_ri", "pos_transaction"])
    error_message = "one Glue job per dataset config"
  }

  assert {
    condition     = module.glue.job_names["ms_line_col"] == "dataint-dev-ms-line-col"
    error_message = "naming convention <project>-<env>-<dataset>"
  }

  assert {
    condition     = length(module.orchestration.event_rule_names) == 3
    error_message = "3 event-driven datasets"
  }

  assert {
    condition     = length(module.orchestration.schedule_names) == 1
    error_message = "pos_transaction is schedule-driven"
  }

  assert {
    condition     = output.name_prefix == "dataint-dev"
    error_message = "name prefix <project>-<env> (bucket ids are only known after apply)"
  }
}

run "dataset_can_be_disabled_per_environment" {
  command = plan

  variables {
    dataset_overrides = {
      pos_transaction = { enabled = false }
    }
  }

  assert {
    condition     = !contains(keys(module.glue.job_names), "pos_transaction")
    error_message = "disabled dataset must not get a job"
  }

  assert {
    condition     = length(module.orchestration.schedule_names) == 0
    error_message = "no schedule without pos_transaction"
  }
}

run "existing_vpc_without_nat" {
  command = plan

  variables {
    create_vpc               = false
    existing_vpc_id          = "vpc-00000000"
    existing_subnet_ids      = ["subnet-00000001", "subnet-00000002"]
    existing_route_table_ids = ["rtb-00000000"]
  }

  assert {
    condition     = output.vpc_id == "vpc-00000000"
    error_message = "existing VPC is used"
  }
}

run "tls_is_on_by_default" {
  command = plan

  assert {
    condition     = alltrue([for v in values(module.glue.tidb_tls_arguments) : v == null])
    error_message = "without tidb_tls = false no job may get --TIDB_TLS"
  }
}

run "tls_can_be_disabled_in_dev" {
  command = plan

  variables {
    tidb_tls = false
  }

  assert {
    condition     = length(module.glue.tidb_tls_arguments) == 4 && alltrue([for v in values(module.glue.tidb_tls_arguments) : v == "false"])
    error_message = "every job must get --TIDB_TLS=false"
  }
}

run "tls_cannot_be_disabled_in_stg" {
  command = plan

  variables {
    environment = "stg"
    tidb_tls    = false
  }

  expect_failures = [var.tidb_tls]
}

run "tls_cannot_be_disabled_in_prd" {
  command = plan

  variables {
    environment = "prd"
    tidb_tls    = false
  }

  expect_failures = [var.tidb_tls]
}
