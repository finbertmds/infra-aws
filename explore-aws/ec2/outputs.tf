output "instance_id" {
  description = "ID of the Amazon Linux 2023 instance."
  value       = aws_instance.main.id
}
