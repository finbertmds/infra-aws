# Offline tests for the Dremio bootstrap rendering, lifecycle resources and the
# lab_config contract (mock provider, no AWS credentials).
# Run from dremio/terraform: terraform init -backend=false && terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-southeast-2a", "ap-southeast-2b"]
    }
  }

  override_data {
    target = data.aws_ssm_parameter.al2023_ami
    values = {
      value          = "ami-0123456789abcdef0"
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 65536
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "bootstrap_rendering" {
  command = apply

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "MODE=\"first-boot\"") &&
      strcontains(local.bootstrap_configure, "MODE=\"configure\"")
    )
    error_message = "User data must run the bootstrap in first-boot mode, the SSM document in configure mode."
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "DREMIO_IMAGE=\"dremio/dremio-oss:26.0.5@sha256:b030b5dbffe2c789de51543763551c6b1fb6737c1030172a3a2d3b83c031588a\"") &&
      strcontains(local.bootstrap_user_data, "MOUNT_POINT=\"/dremio-data\"") &&
      strcontains(local.bootstrap_user_data, "HEAP_MB=\"\"") && strcontains(local.bootstrap_user_data, "DIRECT_MB=\"\"") &&
      strcontains(local.bootstrap_user_data, "GUARD_MINUTES=\"240\"") &&
      strcontains(local.bootstrap_user_data, "STOP_TIMEOUT=\"120\"")
    )
    error_message = "Bootstrap must carry the pinned image, mount point, auto memory, 240-minute first-boot guard and stop timeout."
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "dremio-lab-run: ExecStart of dremio.service") &&
      strcontains(local.bootstrap_user_data, "dremio-lab-services: start/stop/status/health") &&
      strcontains(local.bootstrap_user_data, "RequiresMountsFor=$MOUNT_POINT")
    )
    error_message = "Bootstrap must embed both remote scripts and make dremio.service require the data mount."
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "if ! blkid -o value -s TYPE \"$data_disk\"") &&
      !strcontains(local.bootstrap_user_data, "mkfs.xfs -f")
    )
    error_message = "Bootstrap must format the data disk only when it has no filesystem, never forcibly."
  }

  assert {
    condition     = !strcontains(lower(local.bootstrap_user_data), "password") && !strcontains(lower(local.bootstrap_user_data), "secret_access_key")
    error_message = "Bootstrap must not contain credentials."
  }

  assert {
    condition     = length(local.bootstrap_user_data) < 60000 && length(base64gzip(local.bootstrap_user_data)) < 16384
    error_message = "Compressed user data must stay below the 16 KiB EC2 limit."
  }

  assert {
    condition     = aws_instance.dremio.user_data_base64 == base64gzip(local.bootstrap_user_data)
    error_message = "Instance user data must be the gzip'ed first-boot bootstrap."
  }

  assert {
    condition = (
      aws_ssm_document.configure.document_type == "Command" &&
      jsondecode(aws_ssm_document.configure.content).mainSteps[0].action == "aws:runShellScript" &&
      strcontains(jsondecode(aws_ssm_document.configure.content).mainSteps[0].inputs.runCommand[0], base64encode(local.bootstrap_configure)) &&
      strcontains(local.configure_command, "| base64 -d >") && endswith(local.configure_command, "bash \"$script\"")
    )
    error_message = "The configure SSM document must decode and run the configure-mode bootstrap with bash."
  }
}

run "fixed_memory_and_no_guard" {
  command = apply

  variables {
    dremio_memory    = { heap_mb = 8192, direct_mb = 40960 }
    first_boot_guard = false
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "HEAP_MB=\"8192\"") &&
      strcontains(local.bootstrap_user_data, "DIRECT_MB=\"40960\"") &&
      strcontains(local.bootstrap_user_data, "GUARD_MINUTES=\"0\"")
    )
    error_message = "Fixed memory must reach the bootstrap; first_boot_guard=false must disable the guard."
  }
}

