output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "app_subnet_ids" {
  value = [for s in aws_subnet.app : s.id]
}

output "database_subnet_ids" {
  value = [for s in aws_subnet.database : s.id]
}

output "public_subnet_ids" {
  value = [for s in aws_subnet.public : s.id]
}

output "internet_gateway_id" {
  description = "Exposed so dependants (CloudFront VPC origin) can depend on it."
  value       = aws_internet_gateway.this.id
}

output "nat_gateway_count" {
  value = length(aws_nat_gateway.this)
}
