# Outputs. lab_config is in lab_config.tf, operator_policy_json in lifecycle.tf.
# No output contains a secret: Airflow secrets are generated on the node and
# stored in SSM SecureString, never in Terraform state.

output "vpc_id" {
  description = "VPC of the Airflow node."
  value       = local.vpc_id
}

output "subnet_id" {
  description = "Subnet of the Airflow node."
  value       = local.subnet_id
}

output "availability_zone" {
  description = "Availability Zone of the node and its data volume."
  value       = local.availability_zone
}

output "security_group_id" {
  description = "Security group of the Airflow node."
  value       = aws_security_group.airflow.id
}

output "instance_id" {
  description = "EC2 instance ID of the Airflow node."
  value       = aws_instance.airflow.id
}

output "private_ip" {
  description = "Private IPv4 of the Airflow node."
  value       = aws_instance.airflow.private_ip
}

output "data_volume_id" {
  description = "Persistent EBS data volume (/airflow-data): metadata DB, DAGs, secrets, Docker data-root."
  value       = aws_ebs_volume.data.id
}

output "dags_bucket_name" {
  description = "DAG bucket. Deploy DAGs to s3://<bucket>/dags/ (synced to the node every minute)."
  value       = aws_s3_bucket.lab["dags"].bucket
}

output "logs_bucket_name" {
  description = "Remote task log bucket."
  value       = aws_s3_bucket.lab["logs"].bucket
}

output "secrets_parameter_prefix" {
  description = "SSM path of the generated secrets. The admin password is <prefix>/admin-password (SecureString)."
  value       = local.secrets_parameter_prefix
}

output "airflow_image_tag" {
  description = "Local image tag built on the node (base image + pinned providers)."
  value       = local.image_tag
}

output "integration_rule_ids" {
  description = "Rules this stack added to the Airbyte/TiDB/Dremio security groups."
  value       = { for k, r in aws_vpc_security_group_ingress_rule.integration : k => r.security_group_rule_id }
}

output "ssm_tunnel_command" {
  description = "Forward localhost:8080 to the Airflow UI through SSM (instance must be running). Prefer `python3 scripts/lab.py tunnel`."
  value = join(" ", [
    "aws ssm start-session",
    "--region ${var.region}",
    "--target ${aws_instance.airflow.id}",
    "--document-name AWS-StartPortForwardingSession",
    "--parameters 'portNumber=[\"8080\"],localPortNumber=[\"8080\"]'",
  ])
}

output "node_role_arn" {
  description = "IAM role of the Airflow node. Needed by the airbyte stack only for cross-account access (destination_reader_role_arns, credentials_reader_role_arns)."
  value       = aws_iam_role.node.arn
}
