output "sns_topic_arn" {
  description = "Alerts topic."
  value       = aws_sns_topic.alerts.arn
}

output "alarm_names" {
  description = "All alarm names, used by the DEV off-hours script to silence alarms."
  value       = [for a in aws_cloudwatch_metric_alarm.this : a.alarm_name]
}
