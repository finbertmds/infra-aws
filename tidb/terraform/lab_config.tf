# Single machine-readable output consumed by scripts/lab.py.
# Contract: docs/contract.md ("Output lab_config").
output "lab_config" {
  description = "Configuration read by scripts/lab.py (terraform output -json lab_config)."
  value = {
    schema_version    = 1
    account_id        = var.account_id
    region            = var.region
    name              = local.name
    tidb_version      = var.tidb_version
    tiup_cluster_name = local.tiup_cluster_name
    control_node      = local.control_node_key
    nodes = {
      for key, node in local.nodes : key => {
        role          = node.role
        instance_id   = aws_instance.node[key].id
        private_ip    = aws_instance.node[key].private_ip
        instance_type = node.instance_type
      }
    }
    topology_yaml = local.topology_yaml
    lifecycle     = local.lifecycle_config
  }
}
