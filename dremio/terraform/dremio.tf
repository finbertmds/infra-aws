# Dremio installation: one idempotent bootstrap script rendered twice.
#   - EC2 user data (first boot): installs Docker, mounts the data volume,
#     installs dremio.service and starts Dremio.
#   - SSM Command document "<name>-configure": the same script in "configure"
#     mode, run by `python3 scripts/lab.py configure` after a Terraform change
#     (image, memory, stop timeout) because user data only runs once.

locals {
  bootstrap_vars = {
    node_key        = local.node_key
    mount_point     = local.data_mount_point
    dremio_image    = var.dremio_image
    heap_mb         = var.dremio_memory == null ? "" : tostring(var.dremio_memory.heap_mb)
    direct_mb       = var.dremio_memory == null ? "" : tostring(var.dremio_memory.direct_mb)
    stop_timeout    = tostring(var.dremio_stop_timeout_seconds)
    guard_minutes   = var.first_boot_guard ? tostring(var.session_duration_minutes) : "0"
    run_script      = trimspace(file("${path.module}/../scripts/remote/dremio-lab-run.sh"))
    services_script = trimspace(file("${path.module}/../scripts/remote/dremio-lab-services.sh"))
  }

  bootstrap_user_data = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "first-boot" }))
  bootstrap_configure = templatefile("${path.module}/templates/bootstrap.sh.tftpl", merge(local.bootstrap_vars, { mode = "configure" }))

  configure_document_name = "${local.name}-configure"

  # The SSM agent runs runCommand through /bin/sh; ship the bash script base64
  # encoded and run it explicitly with bash so its shebang and bash features hold.
  configure_command = join(" ", [
    "set -e;",
    "script=$(mktemp /run/dremio-lab-configure.XXXXXX);",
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
    description   = "Apply the Terraform-managed Dremio lab configuration (idempotent bootstrap, configure mode). Restarts Dremio only if its configuration changed."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "ConfigureDremioLab"
      inputs = {
        timeoutSeconds = "1800"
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
