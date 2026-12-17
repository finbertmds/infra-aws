# Single machine-readable output consumed by scripts/lab.py.
# Contract: docs/architecture.md ("Contract lab_config"). Same shape as the
# TiDB/Dremio labs ("<role>-<index>" node keys, control_node, lifecycle).
output "lab_config" {
  description = "Configuration read by scripts/lab.py (terraform output -json lab_config)."
  value = {
    schema_version = 1
    account_id     = var.account_id
    region         = var.region
    name           = local.name
    airbyte_chart  = var.airbyte_chart_version
    abctl_version  = var.abctl_version
    control_node   = local.node_key
    nodes = {
      (local.node_key) = {
        role          = local.node_role
        instance_id   = aws_instance.airbyte.id
        private_ip    = aws_instance.airbyte.private_ip
        instance_type = var.instance_type
      }
    }
    ports                        = { web = var.airbyte_port }
    credentials_parameter_prefix = local.credentials_parameter_prefix
    lifecycle                    = local.lifecycle_config
  }
}
