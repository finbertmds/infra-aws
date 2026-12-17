# Offline tests for the Airflow bootstrap rendering, node configuration,
# lifecycle and the lab_config contract (mock provider).

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-southeast-2a"]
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
      memory_size             = 8192
      default_vcpus           = 2
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "bootstrap_and_compose_configuration" {
  command = apply

  assert {
    condition = (
      strcontains(local.bootstrap_user_data, "MODE=\"first-boot\"") &&
      strcontains(local.bootstrap_configure, "MODE=\"configure\"") &&
      strcontains(local.bootstrap_user_data, "COMPOSE_VERSION=\"v5.8.1\"") &&
      strcontains(local.bootstrap_user_data, "sha256sum -c") &&
      strcontains(local.bootstrap_user_data, "\"data-root\": \"$MOUNT_POINT/docker\"") &&
      strcontains(local.bootstrap_user_data, "RequiresMountsFor=$MOUNT_POINT") &&
      strcontains(local.bootstrap_user_data, "airflow-lab-dag-sync.timer")
    )
    error_message = "Bootstrap must verify Compose, keep Docker on the data volume, require the mount and install the DAG sync timer."
  }

  assert {
    condition = (
      strcontains(local.compose_env, "AIRFLOW_LAB_BASE_IMAGE=apache/airflow:3.2.2-python3.12@sha256:bbe58e3204d550ab98dbf738a42c0e6663c455357ecd0e2d1440ef9cb6a75f00") &&
      strcontains(local.compose_env, "AIRFLOW_LAB_CONSTRAINTS_URL=https://raw.githubusercontent.com/apache/airflow/constraints-3.2.2/constraints-3.12.txt") &&
      strcontains(local.compose_env, "AIRFLOW_LAB_REMOTE_BASE_LOG_FOLDER=s3://airflow-lab-logs-123456789012-ap-southeast-2/logs") &&
      strcontains(local.compose_env, "AIRFLOW_LAB_DAGS_BUCKET=airflow-lab-dags-123456789012-ap-southeast-2") &&
      strcontains(local.compose_env, "AIRFLOW_LAB_AIRBYTE_API_URL=\n") &&
      endswith(local.compose_env, "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX=")
    )
    error_message = "Compose .env must pin the image and constraints, point to the buckets, and leave Airbyte empty by default."
  }

  assert {
    condition     = startswith(local.image_tag, "airflow-lab:3.2.2-") && length(local.image_tag) == length("airflow-lab:3.2.2-") + 12
    error_message = "Local image tag must be airflow-lab:<version>-<12 hex hash>."
  }

  assert {
    condition = (
      strcontains(local.requirements, "apache-airflow-providers-airbyte==5.4.2") &&
      strcontains(local.requirements, "apache-airflow-providers-amazon==9.29.0")
    )
    error_message = "Providers must be pinned to the 3.2.2 constraints versions."
  }

  assert {
    condition = (
      !can(regex("FERNET_KEY=[A-Za-z0-9_=-]{20,}", local.bootstrap_user_data)) &&
      !can(regex("PASSWORD=[A-Za-z0-9]{12,}", local.bootstrap_user_data)) &&
      !strcontains(local.compose_env, "PASSWORD") && !strcontains(local.compose_env, "SECRET=")
    )
    error_message = "No secret may be rendered into user data or the Compose .env."
  }

  assert {
    condition     = length(base64gzip(local.bootstrap_user_data)) < 16384
    error_message = "Compressed user data must stay below the 16 KiB EC2 limit."
  }

  assert {
    condition     = strcontains(jsondecode(aws_ssm_document.configure.content).mainSteps[0].inputs.runCommand[0], base64encode(local.bootstrap_configure))
    error_message = "The configure document must run the configure-mode bootstrap."
  }
}

run "image_tag_changes_with_requirements" {
  command = plan

  variables {
    extra_pip_requirements = ["apache-airflow-providers-airbyte==5.4.2"]
  }

  assert {
    condition     = local.image_tag != "airflow-lab:3.2.2-${substr(sha256(join("|", [var.airflow_image, "apache-airflow-providers-airbyte==5.4.2\napache-airflow-providers-amazon==9.29.0\napache-airflow-providers-mysql==6.6.0", local.dockerfile, local.constraints_url])), 0, 12)}"
    error_message = "Changing the requirements must change the image tag so the node rebuilds."
  }
}

run "lifecycle_and_operator_policy" {
  command = apply

  assert {
    condition = (
      aws_ssm_document.stop.name == "airflow-lab-stop" &&
      strcontains(local.stop_document_rendered, "/usr/local/bin/airflow-lab-services stop --timeout 600") &&
      strcontains(local.stop_document_rendered, "/airflow-lab/airflow-lab/session")
    )
    error_message = "Stop automation must stop Airflow with the 600 s timeout and check its session."
  }

  assert {
    condition     = strcontains(aws_iam_role_policy.stop_automation.policy, "aws:ResourceTag/AirflowLabCluster")
    error_message = "Automation role may only stop instances with the Airflow lab tag."
  }

  assert {
    condition     = one([for st in jsondecode(output.operator_policy_json).Statement : st.Resource if st.Sid == "ReadAirflowAdminPassword"]) == "arn:aws:ssm:ap-southeast-2:123456789012:parameter/airflow-lab/airflow-lab/secrets/admin-password"
    error_message = "Operators may read the admin password only (not the Fernet key or DB password)."
  }

  assert {
    condition = (
      output.lab_config.control_node == "airflow-1" && output.lab_config.ports.web == 8080 &&
      output.lab_config.airflow_version == "3.2.2" && output.lab_config.airflow_image == local.image_tag &&
      output.lab_config.lifecycle.lock_parameter_name == "/airflow-lab/airflow-lab/lock"
    )
    error_message = "lab_config does not match the contract used by scripts/airflowlab."
  }
}

run "stop_timeout_must_cover_ordered_shutdown" {
  command = plan

  variables {
    service_stop_timeout_seconds = 200
    task_drain_seconds           = 120
    airflow_stop_timeout_seconds = 60
  }

  expect_failures = [aws_ssm_document.stop]
}
