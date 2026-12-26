# Outputs. lab_config is in lab_config.tf, operator_policy_json in lifecycle.tf.
# No output contains a secret: Airbyte credentials live only in SSM SecureString
# parameters written by the node, never in Terraform state.

output "vpc_id" {
  description = "VPC of the Airbyte node (dedicated lab VPC, or the VPC of existing_subnet_id)."
  value       = local.vpc_id
}

output "subnet_id" {
  description = "Subnet of the Airbyte node."
  value       = local.subnet_id
}

output "availability_zone" {
  description = "Availability Zone of the node and its data volume."
  value       = local.availability_zone
}

output "security_group_id" {
  description = "Security group of the Airbyte node. Used by the data-platform-network stack (separate VPCs), or by the airflow stack as airbyte_security_group_id (shared VPC)."
  value       = aws_security_group.airbyte.id
}

output "instance_id" {
  description = "EC2 instance ID of the Airbyte node."
  value       = aws_instance.airbyte.id
}

output "private_ip" {
  description = "Private IPv4 of the Airbyte node (stable across stop/start)."
  value       = aws_instance.airbyte.private_ip
}

output "airbyte_api_url" {
  description = "Airbyte public API base URL on the private network: by private DNS name, or by private IP when private_dns_name is null. Pass it to the airflow stack as airbyte_api_url."
  value       = "http://${coalesce(var.private_dns_name, aws_instance.airbyte.private_ip)}:${var.airbyte_port}/api/public/v1"
}

output "credentials_parameter_prefix" {
  description = "SSM Parameter Store path of the Airbyte credentials (email, password, client-id, client-secret; SecureString). Pass it to the airflow stack as airbyte_credentials_parameter_prefix."
  value       = local.credentials_parameter_prefix
}

output "credentials_reader_role_arn" {
  description = "Role assumed by Airflow in another account to read the API credentials (null when off). Pass it to the airflow stack as airbyte_credentials_role_arn."
  value       = one(aws_iam_role.credentials_reader[*].arn)
}

output "node_role_arn" {
  description = "IAM role of the Airbyte node."
  value       = aws_iam_role.node.arn
}

output "data_volume_id" {
  description = "Persistent EBS data volume (/airbyte-data): Docker data-root, kind cluster, Airbyte metadata DB."
  value       = aws_ebs_volume.data.id
}

output "state_logs_bucket_name" {
  description = "S3 bucket for Airbyte logs, state and workload output."
  value       = aws_s3_bucket.lab["state_logs"].bucket
}

output "destination_bucket_name" {
  description = "S3 bucket for the S3 destination connector (use the EC2 instance profile, no access key)."
  value       = aws_s3_bucket.lab["destination"].bucket
}

output "tidb_ingress_rule_id" {
  description = "ID of the rule this stack added to the TiDB security group (null when TiDB integration is off)."
  value       = var.tidb_security_group_id == null ? null : aws_vpc_security_group_ingress_rule.tidb_from_airbyte[0].security_group_rule_id
}

output "ssm_tunnel_command" {
  description = "Forward localhost:8000 to the Airbyte UI through SSM (instance must be running). Prefer `python3 scripts/lab.py tunnel`."
  value = join(" ", [
    "aws ssm start-session",
    "--region ${var.region}",
    "--target ${aws_instance.airbyte.id}",
    "--document-name AWS-StartPortForwardingSession",
    "--parameters 'portNumber=[\"${var.airbyte_port}\"],localPortNumber=[\"${var.airbyte_port}\"]'",
  ])
}
