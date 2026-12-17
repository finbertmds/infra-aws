# Single machine-readable output consumed by scripts/lab.py.
# Contract: docs/architecture.md ("Contract lab_config"). The node map keeps the
# TiDB lab shape ("<role>-<index>" keys, control_node) so the CLI can grow to
# separate executors without a schema change.
output "lab_config" {
  description = "Configuration read by scripts/lab.py (terraform output -json lab_config)."
  value = {
    schema_version = 1
    account_id     = var.account_id
    region         = var.region
    name           = local.name
    dremio_image   = var.dremio_image
    control_node   = local.node_key
    nodes = {
      (local.node_key) = {
        role          = local.node_role
        instance_id   = aws_instance.dremio.id
        private_ip    = aws_instance.dremio.private_ip
        instance_type = var.instance_type
      }
    }
    ports     = local.dremio_ports
    lifecycle = local.lifecycle_config
  }
}
