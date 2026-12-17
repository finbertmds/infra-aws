output "schedule_group" {
  value = aws_scheduler_schedule_group.this.name
}

output "schedule_arns" {
  value = { for k, s in aws_scheduler_schedule.this : k => s.arn }
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.url
}

output "role_arn" {
  value = aws_iam_role.scheduler.arn
}
