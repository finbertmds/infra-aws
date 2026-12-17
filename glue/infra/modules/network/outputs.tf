output "vpc_id" {
  value = local.vpc_id
}

output "subnets" {
  description = "Private subnets used by Glue: list of { id, availability_zone }."
  value = var.create_vpc ? [for az, s in aws_subnet.private : { id = s.id, availability_zone = az }] : [
    for id in var.existing_subnet_ids : { id = id, availability_zone = data.aws_subnet.existing[id].availability_zone }
  ]
}

output "glue_security_group_id" {
  value = aws_security_group.glue.id
}

output "s3_endpoint_id" {
  value = aws_vpc_endpoint.s3.id
}

output "tidb_endpoint_dns_entries" {
  description = "DNS names of the TiDB PrivateLink endpoint (use the private DNS name of the cluster once enabled)."
  value       = try(aws_vpc_endpoint.tidb[0].dns_entry, [])
}
