# Offline tests for the Airbyte bootstrap rendering, Helm values, lifecycle and the
# lab_config contract (mock provider).
# Run from airbyte/terraform: terraform init -backend=false && terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-northeast-1a"]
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
      memory_size             = 16384
      default_vcpus           = 4
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "bootstrap_and_values" {
  command = apply

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "MODE=\"first-boot\"") &&
      strcontains(local.bootstrap_configure, "MODE=\"configure\"") &&
      strcontains(local.bootstrap_user_data, "CHART_VERSION=\"2.1.1\"") &&
      strcontains(local.bootstrap_user_data, "ABCTL_VERSION=\"v0.30.4\"") &&
      strcontains(local.bootstrap_user_data, "ABCTL_SHA256=\"bcd46d55d5e515fc2ccc92cd67d493825640c2977fb2d3dd81a5c965ef545534\"") &&
      strcontains(local.bootstrap_user_data, "GUARD_MINUTES=\"240\"") &&
      strcontains(local.bootstrap_user_data, "INGRESS_HOST=\"\"")
    )
    error_message = "Bootstrap must carry mode, pinned chart, pinned and checksummed abctl and the first-boot guard."
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "sha256sum -c") &&
      strcontains(local.bootstrap_user_data, "\"data-root\": \"$MOUNT_POINT/docker\"") &&
      strcontains(local.bootstrap_user_data, "RequiresMountsFor=$MOUNT_POINT") &&
      strcontains(local.bootstrap_user_data, "if ! blkid -o value -s TYPE \"$data_disk\"")
    )
    error_message = "Bootstrap must verify abctl, put Docker data-root on the data volume, require the mount and never reformat."
  }

  assert {
    condition = (
      yamldecode(local.bootstrap_vars.values_yaml).global.storage.type == "s3" &&
      yamldecode(local.bootstrap_vars.values_yaml).global.storage.s3.authenticationType == "instanceProfile" &&
      yamldecode(local.bootstrap_vars.values_yaml).global.storage.s3.region == "ap-northeast-1" &&
      yamldecode(local.bootstrap_vars.values_yaml).global.storage.bucket.log == aws_s3_bucket.lab["state_logs"].bucket &&
      yamldecode(local.bootstrap_vars.values_yaml).global.storage.bucket.state == aws_s3_bucket.lab["state_logs"].bucket &&
      yamldecode(local.bootstrap_vars.values_yaml).global.auth.enabled == true &&
      yamldecode(local.bootstrap_vars.values_yaml).worker.maxSyncWorkers == "2"
    )
    error_message = "Helm values must use S3 storage with instanceProfile auth, keep auth enabled and cap sync workers."
  }

  assert {
    condition     = !strcontains(local.bootstrap_vars.values_yaml, "accessKeyId") && !strcontains(lower(local.bootstrap_user_data), "secretaccesskey")
    error_message = "No static AWS key may appear in values or user data."
  }

  assert {
    condition     = length(base64gzip(local.bootstrap_user_data)) < 16384
    error_message = "Compressed user data must stay below the 16 KiB EC2 limit."
  }

  assert {
    condition = (
      aws_ssm_document.configure.document_type == "Command" &&
      strcontains(jsondecode(aws_ssm_document.configure.content).mainSteps[0].inputs.runCommand[0], base64encode(local.bootstrap_configure))
    )
    error_message = "The configure document must run the configure-mode bootstrap."
  }
}

run "admin_email_and_values_defaults" {
  command = apply

  variables {
    admin_email = "admin@example.com"
  }

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "ADMIN_EMAIL=\"admin@example.com\"") &&
      strcontains(local.bootstrap_configure, "ADMIN_EMAIL=\"admin@example.com\"")
    )
    error_message = "admin_email must reach the node on first boot and through lab.py configure."
  }

  assert {
    condition = (
      !can(yamldecode(local.bootstrap_vars.values_yaml).global.airbyteUrl) &&
      !can(yamldecode(local.bootstrap_vars.values_yaml).global.auth.security)
    )
    error_message = "Without public HTTPS, abctl defaults (localhost URL, insecure cookies) must stay in force."
  }
}

run "basic_auth_popup_is_disabled" {
  command = plan

  assert {
    condition     = yamldecode(local.bootstrap_vars.values_yaml).server.env_vars.MICRONAUT_SECURITY_BASIC_AUTH_ENABLED == "false"
    error_message = "Airbyte 2.1 must not offer HTTP Basic: a browser popup login breaks the UI (airbytehq/airbyte#76834)."
  }
}

run "auth_can_be_disabled_behind_the_tunnel" {
  command = plan

  variables {
    auth_enabled = false
  }

  assert {
    condition     = yamldecode(local.bootstrap_vars.values_yaml).global.auth.enabled == false
    error_message = "auth_enabled = false must reach the Helm values."
  }
}

run "local_minio_storage" {
  command = apply

  variables {
    use_s3_storage   = false
    max_sync_workers = 3
  }

  assert {
    condition = (
      !can(yamldecode(local.bootstrap_vars.values_yaml).global.storage) &&
      yamldecode(local.bootstrap_vars.values_yaml).minio.image.repository == "airbyte/minio" &&
      yamldecode(local.bootstrap_vars.values_yaml).worker.maxSyncWorkers == "3"
    )
    error_message = "Without S3 storage the bundled MinIO must use the airbyte/minio image (docs, before 2.3)."
  }
}

run "lifecycle_and_operator_policy" {
  command = apply

  assert {
    condition = (
      aws_ssm_document.stop.name == "airbyte-lab-stop" &&
      strcontains(local.stop_document_rendered, "/usr/local/bin/airbyte-lab-services stop --timeout 600") &&
      strcontains(local.stop_document_rendered, "/airbyte-lab/airbyte-lab/session")
    )
    error_message = "Stop automation must stop Airbyte with the 600 s timeout and check the session."
  }

  assert {
    condition     = strcontains(aws_iam_role_policy.stop_automation.policy, "aws:ResourceTag/AirbyteLabCluster") && !strcontains(aws_iam_role_policy.stop_automation.policy, "ec2:StartInstances")
    error_message = "Automation role may only stop instances with the Airbyte lab tag."
  }

  assert {
    condition = (
      one([for st in jsondecode(output.operator_policy_json).Statement : st.Resource if st.Sid == "ReadAirbyteCredentials"]) == "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/*" &&
      alltrue([for st in jsondecode(output.operator_policy_json).Statement : st.Resource != "*" if contains(flatten([st.Action]), "ssm:SendCommand")])
    )
    error_message = "Operators read only the Airbyte credentials path; SendCommand is never on *."
  }

  assert {
    condition = (
      output.lab_config.control_node == "airbyte-1" && output.lab_config.ports.web == 8000 &&
      output.lab_config.airbyte_chart == "2.1.1" && output.lab_config.abctl_version == "v0.30.4" &&
      output.lab_config.lifecycle.session_parameter_name == "/airbyte-lab/airbyte-lab/session" &&
      output.lab_config.lifecycle.configure_document_name == "airbyte-lab-configure"
    )
    error_message = "lab_config does not match the contract used by scripts/airbytelab."
  }
}

run "stop_timeout_must_cover_drain_and_node_stop" {
  command = plan

  variables {
    service_stop_timeout_seconds = 200
    sync_drain_seconds           = 120
    airbyte_stop_timeout_seconds = 180
  }

  expect_failures = [aws_ssm_document.stop]
}
