locals {
  ssh_host = var.associate_public_ip_address ? aws_instance.lab.public_ip : aws_instance.lab.private_ip
}

output "instance_id" {
  description = "EC2 instance ID."
  value       = aws_instance.lab.id
}

output "region" {
  value = var.region
}

output "ami_id" {
  description = "AMI used at creation time."
  value       = aws_instance.lab.ami
}

output "public_ip" {
  description = "Public IPv4 at the last refresh. It changes after Stop/Start: run terraform apply -refresh-only."
  value       = aws_instance.lab.public_ip
}

output "private_ip" {
  value = aws_instance.lab.private_ip
}

output "ssh_command" {
  value = "ssh -i ${var.ssh_private_key_path} ${local.lab_user}@${local.ssh_host}"
}

output "ssh_tunnel_command" {
  description = "Forward local 8501 to Streamlit on the instance's 127.0.0.1:8501, then open http://localhost:8501."
  value       = "ssh -i ${var.ssh_private_key_path} -N -L 8501:127.0.0.1:8501 ${local.lab_user}@${local.ssh_host}"
}
