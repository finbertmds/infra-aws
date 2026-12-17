output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "cluster_arn" {
  value = aws_ecs_cluster.this.arn
}

output "task_definition_arns" {
  value = { for k, td in aws_ecs_task_definition.this : k => td.arn }
}

output "task_definition_families" {
  value = { for k, td in aws_ecs_task_definition.this : k => td.family }
}

output "service_names" {
  value = { for k, s in aws_ecs_service.this : k => s.name }
}

output "execution_role_arn" {
  value = aws_iam_role.execution.arn
}

output "task_role_arns" {
  value = { for k, r in aws_iam_role.task : k => r.arn }
}

output "security_group_ids" {
  value = { for k, sg in aws_security_group.workload : k => sg.id }
}

output "log_group_names" {
  value = { for k, lg in aws_cloudwatch_log_group.workload : k => lg.name }
}

output "db_client_security_group_ids" {
  description = "Security groups of workloads with db_access != none."
  value       = { for k, w in var.workloads : k => aws_security_group.workload[k].id if w.db_access != "none" }
}
