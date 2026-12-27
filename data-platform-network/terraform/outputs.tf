output "links" {
  description = "Active links: peering ID, client/server VPC and CIDR, opened TCP ports, private DNS on/off."
  value = merge(
    { for m in module.airflow_airbyte : "airflow-airbyte" => m.link },
    { for m in module.airflow_tidb : "airflow-tidb" => m.link },
    { for m in module.airflow_dremio : "airflow-dremio" => m.link },
    { for m in module.airbyte_tidb : "airbyte-tidb" => m.link },
    { for m in module.dremio_tidb : "dremio-tidb" => m.link },
    { for m in module.glue_tidb : "glue-tidb" => m.link },
  )
}
