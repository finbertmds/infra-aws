# Single machine-readable output consumed by scripts/lab.py.
# Contract: docs/architecture.md ("Contract lab_config"). Same shape as the
# TiDB/Dremio/Airbyte labs.
output "lab_config" {
  description = "Configuration read by scripts/lab.py (terraform output -json lab_config)."
  value = {
    schema_version  = 1
    account_id      = var.account_id
    region          = var.region
    name            = local.name
    airflow_version = var.airflow_version
    airflow_image   = local.image_tag
    control_node    = local.node_key
    nodes = {
      (local.node_key) = {
        role          = local.node_role
        instance_id   = aws_instance.airflow.id
        private_ip    = aws_instance.airflow.private_ip
        instance_type = var.instance_type
      }
    }
    ports                    = { web = 8080 }
    dags_bucket              = aws_s3_bucket.lab["dags"].bucket
    secrets_parameter_prefix = local.secrets_parameter_prefix
    lifecycle                = local.lifecycle_config
  }
}
