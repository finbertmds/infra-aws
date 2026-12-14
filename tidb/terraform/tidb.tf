# TiDB deployment inputs and the TiUP topology rendered from the EC2 nodes.
# Contract: docs/contract.md ("Do TiDB deployment cung cấp").
#
# Terraform only renders the topology. Creating an EC2 node does not add it to
# the cluster: run `python3 scripts/lab.py deploy` or `scale-out` afterwards.

variable "tidb_version" {
  description = "Pinned TiDB version deployed by TiUP (an LTS release, for example v8.5.0)."
  type        = string
  default     = "v8.5.0"
  nullable    = false

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.tidb_version))
    error_message = "tidb_version must look like v8.5.0."
  }
}

variable "enable_monitoring" {
  description = "Run TiUP-managed Prometheus, NgMonitoring, and Grafana on the existing control node."
  type        = bool
  default     = false
  nullable    = false
}

variable "pd_max_replicas" {
  description = <<-EOT
    PD replication.max-replicas written to the topology (1 for the single-TiKV lab).
    It must not exceed the number of TiKV nodes. Raising it on a deployed cluster also
    needs `pd-ctl config set max-replicas N`; see docs/operations-tidb.md.
  EOT
  type        = number
  default     = 1
  nullable    = false

  validation {
    condition     = var.pd_max_replicas >= 1 && var.pd_max_replicas <= 5 && floor(var.pd_max_replicas) == var.pd_max_replicas
    error_message = "pd_max_replicas must be a whole number from 1 to 5."
  }

  validation {
    condition     = var.pd_max_replicas <= length([for node in values(local.nodes) : node if node.role == "tikv"])
    error_message = "pd_max_replicas cannot exceed the number of TiKV nodes (roles.tikv.count)."
  }
}

locals {
  tiup_cluster_name = local.name

  # Node keys per role ordered by index ("tikv-2" before "tikv-10").
  tidb_role_keys = {
    for role in ["pd", "tikv", "tidb", "tiflash", "tiproxy"] : role => [
      for padded in sort([
        for key, node in local.nodes : format("%03d %s", node.index, key) if node.role == role
      ]) : split(" ", padded)[1]
    ]
  }

  tidb_role_hosts = {
    for role, keys in local.tidb_role_keys : role => [
      for key in keys : aws_instance.node[key].private_ip
    ]
  }

  monitoring_yaml = var.enable_monitoring ? templatefile("${path.module}/templates/monitoring.yaml.tftpl", {
    host = aws_instance.node[local.control_node_key].private_ip
  }) : null

  database_topology_yaml = templatefile("${path.module}/templates/topology.yaml.tftpl", {
    cluster_name    = local.tiup_cluster_name
    tidb_version    = var.tidb_version
    deploy_dir      = "/tidb-data/deploy"
    data_dir        = "/tidb-data/data"
    pd_max_replicas = var.pd_max_replicas
    pd_hosts        = local.tidb_role_hosts.pd
    tikv_hosts      = local.tidb_role_hosts.tikv
    tidb_hosts      = local.tidb_role_hosts.tidb
    tiflash_hosts   = local.tidb_role_hosts.tiflash
    tiproxy_hosts   = local.tidb_role_hosts.tiproxy
  })
  topology_yaml = local.monitoring_yaml == null ? local.database_topology_yaml : "${local.database_topology_yaml}\n${local.monitoring_yaml}"
}

check "tikv_replicas" {
  assert {
    condition     = length(local.tidb_role_keys.tikv) < 3 || var.pd_max_replicas >= 3
    error_message = "There are 3 or more TiKV nodes but pd_max_replicas is below 3. After scale-out, raise pd_max_replicas and apply it with pd-ctl (docs/operations-tidb.md)."
  }
}
