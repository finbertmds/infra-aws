# Airbyte installation: one idempotent bootstrap script rendered twice (same
# pattern as the Dremio lab):
#   - EC2 user data (first boot): Docker with data-root on the data volume, abctl
#     (checksum verified), values.yaml, systemd unit airbyte-lab.service, then
#     `abctl local install` in the background unit.
#   - SSM Command document "<name>-configure": the same script in configure mode,
#     run by `python3 scripts/lab.py configure` after a Terraform change.

locals {
  # Helm values passed to `abctl local install --values` (chart V2 keys, read
  # from the airbyte 2.1.1 chart values.yaml and the Airbyte storage docs).
  airbyte_values = merge(
    {
      global = merge(
        {
          edition = "community"
          auth    = { enabled = true }
        },
        var.use_s3_storage ? {
          storage = {
            type = "s3"
            bucket = {
              log             = aws_s3_bucket.lab["state_logs"].bucket
              state           = aws_s3_bucket.lab["state_logs"].bucket
              workloadOutput  = aws_s3_bucket.lab["state_logs"].bucket
              auditLogging    = aws_s3_bucket.lab["state_logs"].bucket
              activityPayload = aws_s3_bucket.lab["state_logs"].bucket
            }
            s3 = {
              region             = var.region
              authenticationType = "instanceProfile"
            }
          }
          } : {
          # Bundled MinIO: the 2.1.x chart still points at minio/minio; the Airbyte
          # docs tell installs before 2.3 to use the airbyte/minio repository.
        },
      )
      worker = {
        maxSyncWorkers = tostring(var.max_sync_workers)
      }
    },
    var.use_s3_storage ? {} : { minio = { image = { repository = "airbyte/minio" } } },
  )

  bootstrap_vars = {
    node_key           = local.node_key
    mount_point        = local.data_mount_point
    region             = var.region
    abctl_version      = var.abctl_version
    abctl_sha256       = var.abctl_sha256
    chart_version      = var.airbyte_chart_version
    airbyte_port       = tostring(var.airbyte_port)
    ingress_host       = var.airbyte_ingress_host == null ? "" : var.airbyte_ingress_host
    low_resource_mode  = var.low_resource_mode ? "true" : "false"
    sync_drain_seconds = tostring(var.sync_drain_seconds)
    stop_timeout       = tostring(var.airbyte_stop_timeout_seconds)
    credentials_prefix = local.credentials_parameter_prefix
    guard_minutes      = var.first_boot_guard ? tostring(var.session_duration_minutes) : "0"
    values_yaml        = yamlencode(local.airbyte_values)
    services_script    = trimspace(file("${path.module}/../scripts/remote/airbyte-lab-services.sh"))
  }

  bootstrap_user_data = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "first-boot" }))
  bootstrap_configure = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "configure" }))

  configure_document_name = "${local.name}-configure"

  # The SSM agent runs runCommand through /bin/sh; ship the bash script base64
  # encoded and run it explicitly with bash.
  configure_command = join(" ", [
    "set -e;",
    "script=$(mktemp /run/airbyte-lab-configure.XXXXXX);",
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
    description   = "Apply the Terraform-managed Airbyte lab configuration (idempotent bootstrap, configure mode). Re-runs abctl local install only if the version or values changed."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "ConfigureAirbyteLab"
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
