output "vpc_id" {
  description = "VPC ID."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "VPC CIDR."
  value       = aws_vpc.this.cidr_block
}

output "availability_zones" {
  description = "AZs in use."
  value       = local.azs
}

output "public_subnet_ids" {
  description = "Public subnet IDs (ALB, NAT)."
  value       = aws_subnet.public[*].id
}

output "app_subnet_ids" {
  description = "Private app subnet IDs (ECS tasks)."
  value       = aws_subnet.app[*].id
}

output "db_subnet_ids" {
  description = "Isolated database subnet IDs (RDS)."
  value       = aws_subnet.db[*].id
}

output "nat_public_ips" {
  description = "Egress IPs of the NAT Gateways, for allowlisting at external data sources."
  value       = aws_eip.nat[*].public_ip
}
