output "glue_role_arn" {
  value = aws_iam_role.glue.arn
}

output "states_role_arn" {
  value = aws_iam_role.states.arn
}

output "events_role_arn" {
  value = aws_iam_role.events.arn
}

output "scheduler_role_arn" {
  value = aws_iam_role.scheduler.arn
}
