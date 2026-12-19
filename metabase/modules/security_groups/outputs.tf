output "alb_sg_id" {
  description = "ALB security group."
  value       = aws_security_group.alb.id
}

output "app_sg_id" {
  description = "ECS task security group."
  value       = aws_security_group.app.id
}

output "db_sg_id" {
  description = "RDS security group."
  value       = aws_security_group.db.id
}
