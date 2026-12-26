# Airflow installation: one idempotent bootstrap rendered twice (pattern of the
# Dremio/Airbyte labs):
#   - EC2 user data (first boot): Docker (data-root on the data volume), Compose
#     plugin (checksum verified), Compose stack, image build context, systemd
#     units airflow-lab.service and airflow-lab-dag-sync.timer.
#   - SSM Command document "<name>-configure": the same script in configure
#     mode, run by `python3 scripts/lab.py configure` after a Terraform change.

locals {
  requirements = join("\n", var.extra_pip_requirements)
  dockerfile   = trimspace(file("${path.module}/../scripts/remote/Dockerfile"))

  # Local image tag changes whenever the base image, the requirements or the
  # Dockerfile change, so the node rebuilds exactly then.
  image_tag = "airflow-lab:${var.airflow_version}-${substr(sha256(join("|", [var.airflow_image, local.requirements, local.dockerfile, local.constraints_url])), 0, 12)}"

  compose_env = join("\n", [
    "# Managed by Terraform (airflow lab). Read by docker compose and airflow-lab-services; no secrets.",
    "AIRFLOW_LAB_DATA=${local.data_mount_point}",
    "AIRFLOW_LAB_IMAGE=${local.image_tag}",
    "AIRFLOW_LAB_BASE_IMAGE=${var.airflow_image}",
    "AIRFLOW_LAB_VERSION=${var.airflow_version}",
    "AIRFLOW_LAB_CONSTRAINTS_URL=${local.constraints_url}",
    "AIRFLOW_LAB_POSTGRES_IMAGE=${var.postgres_image}",
    "AIRFLOW_LAB_REDIS_IMAGE=${var.redis_image}",
    "AIRFLOW_LAB_SECRETS_ENV=${local.data_mount_point}/secrets/airflow.env",
    "AIRFLOW_LAB_POSTGRES_ENV=${local.data_mount_point}/secrets/postgres.env",
    "AIRFLOW_LAB_PARALLELISM=${var.parallelism}",
    "AIRFLOW_LAB_WORKER_CONCURRENCY=${var.celery_worker_concurrency}",
    "AIRFLOW_LAB_REMOTE_LOGGING=${var.remote_logging ? "true" : "false"}",
    "AIRFLOW_LAB_REMOTE_BASE_LOG_FOLDER=s3://${aws_s3_bucket.lab["logs"].bucket}/logs",
    "AIRFLOW_LAB_REGION=${var.region}",
    "AIRFLOW_LAB_STOP_TIMEOUT=${var.airflow_stop_timeout_seconds}",
    "AIRFLOW_LAB_TASK_DRAIN=${var.task_drain_seconds}",
    "AIRFLOW_LAB_SECRETS_PREFIX=${local.secrets_parameter_prefix}",
    "AIRFLOW_LAB_DAGS_BUCKET=${aws_s3_bucket.lab["dags"].bucket}",
    "AIRFLOW_LAB_WEB_BIND=${var.enable_public_https ? "0.0.0.0" : "127.0.0.1"}",
    "AIRFLOW_LAB_FORWARDED_ALLOW_IPS=${var.enable_public_https ? "*" : "127.0.0.1"}",
    "AIRFLOW_LAB_BASE_URL=${var.enable_public_https ? "https://${var.https_domain_name}" : ""}",
    "AIRFLOW_LAB_AIRBYTE_API_URL=${var.airbyte_api_url == null ? "" : var.airbyte_api_url}",
    "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_ROLE_ARN=${var.airbyte_credentials_role_arn == null ? "" : var.airbyte_credentials_role_arn}",
    "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX=${var.airbyte_credentials_parameter_prefix == null ? "" : var.airbyte_credentials_parameter_prefix}",
  ])

  bootstrap_vars = {
    node_key        = local.node_key
    mount_point     = local.data_mount_point
    compose_version = var.compose_version
    compose_sha256  = var.compose_sha256
    guard_minutes   = var.first_boot_guard ? tostring(var.session_duration_minutes) : "0"
    task_drain      = tostring(var.task_drain_seconds)
    stop_timeout    = tostring(var.airflow_stop_timeout_seconds)
    compose_yaml    = trimspace(file("${path.module}/../scripts/remote/docker-compose.yaml"))
    compose_env     = local.compose_env
    dockerfile      = local.dockerfile
    requirements    = local.requirements
    services_script = trimspace(file("${path.module}/../scripts/remote/airflow-lab-services.sh"))
  }

  bootstrap_user_data = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "first-boot" }))
  bootstrap_configure = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "configure" }))

  configure_document_name = "${local.name}-configure"

  configure_command = join(" ", [
    "set -e;",
    "script=$(mktemp /run/airflow-lab-configure.XXXXXX);",
    "trap 'rm -f \"$script\"' EXIT;",
    "echo '${base64encode(local.bootstrap_configure)}' | base64 -d > \"$script\";",
    "bash \"$script\"",
  ])
}

resource "aws_ssm_document" "configure" {
  name            = local.configure_document_name
  document_type   = "Command"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Apply the Terraform-managed Airflow lab configuration (idempotent bootstrap, configure mode). Rebuilds the image and recreates containers only when they changed."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "ConfigureAirflowLab"
      inputs = {
        timeoutSeconds = "3600"
        runCommand     = [local.configure_command]
      }
    }]
  })

  tags = {
    Name = local.configure_document_name
  }

  lifecycle {
    precondition {
      condition     = length(local.configure_command) < 60000
      error_message = "Rendered bootstrap is too large for an SSM document (64 KB limit)."
    }
  }
}
