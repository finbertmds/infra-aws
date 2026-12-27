# Offline tests for lifecycle.tf (no AWS credentials needed).
# Run from tidb/terraform: terraform init -backend=false && terraform test

mock_provider "cloudflare" {}
mock_provider "aws" {}

override_data {
  target = data.aws_availability_zones.available
  values = {
    names = ["ap-northeast-1a", "ap-northeast-1b", "ap-northeast-1c"]
  }
}

override_data {
  target = data.aws_ssm_parameter.ubuntu_ami
  values = {
    insecure_value = "ami-0123456789abcdef0"
    value          = "ami-0123456789abcdef0"
  }
}

variables {
  account_id = "123456789012"
  region     = "ap-northeast-1"
}

run "lifecycle_defaults" {
  command = apply

  assert {
    condition     = var.session_duration_minutes == 240
    error_message = "Default session must be 240 minutes (4 hours)."
  }

  assert {
    condition     = local.lifecycle_config.session_duration_minutes == 240 && local.lifecycle_config.service_stop_timeout_seconds == 600
    error_message = "lifecycle_config must expose the default durations."
  }

  assert {
    condition     = aws_ssm_document.stop_cluster.document_type == "Automation" && aws_ssm_document.stop_cluster.document_format == "YAML"
    error_message = "Stop document must be a YAML Automation document."
  }

  assert {
    condition = alltrue([
      for key in ["session_duration_minutes", "service_stop_timeout_seconds", "stop_document_name", "schedule_group_name", "scheduler_role_arn", "automation_role_arn", "session_parameter_name", "lock_parameter_name"] :
      contains(keys(local.lifecycle_config), key)
    ])
    error_message = "lifecycle_config is missing a key required by docs/contract.md."
  }

  assert {
    condition     = local.lifecycle_config.session_parameter_name == "/tidb-lab/tidb-lab/session" && local.lifecycle_config.lock_parameter_name == "/tidb-lab/tidb-lab/lock"
    error_message = "Session/lock parameter names changed unexpectedly."
  }

  assert {
    condition     = strcontains(local.stop_document_rendered, "/tidb-lab/tidb-lab/session") && strcontains(local.stop_document_rendered, "--step-timeout 120")
    error_message = "Rendered stop document must read the session parameter and pass the per-step service timeout."
  }

  assert {
    condition     = strcontains(aws_iam_role.scheduler.assume_role_policy, "scheduler.amazonaws.com") && strcontains(aws_iam_role.scheduler.assume_role_policy, "aws:SourceAccount")
    error_message = "Scheduler role must trust scheduler.amazonaws.com with an aws:SourceAccount condition."
  }

  assert {
    condition     = strcontains(aws_iam_role.stop_automation.assume_role_policy, "ssm.amazonaws.com") && strcontains(aws_iam_role.stop_automation.assume_role_policy, "123456789012")
    error_message = "Automation role must trust ssm.amazonaws.com scoped to the lab account."
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.stop_automation.policy, "ec2:StartInstances") && strcontains(aws_iam_role_policy.stop_automation.policy, "aws:ResourceTag/TidbLabCluster")
    error_message = "Automation role may only stop instances carrying the cluster tag."
  }

  assert {
    condition     = jsondecode(output.operator_policy_json).Version == "2012-10-17"
    error_message = "operator_policy_json must be a valid IAM policy document."
  }
}

run "stop_document_lists_every_instance" {
  command = apply

  assert {
    condition = alltrue([
      for key, inst in aws_instance.node : strcontains(aws_ssm_document.stop_cluster.content, inst.id)
    ])
    error_message = "Rendered stop document must contain every cluster instance id."
  }

  assert {
    condition     = length(aws_instance.node) == 3 && strcontains(aws_ssm_document.stop_cluster.content, aws_instance.node["tidb-1"].id)
    error_message = "Default topology should render three instances including the control node."
  }

  assert {
    condition = toset(one([
      for statement in jsondecode(output.operator_policy_json).Statement : statement.Resource
      if statement.Sid == "PortForwardToControlAndPDNodes"
    ])) == toset([aws_instance.node["tidb-1"].arn, aws_instance.node["pd-1"].arn, local.port_forward_doc_arn])
    error_message = "Operator port forwarding must target only the control node, PD, and the SSM forwarding document."
  }
}

run "rejects_zero_minute_session" {
  command = plan

  variables {
    session_duration_minutes = 0
  }

  expect_failures = [var.session_duration_minutes]
}

run "rejects_overlong_session" {
  command = plan

  variables {
    session_duration_minutes = 1000
  }

  expect_failures = [var.session_duration_minutes]
}

run "rejects_short_service_timeout" {
  command = plan

  variables {
    service_stop_timeout_seconds = 10
  }

  expect_failures = [var.service_stop_timeout_seconds]
}
