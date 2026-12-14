# Note: output "lab_config" is defined in lab_config.tf (integrator-owned).

output "vpc_id" {
  description = "ID of the dedicated lab VPC."
  value       = aws_vpc.lab.id
}

output "subnet_id" {
  description = "ID of the public lab subnet."
  value       = aws_subnet.public.id
}

output "availability_zone" {
  description = "Availability Zone of the lab subnet and all nodes."
  value       = aws_subnet.public.availability_zone
}

output "security_group_id" {
  description = "ID of the security group shared by all lab nodes."
  value       = aws_security_group.cluster.id
}

output "nodes" {
  description = "Lab nodes by stable key: instance ID, private IP and role."
  value = {
    for key, node in local.nodes : key => {
      id         = aws_instance.node[key].id
      private_ip = aws_instance.node[key].private_ip
      role       = node.role
    }
  }
}

output "ssm_tunnel_command" {
  description = "Example: forward localhost:4000 to TiDB SQL on the control node via SSM (cluster must be running)."
  value = join(" ", [
    "aws ssm start-session",
    "--region ${var.region}",
    "--target ${aws_instance.node[local.control_node_key].id}",
    "--document-name AWS-StartPortForwardingSession",
    "--parameters 'portNumber=[\"4000\"],localPortNumber=[\"4000\"]'",
  ])
}

output "monitoring_scale_out_yaml" {
  description = "TiUP scale-out topology for adding monitoring to an existing cluster when enabled."
  value       = local.monitoring_yaml
}