run "lifecycle_defaults" {
  command = apply

  assert {
    condition     = var.session_duration_minutes == 240 && local.lifecycle_config.service_stop_timeout_seconds == 300
    error_message = "Default session must be 240 minutes with a 300 s service stop timeout."
  }

  assert {
    condition     = aws_ssm_document.stop.document_type == "Automation" && aws_ssm_document.stop.document_format == "YAML" && aws_ssm_document.stop.name == "dremio-lab-stop"
    error_message = "Stop document must be the YAML Automation document dremio-lab-stop."
  }

  assert {
    condition = (
      strcontains(local.stop_document_rendered, "/dremio-lab/dremio-lab/session") &&
      strcontains(local.stop_document_rendered, "/usr/local/bin/dremio-lab-services stop --timeout 300") &&
      strcontains(local.stop_document_rendered, aws_instance.dremio.id) &&
      strcontains(local.stop_document_rendered, "DesiredState: stopped")
    )
    error_message = "Rendered stop document must check the session, stop Dremio with the timeout and stop the instance."
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.stop_automation.policy, "ec2:StartInstances") && strcontains(aws_iam_role_policy.stop_automation.policy, "aws:ResourceTag/DremioLabCluster")
    error_message = "Automation role may only stop instances carrying the lab tag."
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
    condition     = aws_scheduler_schedule_group.sessions.name == "dremio-lab-sessions"
    error_message = "Schedule group name changed unexpectedly."
  }
}

run "operator_policy_is_scoped" {
  command = apply

  assert {
    condition     = jsondecode(output.operator_policy_json).Version == "2012-10-17"
    error_message = "operator_policy_json must be a valid IAM policy document."
  }

  assert {
    condition = contains(
      one([for st in jsondecode(output.operator_policy_json).Statement : st.Resource if st.Sid == "RunCommandsOnNode"]),
      "arn:aws:ssm:ap-southeast-2:123456789012:document/dremio-lab-configure"
    )
    error_message = "Operators must be allowed to run the configure document."
  }

  assert {
    condition = alltrue([for st in jsondecode(output.operator_policy_json).Statement :
      st.Resource != "*" if contains(flatten([st.Action]), "ssm:SendCommand") || contains(flatten([st.Action]), "ssm:StartSession") || contains(flatten([st.Action]), "ec2:StartInstances")
    ])
    error_message = "SendCommand, StartSession and StartInstances must never be granted on *."
  }

  assert {
    condition     = one([for st in jsondecode(output.operator_policy_json).Statement : st.Condition if st.Sid == "StartStopLabInstance"])["StringEquals"]["aws:ResourceTag/DremioLabCluster"] == "dremio-lab"
    error_message = "Operators may start/stop only instances with the lab tag."
  }
}

run "lab_config_contract" {
  command = apply

  assert {
    condition = alltrue([for k in ["schema_version", "account_id", "region", "name", "dremio_image", "control_node", "nodes", "ports", "lifecycle"] :
    contains(keys(output.lab_config), k)])
    error_message = "lab_config is missing a key required by scripts/dremiolab/common.py."
  }

  assert {
    condition = (
      output.lab_config.schema_version == 1 && output.lab_config.control_node == "dremio-1" &&
      output.lab_config.nodes["dremio-1"].instance_id == aws_instance.dremio.id &&
      output.lab_config.ports.web == 9047 && output.lab_config.ports.jdbc == 31010 && output.lab_config.ports.flight == 32010
    )
    error_message = "lab_config node map or ports are wrong."
  }

  assert {
    condition = alltrue([for k in ["session_duration_minutes", "service_stop_timeout_seconds", "stop_document_name", "configure_document_name", "schedule_group_name", "schedule_name_prefix", "scheduler_target_arn", "scheduler_role_arn", "automation_role_arn", "session_parameter_name", "lock_parameter_name", "lock_ttl_seconds"] :
    contains(keys(output.lab_config.lifecycle), k)])
    error_message = "lab_config.lifecycle is missing a key used by scripts/dremiolab/lifecycle.py."
  }

  assert {
    condition     = output.lab_config.lifecycle.session_parameter_name == "/dremio-lab/dremio-lab/session" && output.lab_config.lifecycle.lock_parameter_name == "/dremio-lab/dremio-lab/lock"
    error_message = "Session/lock parameter names must not collide with the TiDB lab (/tidb-lab/...)."
  }
}

run "short_session_custom_name" {
  command = apply

  variables {
    name                     = "dremio-poc"
    session_duration_minutes = 30
  }

  assert {
    condition = (
      local.lifecycle_config.session_duration_minutes == 30 &&
      strcontains(local.bootstrap_user_data, "GUARD_MINUTES=\"30\"") &&
      aws_ssm_document.stop.name == "dremio-poc-stop" &&
      aws_ssm_document.configure.name == "dremio-poc-configure"
    )
    error_message = "Session length and name prefix must flow into the guard, documents and lifecycle config."
  }
}

run "stop_timeout_must_exceed_dremio_timeout" {
  command = plan

  variables {
    service_stop_timeout_seconds = 100
    dremio_stop_timeout_seconds  = 120
  }

  expect_failures = [aws_ssm_document.stop]
}
