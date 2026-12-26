# Outputs. lab_config is in lab_config.tf, operator_policy_json in lifecycle.tf.
# No output contains a secret: Dremio credentials are never handled by Terraform.

output "vpc_id" {
  description = "VPC of the Dremio node (dedicated lab VPC, or the VPC of existing_subnet_id)."
  value       = local.vpc_id
}

output "subnet_id" {
  description = "Subnet of the Dremio node."
  value       = local.subnet_id
}

output "availability_zone" {
  description = "Availability Zone of the node and its data volume."
  value       = local.availability_zone
}

output "security_group_id" {
  description = "Security group of the Dremio node (use it as a source in other security groups)."
  value       = aws_security_group.dremio.id
}

output "instance_id" {
  description = "EC2 instance ID of the Dremio node."
  value       = aws_instance.dremio.id
}

output "private_ip" {
  description = "Private IPv4 of the Dremio node (stable across stop/start)."
  value       = aws_instance.dremio.private_ip
}

output "data_volume_id" {
  description = "Persistent EBS data volume (/dremio-data): Dremio metadata, reflections, job results."
  value       = aws_ebs_volume.data.id
}

output "lab_bucket_name" {
  description = "S3 lab bucket readable by Dremio (null when create_lab_bucket = false)."
  value       = var.create_lab_bucket ? aws_s3_bucket.lab[0].bucket : null
}

output "s3_read_bucket_names" {
  description = "Every bucket the node role may read."
  value       = local.read_bucket_names
}

output "tidb_ingress_rule_id" {
  description = "ID of the rule this stack added to the TiDB security group (null when TiDB integration is off)."
  value       = var.tidb_security_group_id == null ? null : aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].security_group_rule_id
}

output "ssm_tunnel_command" {
  description = "Forward localhost:9047 to the Dremio Web UI through SSM (instance must be running). Prefer `python3 scripts/lab.py tunnel`."
  value = join(" ", [
    "aws ssm start-session",
    "--region ${var.region}",
    "--target ${aws_instance.dremio.id}",
    "--document-name AWS-StartPortForwardingSession",
    "--parameters 'portNumber=[\"9047\"],localPortNumber=[\"9047\"]'",
  ])
}

output "node_role_arn" {
  description = "IAM role of the Dremio node. Needed by the airbyte stack only for cross-account access (destination_reader_role_arns)."
  value       = aws_iam_role.node.arn
}
