output "state_machine_arn" {
  value = aws_sfn_state_machine.ingest.arn
}

output "state_machine_name" {
  value = aws_sfn_state_machine.ingest.name
}

output "event_rule_names" {
  value = [for r in aws_cloudwatch_event_rule.s3_object_created : r.name]
}

output "schedule_names" {
  value = [for s in aws_scheduler_schedule.dataset : s.name]
}
